@tool
extends Node3D
## Builds the terrain described by a TerrainGenerator as a grid of chunks, streamed by level
## of detail around the focus: full detail nearby, coarser further out. A few worker jobs
## sample chunks; this node schedules them, turns results into meshes and keeps collision
## alive near the focus, plus grass on full-detail chunks near the focus. Every job is
## waited for, and the node waits for running jobs when it leaves the tree.

class Chunk extends RefCounted:
	var coord: Vector2i
	var center: Vector2
	var lod := -1 ## Detail level of the mesh shown, -1 = no mesh yet.
	var wanted := -1 ## Detail level it should have for the current focus.
	var busy := false ## A job is building it.
	var instance: MeshInstance3D
	var quads := 0 ## Quads per side of the mesh shown.
	var heights: PackedFloat32Array ## Height grid of the mesh shown ((quads + 1)², for collision).
	var colors: PackedColorArray ## Vertex colours (biomes, land-ness), LOD 0 only, for grass.
	var plate_hues: PackedFloat32Array ## Plate hue per vertex, LOD 0 only, for grass.
	var body: StaticBody3D


## One square of grass: a MultiMesh scattered on a worker from its chunk's height grid.
class GrassCell extends RefCounted:
	enum State {WAITING, RUNNING, DONE}
	var key: Vector2i ## Global cell coordinate.
	var chunk: Chunk
	var origin: Vector2 ## Corner, in this node's space.
	var state := State.WAITING
	var task := -1
	var generation := 0
	var result: Array ## [buffer, count, min y, max y], set by the worker.
	var instance: MultiMeshInstance3D

@export_tool_button("Rebuild") var rebuild_button := rebuild
@export_tool_button("Roll new seed") var roll_button := roll_new_seed

## The terrain description. Save it as a .tres to reuse it elsewhere.
@export var generator: TerrainGenerator:
	set(v):
		generator = TerrainUtils.rewatch(generator, v, queue_rebuild)
		queue_rebuild()

## Shader material shared by all chunks. Its "height" parameter is set to the peak height.
@export var material: ShaderMaterial:
	set(v):
		material = v
		for chunk in _chunks:
			if chunk.instance:
				chunk.instance.material_override = v
		_grass_stale = true

@export_group("Chunks")
## Side length of one chunk in metres.
@export_range(32.0, 512.0, 16.0) var chunk_size := 128.0:
	set(v):
		chunk_size = v
		queue_rebuild()

## Distance between vertices at full detail, in metres. Each coarser level doubles it.
@export_range(0.5, 8.0, 0.5) var quad_size := 2.0:
	set(v):
		quad_size = v
		queue_rebuild()

## Distances from the focus (to chunk centres) where each coarser level starts.
## Three entries = four levels: 2, 4, 8 and 16 m quads with the default quad_size.
@export var lod_distances := PackedFloat32Array([320.0, 640.0, 1280.0]):
	set(v):
		lod_distances = v
		_focus_moved_from = Vector2.INF

## Chunks sampled at the same time. GDScript sampling stops scaling at about 4 threads,
## and more jobs only slow the game's own scripts down.
@export_range(1, 8, 1) var max_jobs := 3

## The focus must move this far, in metres, before chunk detail is re-evaluated.
@export_range(1.0, 128.0, 1.0) var refresh_distance := 16.0

@export_group("Collision")
## Builds heightfield colliders at runtime (never in the editor).
@export var generate_collision := true

## Chunks within this distance of the focus get a collider. Only full-detail chunks have
## one, so keep it below the first lod_distances entry.
@export_range(0.0, 2048.0, 16.0) var collision_radius := 256.0

@export_group("Grass")
## Grass scattered near the focus on full-detail chunks. Leave empty for no grass.
@export var grass: GrassScatter:
	set(v):
		grass = TerrainUtils.rewatch(grass, v, _on_grass_changed)
		_on_grass_changed()

@export_group("")
## Who detail and collision follow. Defaults to the current camera (the editor's in the editor).
@export var focus: Node3D

var _dirty := false
var _build_id := 0
var _chunks: Array[Chunk] = []
var _todo: Array[Chunk] = [] ## Chunks whose mesh doesn't match `wanted`, most urgent first.
var _todo_unsorted := false ## Chunks were appended to _todo since it was last sorted.
var _jobs: Array[TerrainChunkBuilder.Job] = []
var _snapshots: Array[TerrainChunkBuilder.Snapshot] = []
var _focus_moved_from := Vector2.INF
var _timer := 0.0

