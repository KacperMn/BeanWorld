@tool
class_name TerrainTrees
extends RefCounted
## Trees over the whole island (see TreeScatter). The world is split into square cells, each
## scattered once on a worker, nearest first, and kept. How a tree is drawn depends on its
## distance from the focus:
## - Within TreeScatter.mesh_distance: its model, from one MultiMesh per model per cell. Only
##   cells in range have these; within shadow_distance they cast shadows (from stand-ins, see
##   TreeScatter.shadow_proxies).
## - Beyond: a billboard, from one MultiMesh per chunk of CHUNK_CELLS x CHUNK_CELLS cells
##   holding every model, built as its cells finish. Model and billboard crossfade per tree in
##   the shaders (tree_common.gdshaderinc).
## - At runtime, within entity_radius: also an entity (TreeEntity) for collision and health,
##   over the drawn tree. A tree's id is Vector3i(cell x, cell z, spot), the same every run.
## Grass waits for the trees around it and keeps clear of their trunks (see clearings()).
## Main thread only; every job is waited for.

## Scatter jobs running at the same time, and cells per job.
const MAX_JOBS: int = 2
const CELLS_PER_JOB: int = 6

## Side of a billboard chunk, in cells.
const CHUNK_CELLS: int = 8

## Time per frame spent making entities (microseconds), so walking into a forest doesn't
## stall. At least one is made per frame.
const ENTITY_SPAWN_BUDGET_USEC: int = 2000
## Entities are freed this far beyond entity_radius, so they don't flicker at the edge.
const ENTITY_MARGIN: float = 8.0
## Freed entities kept for reuse.
const ENTITY_POOL: int = 64

## Model material settings the billboards use too, so both look the same.
const SHARED_PARAMS: Array[StringName] = [&"crown_bottom", &"crown_top", &"leaf_backlight", &"alpha_cut",
		&"bark_tint", &"bark_brightness", &"bark_saturation"]

## The focus must move this far before waiting cells are re-ordered by distance.
const RESORT_DISTANCE: float = 128.0


enum CellState {WAITING, RUNNING, DONE}


class Cell extends RefCounted:
	var key: Vector2i ## Grid position.
	var origin: Vector2 ## Corner, in the terrain's space.
	var state: CellState = CellState.WAITING
	var data: TreeScatter.CellData ## Set once done.
	var meshes: Array[MultiMeshInstance3D] = [] ## Model MultiMeshes, while in mesh range.
	var shadow_meshes: Array[MultiMeshInstance3D] = [] ## Shadow stand-ins (shadow_proxies).
	var meshed: bool = false
	var shadows: bool = false


class Job extends RefCounted:
	var task: int = -1
	var generation: int = 0
	var snapshot: TerrainTileBuilder.Snapshot
	var settings: TreeScatter
	var cells: Array[Cell] = []
	var results: Array[TreeScatter.CellData] = [] ## Set by the worker, one per cell.


class Chunk extends RefCounted:
	var key: Vector2i
	var instance: MultiMeshInstance3D
	var dirty: bool = false


var _terrain: Terrain
var _quadtree: TerrainQuadtree
var _settings: TreeScatter ## Prepared private copy the workers read.
var _models: Array[TreeSpecies.Model] = []
var _cells: Dictionary[Vector2i, Cell] = {}
var _todo: Array[Cell] = [] ## Waiting cells, nearest first.
var _jobs: Array[Job] = []
var _snapshots: Array[TerrainTileBuilder.Snapshot] = []
var _chunks: Dictionary[Vector2i, Chunk] = {}
var _meshed: Dictionary[Vector2i, Cell] = {}
var _origin: Vector2 = Vector2.ZERO ## Corner of the cell grid, in the terrain's space.
var _per_side: int = 0
var _cell_size: float = 64.0
var _clearing: float = 0.0 ## Farthest a grass clearing reaches from a foot.
var _generation: int = 0
var _stale: bool = true
var _sorted_at: Vector2 = Vector2.INF

var _meshes: Array[Mesh] = [] ## Per model: its mesh with the tree materials.
var _materials: Array[ShaderMaterial] = [] ## Every material that needs lod_center.
var _impostor_material: ShaderMaterial
var _impostor_mesh: QuadMesh
var _baker: TreeImpostorBaker ## Last finished bake, reused while the models stay the same.
var _bake_key: String = ""
var _lod_center: Vector3 = Vector3.INF

var _entities: Dictionary[Vector3i, Node3D] = {}
var _entity_pool: Array[Node3D] = []
var _spawn_queue: Array[Array] = [] ## [distance, id, cell, tree index], nearest first.


func _init(terrain: Terrain, quadtree: TerrainQuadtree) -> void:
	_terrain = terrain
	_quadtree = quadtree


## Settings, materials or terrain changed: everything is scattered again on the next update().
func mark_stale() -> void:
	_stale = true


## Every 0.25 s: rebuilds if stale, then updates which cells show models, rebuilds billboard
## chunks that got new cells and picks the trees that should have entities.
func update(center: Vector2) -> void:
	if _stale:
		_stale = false
		_rebuild()
	if _settings == null:
		return
	if _sorted_at.distance_to(center) > RESORT_DISTANCE:
		_sort_todo(center)
	_update_meshes(center)
	for chunk: Chunk in _chunks.values():
		if chunk.dirty:
			_build_chunk(chunk)
	_update_entities(center)


## Starts scatter jobs for the nearest waiting cells, once the ground near the player is built.
func dispatch(center: Vector2) -> void:
	if _settings == null or _todo.is_empty() or _jobs.size() >= MAX_JOBS \
			or _quadtree.ground_pending(center):
		return
	while _jobs.size() < MAX_JOBS and not _todo.is_empty():
		var snapshot: TerrainTileBuilder.Snapshot = null
		for s: TerrainTileBuilder.Snapshot in _snapshots:
			if not s.busy:
				snapshot = s
				break
		if snapshot == null:
			return
		var job: Job = Job.new()
		job.generation = _generation
		job.snapshot = snapshot
		job.settings = _settings
		while job.cells.size() < CELLS_PER_JOB and not _todo.is_empty():
			var cell: Cell = _todo.pop_front()
			if cell.state != CellState.WAITING or _cells.get(cell.key) != cell:
				continue
			cell.state = CellState.RUNNING
			job.cells.append(cell)
		if job.cells.is_empty():
			return
		snapshot.busy = true
		job.task = WorkerThreadPool.add_task(_run.bind(job), false, "Terrain trees")
		_jobs.append(job)


## Worker-thread entry point. Only reads its job's inputs and writes `job.results`.
static func _run(job: Job) -> void:
	for cell: Cell in job.cells:
		job.results.append(job.settings.scatter(job.snapshot.generator, cell.key, cell.origin))


## Waits for (frees) finished jobs and stores their cells.
func collect(center: Vector2) -> void:
	for i: int in range(_jobs.size() - 1, -1, -1):
		var job: Job = _jobs[i]
		if not WorkerThreadPool.is_task_completed(job.task):
			continue
		WorkerThreadPool.wait_for_task_completion(job.task)
		_jobs.remove_at(i)
		job.snapshot.busy = false
		if job.generation != _generation:
			continue
		for n: int in job.cells.size():
			var cell: Cell = job.cells[n]
			cell.state = CellState.DONE
			cell.data = job.results[n]
			if cell.data.count == 0:
				continue
			var chunk_key: Vector2i = cell.key / CHUNK_CELLS
			var chunk: Chunk = _chunks.get(chunk_key)
			if chunk == null:
				chunk = Chunk.new()
				chunk.key = chunk_key
				_chunks[chunk_key] = chunk
			chunk.dirty = true
			var dist: float = TerrainUtils.rect_distance(center, cell.origin, _cell_size)
			if dist <= _mesh_reach():
				_make_meshes(cell, dist)


## Blocks until every running job is done, then removes all trees.
func wait_for_jobs() -> void:
	for job: Job in _jobs:
		WorkerThreadPool.wait_for_task_completion(job.task)
		job.snapshot.busy = false
	_jobs.clear()
	clear()