# Grass.
var _grass_cells := {} ## Vector2i -> GrassCell
var _grass_todo: Array[GrassCell] = [] ## Waiting cells, nearest first.
var _grass_jobs: Array[GrassCell] = []
var _grass_settings: GrassScatter ## Prepared private copy the workers read.
var _grass_material: Material ## Private copy of grass.material with the terrain colours.
var _grass_generation := 0
var _grass_stale := true

# Chunk grid, fixed at each rebuild.
var _count := 0
var _quads := 0 ## Quads per chunk side at full detail.
var _origin := Vector2.ZERO


func _ready() -> void:
	if generator == null:
		generator = TerrainGenerator.new()
	rebuild()


func _exit_tree() -> void:
	_wait_for_jobs()


func _process(delta: float) -> void:
	var changed := _collect_jobs()
	_timer += delta
	if _timer >= 0.25:
		_timer = 0.0
		if _focus_xz().distance_to(_focus_moved_from) >= refresh_distance:
			_refresh_detail()
			changed = true
		if generate_collision and not Engine.is_editor_hint():
			_update_collision()
		_update_grass()
	changed = _dispatch_jobs() or changed
	_collect_grass()
	_dispatch_grass()
	var focus_xz := _focus_xz()
	if grass and _grass_material is ShaderMaterial and _grass_material != grass.material:
		var center := to_global(Vector3(focus_xz.x, 0.0, focus_xz.y))
		_grass_material.set_shader_parameter(&"grass_center", center)
	_update_grass_visibility(focus_xz)
	if changed and Engine.is_editor_hint():
		update_configuration_warnings()


# --- Building ---------------------------------------------------------------------

func roll_new_seed() -> void:
	if generator == null:
		return
	generator.roll_new_seed()
	rebuild()


func rebuild() -> void:
	_clear_chunks()
	if generator == null:
		_dirty = false
		return

	# prepare() assigns noise seeds, which emits `changed`, so clear the dirty flag after it.
	generator.prepare()
	_dirty = false
	_grass_stale = true
	if material:
		material.set_shader_parameter("height", generator.get_peak_height())

	# Running jobs of the previous build finish on their own snapshots; their results are dropped.
	_build_id += 1
	_snapshots.clear()
	for i in max_jobs:
		_snapshots.append(TerrainChunkBuilder.Snapshot.new(generator))

	_quads = maxi(1, roundi(chunk_size / quad_size))
	_count = ceili(generator.size / chunk_size)
	_origin = Vector2.ONE * (-_count * chunk_size * 0.5)
	for z in _count:
		for x in _count:
			var chunk := Chunk.new()
			chunk.coord = Vector2i(x, z)
			chunk.center = _origin + (Vector2(x, z) + Vector2(0.5, 0.5)) * chunk_size
			_chunks.append(chunk)
	_refresh_detail()
	if Engine.is_editor_hint():
		update_configuration_warnings()


## Recomputes each chunk's wanted detail and the build order.
func _refresh_detail() -> void:
	var center := _focus_xz()
	_focus_moved_from = center
	_todo.clear()
	for chunk in _chunks:
		chunk.wanted = _detail_for(chunk.center.distance_to(center), chunk.lod)
		if chunk.wanted != chunk.lod and not chunk.busy:
			_todo.append(chunk)
	_sort_todo()


## Build order: ground the player can reach first (it carries collision), then holes, then
## the rest; nearest first within each group. Holes cover the whole map, so if they came
## first, walking off early would leave the ground underfoot waiting behind distant chunks.
func _sort_todo() -> void:
	var center := _focus_moved_from
	_todo_unsorted = false
	_todo.sort_custom(func(a: Chunk, b: Chunk) -> bool:
		var ra := _build_rank(a, center)
		var rb := _build_rank(b, center)
		if ra != rb:
			return ra < rb
		return a.center.distance_squared_to(center) < b.center.distance_squared_to(center))


func _build_rank(chunk: Chunk, center: Vector2) -> int:
	if _in_reach(chunk, center):
		return 0
	return 1 if chunk.lod < 0 else 2


## Within collision range of `center` (always false when collision is off).
func _in_reach(chunk: Chunk, center: Vector2) -> bool:
	if not generate_collision or Engine.is_editor_hint():
		return false
	return chunk.center.distance_to(center) <= collision_radius + chunk_size * 0.5