## Removes all trees. Running jobs finish on their own; their results are dropped.
func clear() -> void:
	_generation += 1
	for cell: Cell in _meshed.values():
		_free_meshes(cell)
	_meshed.clear()
	for chunk: Chunk in _chunks.values():
		if chunk.instance:
			chunk.instance.queue_free()
	_chunks.clear()
	_cells.clear()
	_todo.clear()
	for entity: Node3D in _entities.values():
		entity.queue_free()
	_entities.clear()
	for entity: Node3D in _entity_pool:
		entity.queue_free()
	_entity_pool.clear()
	_spawn_queue.clear()


## Per frame: moves the shaders' crossfade centre and makes a few queued entities.
func update_view(center: Vector2) -> void:
	if _settings == null:
		return
	var world_center: Vector3 = _terrain.to_global(Vector3(center.x, 0.0, center.y))
	if world_center != _lod_center:
		_lod_center = world_center
		for material: ShaderMaterial in _materials:
			material.set_shader_parameter(&"lod_center", world_center)
	_spawn_entities()


## True once the trees around `center` are scattered and drawn, the billboards baked and the
## nearby entities made (see Terrain.is_loaded()). Far cells may still be scattering.
func is_loaded(center: Vector2) -> bool:
	if _terrain.trees == null or _terrain.generator == null:
		return true
	if _stale:
		return false
	if _settings == null:
		return true
	if _impostor_material and _baker == null:
		return false
	if not _spawn_queue.is_empty():
		return false
	var reach: float = maxf(_mesh_reach(), _settings.entity_radius)
	var lo: Vector2i = _key_at(center - Vector2.ONE * reach)
	var hi: Vector2i = _key_at(center + Vector2.ONE * reach)
	for z: int in range(lo.y, hi.y + 1):
		for x: int in range(lo.x, hi.x + 1):
			var cell: Cell = _cells.get(Vector2i(x, z))
			if cell and cell.state != CellState.DONE \
					and TerrainUtils.rect_distance(center, cell.origin, _cell_size) <= reach:
				return false
	return true


## Camera clearance (shading/camera_clearance.gdshaderinc): the point to keep in view, world
## space. Per frame.
func set_clearance(enabled: bool, target: Vector3) -> void:
	for material: ShaderMaterial in _materials:
		material.set_shader_parameter(&"clearance_enabled", enabled)
		if enabled:
				material.set_shader_parameter(&"clearance_target", target)


## Trunk circles (x, z, radius in the terrain's space, grass_clearing included) reaching into
## the square with corner `origin` and side `size`, or null while trees there are still being
## scattered. Empty without trees.
func clearings(origin: Vector2, size: float) -> Variant:
	if _stale:
		return null
	var out: PackedFloat32Array = PackedFloat32Array()
	if _settings == null:
		return out
	var lo: Vector2i = _key_at(origin - Vector2.ONE * _clearing)
	var hi: Vector2i = _key_at(origin + Vector2.ONE * (size + _clearing))
	for z: int in range(lo.y, hi.y + 1):
		for x: int in range(lo.x, hi.x + 1):
			var cell: Cell = _cells.get(Vector2i(x, z))
			if cell == null:
				continue
			if cell.state != CellState.DONE:
				return null
			var trees: PackedFloat32Array = cell.data.trees
			for n: int in cell.data.count:
				var r: int = n * TreeScatter.RECORD
				var radius: float = _settings.get_trunk_radius(int(trees[r + 3]), trees[r + 4]) \
						+ _settings.grass_clearing
				var tx: float = trees[r]
				var tz: float = trees[r + 2]
				if tx + radius < origin.x or tx - radius > origin.x + size \
						or tz + radius < origin.y or tz - radius > origin.y + size:
					continue
				out.append_array([tx, tz, radius])
	return out


# --- Building -----------------------------------------------------------------------

func _rebuild() -> void:
	clear()
	_settings = null
	_models = []
	var trees: TreeScatter = _terrain.trees
	var generator: TerrainGenerator = _terrain.generator
	if trees == null or generator == null:
		return
	# Workers only read numbers, the grove noise and the models' measurements.
	var settings: TreeScatter = trees.duplicate()
	if trees.grove_noise:
		settings.grove_noise = trees.grove_noise.duplicate()
	settings.prepare(generator.world_seed, _terrain.palette)
	if settings.get_models().is_empty():
		return
	_settings = settings
	_models = settings.get_models()
	_cell_size = settings.cell_size
	_clearing = settings.get_max_clearing()
	_per_side = ceili(generator.size / _cell_size)
	_origin = Vector2.ONE * (-_per_side * _cell_size * 0.5)
	for z: int in _per_side:
		for x: int in _per_side:
			var cell: Cell = Cell.new()
			cell.key = Vector2i(x, z)
			cell.origin = _origin + Vector2(x, z) * _cell_size
			_cells[cell.key] = cell
	_snapshots.clear()
	for i: int in MAX_JOBS:
		_snapshots.append(TerrainTileBuilder.Snapshot.new(generator))
	_sorted_at = Vector2.INF
	_make_materials()
	_bake_impostors()


## Waiting cells, nearest first. Bucketed by distance in cells, so it stays cheap for
## thousands of cells.
func _sort_todo(center: Vector2) -> void:
	_sorted_at = center
	var buckets: Array[Array] = []
	buckets.resize(_per_side * 2 + 2)
	for i: int in buckets.size():
		buckets[i] = []
	for cell: Cell in _cells.values():
		if cell.state != CellState.WAITING:
			continue
		var ring: int = mini(floori(TerrainUtils.rect_distance(center, cell.origin, _cell_size) / _cell_size),
				buckets.size() - 1)
		buckets[ring].append(cell)
	_todo.clear()
	for bucket: Array in buckets:
		for cell: Cell in bucket:
			_todo.append(cell)


## Per model: a copy of its mesh whose surfaces have their own copy of the tree material, with
## the species' textures, the model's foot and the terrain's colour settings.
func _make_materials() -> void:
	_meshes.clear()
	_materials.clear()
	_lod_center = Vector3.INF
	var template: ShaderMaterial = _settings.material
	for i: int in _models.size():
		var model: TreeSpecies.Model = _models[i]
		var species: TreeSpecies = _settings.get_model_species(i)
		var mesh: Mesh = model.mesh.duplicate() as Mesh
		if template:
			var to_mesh: Transform3D = model.fix.affine_inverse()
			var foot_local: Vector3 = to_mesh.origin
			for s: int in mesh.get_surface_count():
				var material: ShaderMaterial = template.duplicate() as ShaderMaterial
				_prepare_material(material)
				material.set_shader_parameter(&"is_leaf", model.leaf[s])
				material.set_shader_parameter(&"albedo_texture",
						species.leaf_texture if model.leaf[s] else species.trunk_texture)
				material.set_shader_parameter(&"foot_local", foot_local)
				material.set_shader_parameter(&"crown_center_local", to_mesh * model.crown_center)
				material.set_shader_parameter(&"height_local", model.height / model.fix.basis.x.length())
				mesh.surface_set_material(s, material)
		_meshes.append(mesh)

	_impostor_material = null
	if _settings.impostor_material:
		_impostor_material = _settings.impostor_material.duplicate() as ShaderMaterial
		_prepare_material(_impostor_material)
		if template:
			for param: StringName in SHARED_PARAMS:
				var value: Variant = template.get_shader_parameter(param)
				if value != null:
					_impostor_material.set_shader_parameter(param, value)
		_impostor_material.set_shader_parameter(&"baked", false)
		_impostor_material.set_shader_parameter(&"max_distance", _settings.max_distance)


## Terrain colours and distances shared by the model and billboard materials.
func _prepare_material(material: ShaderMaterial) -> void:
	var terrain_material: ShaderMaterial = _terrain.material
	if terrain_material:
		for param: StringName in TerrainGrass.COLOR_PARAMS:
			var value: Variant = terrain_material.get_shader_parameter(param)
			if value != null:
				material.set_shader_parameter(param, value)
	material.set_shader_parameter(&"lod_distance", _settings.mesh_distance)
	material.set_shader_parameter(&"lod_fade", _settings.lod_fade)
	_materials.append(material)