## True while ground near the player is still being built: a hole within collision range
## (no ground or collider at all yet), or a chunk under the grass still below full detail.
## Grass waits for it, so worker threads go to the ground first.
func _ground_pending() -> bool:
	var center := _focus_xz()
	for job in _jobs:
		if job.build_id == _build_id and _urgent_ground(_chunks[job.coord.y * _count + job.coord.x], center):
			return true
	for chunk in _todo:
		if not chunk.busy and chunk.wanted != chunk.lod and _urgent_ground(chunk, center):
			return true
	return false


func _urgent_ground(chunk: Chunk, center: Vector2) -> bool:
	if not _in_reach(chunk, center):
		return false
	var grass_reach := (_grass_settings.radius if _grass_settings else 0.0) + chunk_size
	return chunk.lod < 0 or chunk.center.distance_to(center) <= grass_reach


## Detail level for a chunk at `dist`. Near a level boundary the current level is kept,
## so chunks don't flip back and forth while the focus hovers there.
func _detail_for(dist: float, current: int) -> int:
	var lod := 0
	while lod < lod_distances.size() and dist >= lod_distances[lod]:
		lod += 1
	lod = mini(lod, _max_detail_level())
	if current >= 0 and absi(current - lod) == 1:
		var boundary := lod_distances[mini(current, lod)]
		if absf(dist - boundary) < chunk_size * 0.25:
			return current
	return lod


## Coarsest level that still has at least one quad per chunk side.
func _max_detail_level() -> int:
	var lod := 0
	while (_quads >> (lod + 1)) >= 1 and lod < lod_distances.size():
		lod += 1
	return lod


## Starts jobs for the most urgent chunks while there's a free snapshot. Returns true if any.
func _dispatch_jobs() -> bool:
	var started := false
	if _todo_unsorted:
		_sort_todo()
	while not _todo.is_empty():
		var snapshot := _free_snapshot()
		if snapshot == null:
			break
		var chunk: Chunk = _todo.pop_front()
		if chunk.busy or chunk.wanted == chunk.lod:
			continue

		var job := TerrainChunkBuilder.Job.new()
		job.build_id = _build_id
		job.snapshot = snapshot
		job.coord = chunk.coord
		job.lod = chunk.wanted
		job.quads = maxi(1, _quads >> chunk.wanted)
		job.spacing = chunk_size / job.quads
		job.origin = _origin
		snapshot.busy = true
		chunk.busy = true
		# Reachable ground runs at high priority, ahead of grass and other low-priority work.
		var urgent := _in_reach(chunk, _focus_moved_from)
		job.task = WorkerThreadPool.add_task(TerrainChunkBuilder.run.bind(job), urgent,
				"Terrain chunk")
		_jobs.append(job)
		started = true
	return started


func _free_snapshot() -> TerrainChunkBuilder.Snapshot:
	if _jobs.size() >= max_jobs:
		return null
	for snapshot in _snapshots:
		if not snapshot.busy:
			return snapshot
	return null


## Waits for (frees) finished tasks and applies their chunks. Returns true if any finished.
func _collect_jobs() -> bool:
	var finished := false
	for i in range(_jobs.size() - 1, -1, -1):
		var job := _jobs[i]
		if not WorkerThreadPool.is_task_completed(job.task):
			continue
		WorkerThreadPool.wait_for_task_completion(job.task)
		_jobs.remove_at(i)
		job.snapshot.busy = false
		finished = true
		if job.build_id == _build_id:
			_apply(job)
	return finished


## Blocks until every running job is done. Their chunks are rebuilt later if still needed.
func _wait_for_jobs() -> void:
	for job in _jobs:
		WorkerThreadPool.wait_for_task_completion(job.task)
		job.snapshot.busy = false
		if job.build_id == _build_id:
			var chunk := _chunks[job.coord.y * _count + job.coord.x]
			chunk.busy = false
			_todo.append(chunk)
			_todo_unsorted = true
	_jobs.clear()
	for cell in _grass_jobs:
		WorkerThreadPool.wait_for_task_completion(cell.task)
		cell.state = GrassCell.State.WAITING
		cell.task = -1
	_grass_jobs.clear()
	_clear_grass()


func _apply(job: TerrainChunkBuilder.Job) -> void:
	var chunk := _chunks[job.coord.y * _count + job.coord.x]
	chunk.busy = false
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, job.result.arrays)

	if chunk.instance == null:
		chunk.instance = MeshInstance3D.new()
		chunk.instance.name = "Chunk_%d_%d" % [chunk.coord.x, chunk.coord.y]
		chunk.instance.material_override = material
		chunk.instance.position = Vector3(chunk.center.x, 0.0, chunk.center.y)
		# No owner is set on purpose, so chunks never get serialised into the .tscn.
		add_child(chunk.instance)
	chunk.instance.mesh = mesh
	chunk.lod = job.lod
	chunk.quads = job.quads
	chunk.heights = job.result.heights
	chunk.colors = job.result.colors if job.lod == 0 else PackedColorArray()
	chunk.plate_hues = job.result.plate_hues if job.lod == 0 else PackedFloat32Array()
	# Collision follows the mesh right away, so the ground is solid as soon as it's visible.
	_drop_body(chunk)
	if _in_reach(chunk, _focus_xz()):
		_add_body(chunk)
	if chunk.wanted != chunk.lod:
		_todo.append(chunk)
		_todo_unsorted = true


func _clear_chunks() -> void:
	for chunk in _chunks:
		if chunk.instance:
			chunk.instance.queue_free()
	_chunks.clear()
	_todo.clear()
	_clear_grass()


# --- Focus ------------------------------------------------------------------------

func _focus_xz() -> Vector2:
	var world := global_position
	var camera := _camera()
	if focus:
		world = focus.global_position
	elif camera:
		world = camera.global_position
	var local := to_local(world)
	return Vector2(local.x, local.z)


func _camera() -> Camera3D:
	if Engine.is_editor_hint():
		# Looked up by name, so exported games never reference the editor-only class.
		var editor: Object = Engine.get_singleton("EditorInterface") \
				if Engine.has_singleton("EditorInterface") else null
		if editor:
			var viewport: SubViewport = editor.get_editor_viewport_3d(0)
			if viewport:
				return viewport.get_camera_3d()
		return null
	return get_viewport().get_camera_3d() if get_viewport() else null


# --- Collision ----------------------------------------------------------------------

## Colliders created per check (every 0.25 s), nearest first, so arriving somewhere new
## doesn't spike a frame. Chunks built within range get theirs at once (see _apply).
const MAX_NEW_BODIES := 4


## Every chunk with a mesh within range has a collider matching that mesh, at whatever detail
## it has, so there is never visible ground without collision under the player.
func _update_collision() -> void:
	var center := _focus_xz()
	var missing: Array[Chunk] = []
	for chunk in _chunks:
		var near := _in_reach(chunk, center)
		if near and chunk.body == null and not chunk.heights.is_empty():
			missing.append(chunk)
		elif not near and chunk.body:
			_drop_body(chunk)
	missing.sort_custom(func(a: Chunk, b: Chunk) -> bool:
		return a.center.distance_squared_to(center) < b.center.distance_squared_to(center))
	for i in mini(missing.size(), MAX_NEW_BODIES):
		_add_body(missing[i])


func _add_body(chunk: Chunk) -> void:
	chunk.body = _make_body(chunk.heights, chunk.quads)
	chunk.instance.add_child(chunk.body)


func _drop_body(chunk: Chunk) -> void:
	if chunk.body:
		chunk.body.queue_free()
		chunk.body = null


## The height grid is the visual mesh's own, so collision matches it exactly.
func _make_body(heights: PackedFloat32Array, quads: int) -> StaticBody3D:
	var shape := HeightMapShape3D.new()
	shape.map_width = quads + 1
	shape.map_depth = quads + 1
	shape.map_data = heights

	var collider := CollisionShape3D.new()
	collider.shape = shape
	var spacing := chunk_size / quads
	collider.scale = Vector3(spacing, 1.0, spacing)

	var body := StaticBody3D.new()
	body.name = "Collision"
	body.add_child(collider)
	return body


# --- Grass ------------------------------------------------------------------------

## Grass cells scattered at the same time. Each takes a few ms on a worker.
const MAX_GRASS_JOBS := 2


func _on_grass_changed() -> void:
	_grass_stale = true