## Bakes the billboard atlases (a coroutine: done a couple of frames later), or reuses the
## last bake if the models and textures haven't changed.
func _bake_impostors() -> void:
	if _impostor_material == null:
		return
	var spherize_now: Variant = _settings.material.get_shader_parameter(&"spherize") if _settings.material else null
	var parts: PackedStringArray = PackedStringArray([str(_settings.frames), str(_settings.frame_resolution), str(spherize_now)])
	var textures: Array = []
	for i: int in _models.size():
		var species: TreeSpecies = _settings.get_model_species(i)
		textures.append([species.leaf_texture, species.trunk_texture])
		parts.append("%d/%d/%d" % [_models[i].mesh.get_instance_id(),
				species.leaf_texture.get_instance_id() if species.leaf_texture else 0,
				species.trunk_texture.get_instance_id() if species.trunk_texture else 0])
	var key: String = ",".join(parts)
	if _baker and key == _bake_key:
		_apply_bake()
		return

	var generation: int = _generation
	var alpha_cut: Variant = _settings.material.get_shader_parameter(&"alpha_cut") if _settings.material else null
	var spherize: Variant = _settings.material.get_shader_parameter(&"spherize") if _settings.material else null
	var baker: TreeImpostorBaker = TreeImpostorBaker.new()
	var ok: bool = await baker.bake(_terrain, _models, textures, _settings.frames,
			_settings.frame_resolution, alpha_cut if alpha_cut != null else 0.5,
			spherize if spherize != null else 0.85)
	if not ok or generation != _generation:
		return
	_baker = baker
	_bake_key = key
	_apply_bake()


## Hands the atlases and each model's frame proportions to the billboard material.
func _apply_bake() -> void:
	var data: Image = Image.create(maxi(_models.size(), 1), 1, false, Image.FORMAT_RGBAF)
	for i: int in _models.size():
		data.set_pixel(i, 0, Color(_models[i].frame_size / _models[i].height, 0.0, 0.0, 0.0))
	_impostor_material.set_shader_parameter(&"albedo_atlas", _baker.albedo)
	_impostor_material.set_shader_parameter(&"normal_atlas", _baker.normal)
	_impostor_material.set_shader_parameter(&"row_data", ImageTexture.create_from_image(data))
	_impostor_material.set_shader_parameter(&"frames", _baker.frames)
	_impostor_material.set_shader_parameter(&"rows", _baker.rows)
	_impostor_material.set_shader_parameter(&"baked", true)


# --- Models near the focus -------------------------------------------------------------

func _mesh_reach() -> float:
	return _settings.mesh_distance + _settings.lod_fade


## Gives cells in model range their MultiMeshes, frees them out of range and switches shadows.
func _update_meshes(center: Vector2) -> void:
	var reach: float = _mesh_reach()
	for key: Vector2i in _meshed.keys():
		var cell: Cell = _meshed[key]
		var dist: float = TerrainUtils.rect_distance(center, cell.origin, _cell_size)
		if dist > reach + _cell_size * 0.5:
			_free_meshes(cell)
			_meshed.erase(key)
		else:
			_set_shadows(cell, dist)
	var lo: Vector2i = _key_at(center - Vector2.ONE * reach)
	var hi: Vector2i = _key_at(center + Vector2.ONE * reach)
	for z: int in range(lo.y, hi.y + 1):
		for x: int in range(lo.x, hi.x + 1):
			var cell: Cell = _cells.get(Vector2i(x, z))
			if cell == null or cell.meshed or cell.state != CellState.DONE:
				continue
			var dist: float = TerrainUtils.rect_distance(center, cell.origin, _cell_size)
			if dist <= reach:
				_make_meshes(cell, dist)