## Drops cells that fell out of range or off full detail, and queues missing ones.
func _update_grass() -> void:
	if _grass_stale:
		_grass_stale = false
		_clear_grass()
		_grass_settings = null
		if grass and generator:
			# Workers only read numbers and the patch noise; mesh and material stay shared.
			_grass_settings = grass.duplicate()
			if grass.patch_noise:
				_grass_settings.patch_noise = grass.patch_noise.duplicate()
			_grass_settings.prepare(generator.world_seed)
			_grass_material = _make_grass_material()
	if _grass_settings == null or _grass_settings.density <= 0.0 or _quads <= 0:
		return

	var center := _focus_xz()
	var per_chunk := _grass_settings.cells_per_chunk(chunk_size)
	var cell_size := chunk_size / per_chunk
	var radius := _grass_settings.radius

	for key in _grass_cells.keys():
		var cell: GrassCell = _grass_cells[key]
		if cell.state == GrassCell.State.RUNNING:
			continue
		if cell.chunk.lod != 0 or _rect_distance(center, cell.origin, cell_size) > radius + cell_size:
			_free_grass_cell(cell)

	var reach := radius + chunk_size
	for chunk in _chunks:
		if chunk.lod != 0 or chunk.heights.is_empty() or chunk.center.distance_to(center) > reach:
			continue
		var corner := chunk.center - Vector2.ONE * chunk_size * 0.5
		for cz in per_chunk:
			for cx in per_chunk:
				var key := chunk.coord * per_chunk + Vector2i(cx, cz)
				if _grass_cells.has(key):
					continue
				var origin := corner + Vector2(cx, cz) * cell_size
				if _rect_distance(center, origin, cell_size) > radius:
					continue
				var cell := GrassCell.new()
				cell.key = key
				cell.chunk = chunk
				cell.origin = origin
				_grass_cells[key] = cell

	_grass_todo.clear()
	for cell: GrassCell in _grass_cells.values():
		if cell.state == GrassCell.State.WAITING:
			_grass_todo.append(cell)
	_grass_todo.sort_custom(func(a: GrassCell, b: GrassCell) -> bool:
		return _rect_distance(center, a.origin, cell_size) < _rect_distance(center, b.origin, cell_size))


func _dispatch_grass() -> void:
	if _grass_todo.is_empty() or _grass_jobs.size() >= MAX_GRASS_JOBS or _ground_pending():
		return
	while _grass_jobs.size() < MAX_GRASS_JOBS and not _grass_todo.is_empty():
		var cell: GrassCell = _grass_todo.pop_front()
		if _grass_cells.get(cell.key) != cell or cell.state != GrassCell.State.WAITING:
			continue
		var chunk := cell.chunk
		var cell_size := chunk_size / _grass_settings.cells_per_chunk(chunk_size)
		var corner := chunk.center - Vector2.ONE * chunk_size * 0.5
		var rng_seed := hash([generator.world_seed, cell.key.x, cell.key.y])
		cell.state = GrassCell.State.RUNNING
		cell.generation = _grass_generation
		cell.task = WorkerThreadPool.add_task(_scatter_grass.bind(cell, _grass_settings,
				cell_size, chunk.heights, chunk.colors, chunk.plate_hues, corner, _quads + 1,
				chunk_size / _quads, rng_seed), false, "Terrain grass")
		_grass_jobs.append(cell)


## Worker-thread entry point. Only reads its arguments and writes `cell.result`.
static func _scatter_grass(cell: GrassCell, settings: GrassScatter, size: float,
		heights: PackedFloat32Array, colors: PackedColorArray, plate_hues: PackedFloat32Array,
		corner: Vector2, side: int, spacing: float, rng_seed: int) -> void:
	cell.result = settings.scatter(cell.origin, size, heights, colors, plate_hues, corner, side,
			spacing, rng_seed)


func _collect_grass() -> void:
	for i in range(_grass_jobs.size() - 1, -1, -1):
		var cell := _grass_jobs[i]
		if not WorkerThreadPool.is_task_completed(cell.task):
			continue
		WorkerThreadPool.wait_for_task_completion(cell.task)
		_grass_jobs.remove_at(i)
		cell.task = -1
		cell.state = GrassCell.State.DONE
		if cell.generation != _grass_generation or _grass_cells.get(cell.key) != cell:
			continue
		_make_grass_instance(cell)


func _make_grass_instance(cell: GrassCell) -> void:
	var count: int = cell.result[1]
	if count == 0 or grass == null:
		return
	var size := chunk_size / _grass_settings.cells_per_chunk(chunk_size)
	var min_y: float = cell.result[2]
	var max_y: float = cell.result[3]

	var multimesh := MultiMesh.new()
	multimesh.transform_format = MultiMesh.TRANSFORM_3D
	multimesh.use_custom_data = true
	multimesh.mesh = grass.get_blade_mesh()
	multimesh.instance_count = count
	multimesh.buffer = cell.result[0]
	cell.result = []

	var instance := MultiMeshInstance3D.new()
	instance.name = "Grass_%d_%d" % [cell.key.x, cell.key.y]
	instance.multimesh = multimesh
	instance.material_override = _grass_material
	instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	instance.position = Vector3(cell.origin.x, 0.0, cell.origin.y)
	_show_grass_share(instance, _rect_distance(_focus_xz(), cell.origin, size))
	# Known bounds, so the engine doesn't scan the buffer. Padded for blade size and wind.
	var pad := 2.0 * _grass_settings.get_max_blade_height()
	instance.custom_aabb = AABB(Vector3(-pad, min_y - pad, -pad),
			Vector3(size + 2.0 * pad, max_y - min_y + 2.0 * pad, size + 2.0 * pad))
	# No owner, so grass never gets serialised into the .tscn.
	add_child(instance)
	cell.instance = instance