func _make_meshes(cell: Cell, dist: float) -> void:
	cell.meshed = true
	_meshed[cell.key] = cell
	var data: TreeScatter.CellData = cell.data
	if data.count == 0:
		return
	# Known bounds, so the engine doesn't scan the buffers. Padded for crowns and wind.
	var pad: float = data.reach + 1.0
	var aabb: AABB = AABB(Vector3(cell.origin.x - pad, data.min_y - 1.0, cell.origin.y - pad),
			Vector3(_cell_size + 2.0 * pad, data.max_y - data.min_y + data.top + 2.0, _cell_size + 2.0 * pad))
	var proxies: bool = _settings.shadow_proxies
	for model: int in data.meshes:
		var buffer: PackedFloat32Array = data.meshes[model]
		var instance: MultiMeshInstance3D = _make_multimesh(_meshes[model], buffer, aabb,
				"Trees_%d_%d_%d" % [cell.key.x, cell.key.y, model])
		cell.meshes.append(instance)
		if proxies:
			instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			var proxy: MultiMeshInstance3D = _make_multimesh(_models[model].shadow_mesh, buffer, aabb,
					"TreeShadows_%d_%d_%d" % [cell.key.x, cell.key.y, model])
			proxy.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY
			cell.shadow_meshes.append(proxy)
	cell.shadows = true
	_set_shadows(cell, dist)


func _make_multimesh(mesh: Mesh, buffer: PackedFloat32Array, aabb: AABB, node_name: String) -> MultiMeshInstance3D:
	var multimesh: MultiMesh = MultiMesh.new()
	multimesh.transform_format = MultiMesh.TRANSFORM_3D
	multimesh.use_custom_data = true
	multimesh.mesh = mesh
	@warning_ignore("integer_division")
	multimesh.instance_count = buffer.size() / TreeScatter.STRIDE
	multimesh.buffer = buffer
	var instance: MultiMeshInstance3D = MultiMeshInstance3D.new()
	instance.name = node_name
	instance.multimesh = multimesh
	instance.custom_aabb = aabb
	# No owner, so trees never get serialised into the .tscn.
	_terrain.add_child(instance)
	return instance


func _set_shadows(cell: Cell, dist: float) -> void:
	var shadows: bool = dist < _settings.shadow_distance
	if shadows == cell.shadows:
		return
	cell.shadows = shadows
	if _settings.shadow_proxies:
		for proxy: MultiMeshInstance3D in cell.shadow_meshes:
			proxy.visible = shadows
		return
	for instance: MultiMeshInstance3D in cell.meshes:
		instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON if shadows \
				else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF


func _free_meshes(cell: Cell) -> void:
	for instance: MultiMeshInstance3D in cell.meshes:
		instance.queue_free()
	for instance: MultiMeshInstance3D in cell.shadow_meshes:
		instance.queue_free()
	cell.meshes.clear()
	cell.shadow_meshes.clear()
	cell.meshed = false


# --- Billboards -----------------------------------------------------------------------

## One MultiMesh with the billboards of every finished cell in the chunk.
func _build_chunk(chunk: Chunk) -> void:
	chunk.dirty = false
	if _impostor_material == null:
		return
	var buffer: PackedFloat32Array = PackedFloat32Array()
	var min_y: float = INF
	var max_y: float = -INF
	var pad: float = 0.0
	for z: int in CHUNK_CELLS:
		for x: int in CHUNK_CELLS:
			var cell: Cell = _cells.get(chunk.key * CHUNK_CELLS + Vector2i(x, z))
			if cell == null or cell.state != CellState.DONE or cell.data.count == 0:
				continue
			buffer.append_array(cell.data.impostors)
			min_y = minf(min_y, cell.data.min_y)
			max_y = maxf(max_y, cell.data.max_y + cell.data.top * 1.1)
			pad = maxf(pad, maxf(cell.data.reach, cell.data.top * 0.55))
	if buffer.is_empty():
		return
	if chunk.instance == null:
		if _impostor_mesh == null:
			_impostor_mesh = QuadMesh.new()
			_impostor_mesh.size = Vector2.ONE
			_impostor_mesh.center_offset = Vector3(0.0, 0.5, 0.0)
		var multimesh: MultiMesh = MultiMesh.new()
		multimesh.transform_format = MultiMesh.TRANSFORM_3D
		multimesh.use_custom_data = true
		multimesh.mesh = _impostor_mesh
		chunk.instance = MultiMeshInstance3D.new()
		chunk.instance.name = "TreeBillboards_%d_%d" % [chunk.key.x, chunk.key.y]
		chunk.instance.multimesh = multimesh
		chunk.instance.material_override = _impostor_material
		chunk.instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		_terrain.add_child(chunk.instance)
	var mm: MultiMesh = chunk.instance.multimesh
	@warning_ignore("integer_division")
	mm.instance_count = buffer.size() / TreeScatter.STRIDE
	mm.buffer = buffer
	var side: float = CHUNK_CELLS * _cell_size
	var corner: Vector2 = _origin + Vector2(chunk.key) * side
	pad += 1.0
	chunk.instance.custom_aabb = AABB(Vector3(corner.x - pad, min_y - 1.0, corner.y - pad),
			Vector3(side + 2.0 * pad, max_y - min_y + 2.0, side + 2.0 * pad))


# --- Entities -------------------------------------------------------------------------

## Frees entities out of range and queues the trees in range that have none. Runtime only.
func _update_entities(center: Vector2) -> void:
	_spawn_queue.clear()
	if Engine.is_editor_hint() or _settings.entity_scene == null or _settings.entity_radius <= 0.0:
		return
	var radius: float = _settings.entity_radius
	for id: Vector3i in _entities.keys():
		var entity: Node3D = _entities[id]
		if Vector2(entity.position.x, entity.position.z).distance_to(center) > radius + ENTITY_MARGIN:
			_release_entity(id)

	var lo: Vector2i = _key_at(center - Vector2.ONE * radius)
	var hi: Vector2i = _key_at(center + Vector2.ONE * radius)
	for z: int in range(lo.y, hi.y + 1):
		for x: int in range(lo.x, hi.x + 1):
			var cell: Cell = _cells.get(Vector2i(x, z))
			if cell == null or cell.state != CellState.DONE:
				continue
			var trees: PackedFloat32Array = cell.data.trees
			for n: int in cell.data.count:
				var r: int = n * TreeScatter.RECORD
				var dist: float = Vector2(trees[r], trees[r + 2]).distance_to(center)
				if dist > radius:
					continue
				var id: Vector3i = Vector3i(cell.key.x, cell.key.y, int(trees[r + 6]))
				if not _entities.has(id):
					_spawn_queue.append([dist, id, cell, n])
	_spawn_queue.sort_custom(func(a: Array, b: Array) -> bool: return a[0] < b[0])


func _spawn_entities() -> void:
	var start: int = Time.get_ticks_usec()
	var spawned: int = 0
	while not _spawn_queue.is_empty() and (spawned == 0 or Time.get_ticks_usec() - start < ENTITY_SPAWN_BUDGET_USEC):
		var item: Array = _spawn_queue.pop_front()
		var id: Vector3i = item[1]
		var cell: Cell = item[2]
		if _entities.has(id) or _cells.get(cell.key) != cell:
			continue
		var r: int = int(item[3]) * TreeScatter.RECORD
		var trees: PackedFloat32Array = cell.data.trees
		var model: int = int(trees[r + 3])
		var scale: float = trees[r + 4]
		var entity: Node3D = _entity_pool.pop_back() if not _entity_pool.is_empty() \
				else _settings.entity_scene.instantiate() as Node3D
		if entity == null or not entity.has_method(&"configure"):
			push_error("TerrainTrees: entity_scene needs a Node3D root with configure() (see TreeEntity).")
			if entity:
				entity.free()
			_spawn_queue.clear()
			return
		entity.call(&"configure", id, _settings.get_model_species(model),
				Vector3(trees[r], trees[r + 1], trees[r + 2]), trees[r + 5],
				_settings.get_trunk_radius(model, scale), _models[model].height * scale)
		_terrain.add_child(entity)
		_entities[id] = entity
		spawned += 1


func _release_entity(id: Vector3i) -> void:
	var entity: Node3D = _entities[id]
	_entities.erase(id)
	if _entity_pool.size() < ENTITY_POOL:
		_terrain.remove_child(entity)
		_entity_pool.append(entity)
	else:
		entity.queue_free()


# --- Helpers --------------------------------------------------------------------------

## Grid position of the cell holding `point`, clamped to the grid.
func _key_at(point: Vector2) -> Vector2i:
	var k: Vector2 = ((point - _origin) / _cell_size).floor()
	return Vector2i(clampi(int(k.x), 0, _per_side - 1), clampi(int(k.y), 0, _per_side - 1))