## Terrain-material uniforms the grass shader shares (see terrain_color.gdshaderinc).
const GRASS_COLOR_PARAMS: Array[StringName] = [&"height", &"color_gradient", &"forest_gradient",
		&"frost_gradient", &"plate_tint", &"plate_saturation"]


## A private copy of the grass material with the terrain's colour settings, so grass matches
## the ground. The copy is never saved; the gradient textures stay shared, so editing a
## gradient shows on both. Other terrain colour changes reach the grass on the next rebuild.
func _make_grass_material() -> Material:
	if grass.material is not ShaderMaterial or material == null:
		return grass.material
	var copy: ShaderMaterial = grass.material.duplicate()
	for param in GRASS_COLOR_PARAMS:
		var value: Variant = material.get_shader_parameter(param)
		if value != null:
			copy.set_shader_parameter(param, value)
	copy.set_shader_parameter(&"fade_end", grass.radius)
	copy.set_shader_parameter(&"fade_start", grass.radius * 0.65)
	copy.set_shader_parameter(&"full_density_radius", grass.get_full_density_radius())
	copy.set_shader_parameter(&"far_density", grass.far_density)
	copy.set_shader_parameter(&"far_widen", grass.far_widen)
	return copy


## Per cell, draws only the blades the shader keeps at the cell's nearest point (they come
## first in the buffer, see GrassScatter.STRIDE), so thinned-out blades cost nothing, and
## hides cells past the grass radius.
func _update_grass_visibility(center: Vector2) -> void:
	if _grass_settings == null or _grass_cells.is_empty():
		return
	var size := chunk_size / _grass_settings.cells_per_chunk(chunk_size)
	for cell: GrassCell in _grass_cells.values():
		if cell.instance:
			_show_grass_share(cell.instance, _rect_distance(center, cell.origin, size))


func _show_grass_share(instance: MultiMeshInstance3D, dist: float) -> void:
	var multimesh := instance.multimesh
	var shown := ceili(multimesh.instance_count * _grass_settings.density_at(dist))
	if multimesh.visible_instance_count != shown:
		multimesh.visible_instance_count = shown
	instance.visible = shown > 0


func _free_grass_cell(cell: GrassCell) -> void:
	if cell.instance:
		cell.instance.queue_free()
		cell.instance = null
	_grass_cells.erase(cell.key)


## Removes all grass. Running jobs finish on their own; their results are dropped.
func _clear_grass() -> void:
	_grass_generation += 1
	for cell: GrassCell in _grass_cells.values():
		if cell.instance:
			cell.instance.queue_free()
	_grass_cells.clear()
	_grass_todo.clear()


## Distance from `point` to the square with corner `origin` and side `size`.
static func _rect_distance(point: Vector2, origin: Vector2, size: float) -> float:
	var dx := maxf(0.0, maxf(origin.x - point.x, point.x - origin.x - size))
	var dz := maxf(0.0, maxf(origin.y - point.y, point.y - origin.y - size))
	return Vector2(dx, dz).length()


# --- Editor plumbing ------------------------------------------------------------

func queue_rebuild() -> void:
	_dirty = true
	if Engine.is_editor_hint():
		update_configuration_warnings()


func _get_configuration_warnings() -> PackedStringArray:
	var warnings := PackedStringArray()
	if generator == null:
		warnings.append("Assign a TerrainGenerator.")
	if _dirty:
		warnings.append("Pending changes. Press Rebuild to apply them.")
	var missing := 0
	for chunk in _chunks:
		if chunk.lod < 0:
			missing += 1
	if missing > 0:
		warnings.append("Building terrain: %d chunks left." % missing)
	if not lod_distances.is_empty() and collision_radius + chunk_size * 0.5 > lod_distances[0]:
		warnings.append("collision_radius reaches past full detail; far colliders follow the coarser meshes.")
	return warnings
