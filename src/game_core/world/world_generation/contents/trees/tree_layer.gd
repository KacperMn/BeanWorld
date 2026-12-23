@tool
class_name TreeLayer
extends ContentLayer
## Generated trees (WorldDefinition.trees, see TreeScatter), run by WorldContents. The world is
## split into square cells. Cells within the render distance (VideoSettings.render_distance)
## are scattered on a worker, nearest first, and kept until the focus moves a cell further
## away; scattering is the same every time, so a cell comes back exactly as it was. How a tree
## is drawn depends on its distance from the focus (VideoSettings "Trees"):
## - Within tree_detail_distance: its model, from one MultiMesh per model per cell. Only cells
##   in range have these; within tree_shadow_distance they cast shadows (from stand-ins, see
##   tree_shadow_proxies).
## - Beyond: a billboard, from one MultiMesh per chunk of CHUNK_CELLS x CHUNK_CELLS cells
##   holding every model, built as its cells finish. Model and billboard crossfade per tree in
##   the shaders (tree_common.gdshaderinc).
## - At runtime, within TreeScatter.entity_radius: also an entity (TreeEntity) for collision
##   and health, over the drawn tree (ContentEntities).
## Every tree has a footprint: its trunk, which decorators keep clear of. Its id is
## "trees/<cell x>/<cell z>/<spot>". Removed trees and trees under placed blocking footprints
## are left out of what a cell draws (TreeScatter.filter_cell()), which keeps the full scatter.
## The cell and job life cycle comes from ScatterLayer.

## Prefix of every tree's id.
const ID_PREFIX: String = "trees"

## Cells per scatter job.
const CELLS_PER_JOB: int = 6

## Side of a scatter cell in metres (see TreeScatter.CELL_SIZE).
const CELL_SIZE: float = TreeScatter.CELL_SIZE

## Side of a billboard chunk, in cells.
const CHUNK_CELLS: int = 8

## Model material settings the billboards use too, so both look the same.
const SHARED_PARAMS: Array[StringName] = [&"crown_bottom", &"crown_top", &"leaf_backlight", &"alpha_cut",
		&"bark_tint", &"bark_brightness", &"bark_saturation"]


class TreeCell extends ScatterLayer.Cell:
	var scattered: TreeScatter.CellData ## Every tree the cell grows. Set once done.
	var data: TreeScatter.CellData ## What it draws: `scattered` minus removed and blocked trees.
	var model_instances: Array[MultiMeshInstance3D] = [] ## Model MultiMeshes, while in model range.
	var shadow_instances: Array[MultiMeshInstance3D] = [] ## Shadow stand-ins (tree_shadow_proxies).
	var has_models: bool = false ## Has its model MultiMeshes (in model range).
	var casts_shadows: bool = false


## Scatters a few cells, sampling the terrain from a generator snapshot it borrows. One
## TreeScatter.CellData per cell.
class TreeJob extends ScatterLayer.Job:
	var snapshot: TerrainGeneratorSnapshot
	var settings: TreeScatter

	func run() -> void:
		for cell: Cell in cells:
			results.append(settings.scatter(snapshot.generator, cell.key, cell.origin))

	func release() -> void:
		snapshot.busy = false


class Chunk extends RefCounted:
	var key: Vector2i
	var instance: MultiMeshInstance3D
	var dirty: bool = false


var _settings: TreeScatter ## Prepared private copy the workers read.
var _models: Array[TreeModel] = []
var _done_cells: Dictionary[Vector2i, TreeCell] = {} ## Done cells (scattered and kept).
var _snapshots: Array[TerrainGeneratorSnapshot] = []
var _chunks: Dictionary[Vector2i, Chunk] = {}
var _cells_with_models: Dictionary[Vector2i, TreeCell] = {}
var _origin: Vector2 = Vector2.ZERO ## Corner of the cell grid, in the world's space.
var _cells_per_side: int = 0 ## Cells per world side.
var _max_trunk_radius: float = 0.0 ## Widest trunk radius of any tree.
var _sorted_at: Vector2 = Vector2.INF ## Focus at the last _sort_scatter_queue().
## Removed trees, by (cell x, cell z, spot). World state: kept across rebuilds of the same world.
var _removed: Dictionary[Vector3i, bool] = {}

var _model_meshes: Array[Mesh] = [] ## Per model: its mesh with the tree materials.
var _impostor_material: ShaderMaterial
var _impostor_mesh: QuadMesh
var _last_bake: TreeImpostorBaker ## Last finished bake, reused while the models stay the same.
var _bake_key: String = ""


func _init(contents: WorldContents) -> void:
	super(contents)
	_cell_size = CELL_SIZE


## The render distance changed: cells are re-picked on the next update().
func invalidate_range() -> void:
	_sorted_at = Vector2.INF


func get_id_prefix() -> String:
	return ID_PREFIX


func get_footprint_effects() -> int:
	return ContentFootprint.Effect.CLEAR_DECORATORS


func _is_active() -> bool:
	return _settings != null


func _get_detail_distance() -> float:
	return _video.tree_detail_distance if _video else 0.0


func _get_detail_fade() -> float:
	return _video.tree_detail_fade if _video else 0.0


## Every tick: loads and unloads cells around the focus, updates which cells show models,
## rebuilds billboard chunks that changed and picks the trees that should have entities.
func _update_cells(center: Vector2) -> void:
	if _sorted_at.distance_to(center) > CELL_SIZE * 0.5:
		_unload_far(center)
		_sort_scatter_queue(center)
	_update_model_cells(center)
	for chunk: Chunk in _chunks.values():
		if chunk.dirty:
			_build_chunk(chunk)
	_entities.update(center, self)


## Reachable ground is built first; trees wait for it.
func _can_start_jobs(center: Vector2) -> bool:
	return not _contents.is_ground_pending(center)


func _task_name() -> String:
	return "World trees"


## A job for the nearest few waiting cells, if a generator snapshot is free.
func _create_job() -> Job:
	var snapshot: TerrainGeneratorSnapshot = TerrainGeneratorSnapshot.find_idle(_snapshots)
	if snapshot == null:
		return null
	var job: TreeJob = TreeJob.new()
	while job.cells.size() < CELLS_PER_JOB:
		var cell: Cell = _pop_waiting_cell()
		if cell == null:
			break
		job.cells.append(cell)
	if job.cells.is_empty():
		return null
	job.snapshot = snapshot
	job.settings = _settings
	snapshot.busy = true
	return job


## Keeps the cell's trees, leaves out removed and blocked ones, marks its billboard chunk and
## gives it models if in range.
func _on_cell_scattered(scattered: Cell, result: Variant, center: Vector2) -> void:
	var cell: TreeCell = scattered
	cell.scattered = result
	cell.data = _visible_trees(cell)
	_done_cells[cell.key] = cell
	if cell.scattered.count == 0:
		return
	_mark_chunk(cell)
	var dist: float = _distance_to_cell(center, cell)
	if dist <= _model_reach():
		_make_model_instances(cell, dist)


## Frees models, billboards and entities.
func _on_clear() -> void:
	for cell: TreeCell in _cells_with_models.values():
		_free_model_instances(cell)
	_cells_with_models.clear()
	_done_cells.clear()
	for chunk: Chunk in _chunks.values():
		if chunk.instance:
			chunk.instance.queue_free()
	_chunks.clear()
	_entities.clear()


## Makes a few queued entities. (The shaders follow the focus by themselves, see
## WorldShading.set_focus().)
func _update_view(_center: Vector2) -> void:
	if _settings == null:
		return
	_entities.spawn_queued(self)


## True once the trees around `center` are scattered and drawn, the billboards baked and the
## nearby entities made (see GameWorld.is_loaded()). Far cells may still be scattering.
func is_loaded(center: Vector2) -> bool:
	if _contents.get_definition() == null or _contents.get_definition().trees == null:
		return true
	if _stale:
		return false
	if _settings == null:
		return true
	if _impostor_material and _last_bake == null:
		return false
	if not super(center):
		return false
	var reach: float = maxf(_model_reach(), _settings.entity_radius)
	var min_key: Vector2i = _cell_key_at(center - Vector2.ONE * reach)
	var max_key: Vector2i = _cell_key_at(center + Vector2.ONE * reach)
	for z: int in range(min_key.y, max_key.y + 1):
		for x: int in range(min_key.x, max_key.x + 1):
			var cell: TreeCell = _cells.get(Vector2i(x, z))
			if cell and cell.state != CellState.DONE \
					and _distance_to_cell(center, cell) <= reach:
				return false
	return true


# --- Footprints and changes ---------------------------------------------------------

## Trunk circles reaching into `area`, or false while trees there are still being scattered.
func collect_footprints(area: Rect2, effects: int, found: Array[ContentFootprint]) -> bool:
	if effects & ContentFootprint.Effect.CLEAR_DECORATORS == 0:
		return true
	if _stale:
		return false
	if _settings == null:
		return true
	var reach: Rect2 = area.grow(_max_trunk_radius)
	var min_key: Vector2i = _cell_key_at(reach.position)
	var max_key: Vector2i = _cell_key_at(reach.end)
	for z: int in range(min_key.y, max_key.y + 1):
		for x: int in range(min_key.x, max_key.x + 1):
			var cell: TreeCell = _cells.get(Vector2i(x, z))
			if cell == null:
				continue
			if cell.state != CellState.DONE:
				return false
			var trees: PackedFloat32Array = cell.data.trees
			for tree: int in cell.data.count:
				var record: int = tree * TreeScatter.FLOATS_PER_TREE
				var radius: float = _settings.get_trunk_radius(int(trees[record + TreeScatter.TREE_MODEL]),
						trees[record + TreeScatter.TREE_SCALE])
				var trunk: Vector2 = Vector2(trees[record + TreeScatter.TREE_X], trees[record + TreeScatter.TREE_Z])
				if not area.grow(radius).has_point(trunk):
					continue
				found.append(ContentFootprint.circle(_tree_id(cell.key, int(trees[record + TreeScatter.TREE_SPOT])),
						trunk, radius, ContentFootprint.Effect.CLEAR_DECORATORS))
	return true


## `local_id` is "<cell x>/<cell z>/<spot>".
func remove(local_id: String) -> bool:
	var parts: PackedStringArray = local_id.split("/")
	if parts.size() != 3 or not parts[0].is_valid_int() or not parts[1].is_valid_int() \
			or not parts[2].is_valid_int():
		return false
	var key: Vector3i = Vector3i(parts[0].to_int(), parts[1].to_int(), parts[2].to_int())
	if _removed.has(key):
		return false
	_removed[key] = true
	_entities.release(_tree_id(Vector2i(key.x, key.y), key.z))
	var cell: TreeCell = _cells.get(Vector2i(key.x, key.y))
	if cell and cell.state == CellState.DONE:
		_refresh_cell(cell)
	return true


## Placed footprints changed: cells under them leave out blocked trees and level feet again.
func on_footprints_changed(area: Rect2, effects: int) -> void:
	if effects & (ContentFootprint.Effect.BLOCK_CONTENTS | ContentFootprint.Effect.FLATTEN) == 0:
		return
	var reach: Rect2 = area.grow(_max_trunk_radius)
	for cell: TreeCell in _done_cells.values():
		if reach.intersects(Rect2(cell.origin, Vector2.ONE * CELL_SIZE), true):
			_refresh_cell(cell)


func clear_changes() -> void:
	_removed.clear()


## The cell's scatter minus removed trees and trees inside placed blocking footprints, with
## feet levelled on placed flattening footprints.
func _visible_trees(cell: TreeCell) -> TreeScatter.CellData:
	var scattered: TreeScatter.CellData = cell.scattered
	if scattered.count == 0:
		return scattered
	var cell_area: Rect2 = Rect2(cell.origin, Vector2.ONE * CELL_SIZE).grow(_max_trunk_radius)
	var placed: Array[ContentFootprint] = _contents.get_placed_footprints(cell_area,
			ContentFootprint.Effect.BLOCK_CONTENTS | ContentFootprint.Effect.FLATTEN)
	var excluded: Dictionary[int, bool] = {}
	var flatten: Array[ContentFootprint] = []
	for footprint: ContentFootprint in placed:
		if footprint.has_effect(ContentFootprint.Effect.FLATTEN):
			flatten.append(footprint)
	var trees: PackedFloat32Array = scattered.trees
	for tree: int in scattered.count:
		var record: int = tree * TreeScatter.FLOATS_PER_TREE
		var spot: int = int(trees[record + TreeScatter.TREE_SPOT])
		if _removed.has(Vector3i(cell.key.x, cell.key.y, spot)):
			excluded[spot] = true
			continue
		var trunk: Vector2 = Vector2(trees[record + TreeScatter.TREE_X], trees[record + TreeScatter.TREE_Z])
		var radius: float = _settings.get_trunk_radius(int(trees[record + TreeScatter.TREE_MODEL]),
				trees[record + TreeScatter.TREE_SCALE])
		for footprint: ContentFootprint in placed:
			if footprint.has_effect(ContentFootprint.Effect.BLOCK_CONTENTS) and footprint.contains(trunk, radius):
				excluded[spot] = true
				break
	if excluded.is_empty() and flatten.is_empty():
		return scattered
	return _settings.filter_cell(scattered, excluded, flatten)


## Recomputes what a done cell draws after a removal or a footprint change, and tells the
## terrain where trunks appeared or went (decorators there grow again).
func _refresh_cell(cell: TreeCell) -> void:
	var previous: TreeScatter.CellData = cell.data
	cell.data = _visible_trees(cell)
	if cell.data == previous:
		return
	if cell.has_models:
		var dist: float = _distance_to_cell(_sorted_at, cell) if _sorted_at != Vector2.INF else 0.0
		_free_model_instances(cell)
		_make_model_instances(cell, dist)
	_mark_chunk(cell)
	_contents.notify_footprints_changed(Rect2(cell.origin, Vector2.ONE * CELL_SIZE).grow(_max_trunk_radius),
			ContentFootprint.Effect.CLEAR_DECORATORS)


func _tree_id(cell_key: Vector2i, spot: int) -> String:
	return "%s/%d/%d/%d" % [ID_PREFIX, cell_key.x, cell_key.y, spot]


# --- Entities -----------------------------------------------------------------------

func get_entity_scene() -> PackedScene:
	return _settings.entity_scene if _settings else null


func get_entity_radius() -> float:
	return _settings.entity_radius if _settings else 0.0


## Items are [cell, the cell's data, tree index in it]; a refreshed cell invalidates them.
func collect_entity_items(center: Vector2, radius: float, found: Array[Array]) -> void:
	for cell: TreeCell in get_done_cells_near(center, radius):
		var trees: PackedFloat32Array = cell.data.trees
		for tree: int in cell.data.count:
			var record: int = tree * TreeScatter.FLOATS_PER_TREE
			var dist: float = Vector2(trees[record + TreeScatter.TREE_X],
					trees[record + TreeScatter.TREE_Z]).distance_to(center)
			if dist <= radius:
				found.append([dist, _tree_id(cell.key, int(trees[record + TreeScatter.TREE_SPOT])),
						[cell, cell.data, tree]])


func is_entity_item_valid(item: Variant) -> bool:
	var cell: TreeCell = item[0]
	return is_cell_done(cell) and cell.data == item[1]


## The entity scene's root needs configure() (see TreeEntity).
func configure_entity(entity: Node3D, id: String, item: Variant) -> void:
	var data: TreeScatter.CellData = item[1]
	var record: int = int(item[2]) * TreeScatter.FLOATS_PER_TREE
	var trees: PackedFloat32Array = data.trees
	var model: int = int(trees[record + TreeScatter.TREE_MODEL])
	var scale: float = trees[record + TreeScatter.TREE_SCALE]
	if not entity.has_method(&"configure"):
		push_error("TreeLayer: TreeScatter.entity_scene needs a root with configure() (see TreeEntity).")
		return
	entity.call(&"configure", id, _settings.get_model_species(model),
			Vector3(trees[record + TreeScatter.TREE_X], trees[record + TreeScatter.TREE_Y],
					trees[record + TreeScatter.TREE_Z]), trees[record + TreeScatter.TREE_ANGLE],
			_settings.get_trunk_radius(model, scale), _models[model].height * scale)


# --- Building -----------------------------------------------------------------------

func _rebuild() -> void:
	clear()
	_settings = null
	_models = []
	var definition: WorldDefinition = _contents.get_definition()
	if definition == null or definition.trees == null or definition.terrain == null or _video == null:
		return
	var generator: TerrainGenerator = definition.terrain
	# Workers only read numbers, the cluster noise and the models' measurements.
	var settings: TreeScatter = definition.trees.duplicate_for_workers()
	settings.prepare(generator.world_seed, generator.biomes)
	if settings.get_models().is_empty():
		return
	_settings = settings
	_models = settings.get_models()
	_max_trunk_radius = settings.get_max_trunk_radius()
	_cells_per_side = ceili(generator.size / CELL_SIZE)
	_origin = Vector2.ONE * (-_cells_per_side * CELL_SIZE * 0.5)
	for z: int in _cells_per_side:
		for x: int in _cells_per_side:
			var cell: TreeCell = TreeCell.new()
			cell.key = Vector2i(x, z)
			cell.origin = _origin + Vector2(x, z) * CELL_SIZE
			_cells[cell.key] = cell
	_snapshots = TerrainGeneratorSnapshot.make_pool(generator, _max_jobs)
	_sorted_at = Vector2.INF
	_make_materials()
	_bake_impostors()


## Waiting cells within reach (see _load_radius()), nearest first. Bucketed by distance in
## cells, so it stays cheap for thousands of cells.
func _sort_scatter_queue(center: Vector2) -> void:
	_sorted_at = center
	var reach: float = _load_radius()
	var buckets: Array[Array] = []
	buckets.resize(_cells_per_side * 2 + 2)
	for bucket: int in buckets.size():
		buckets[bucket] = []
	var min_key: Vector2i = _cell_key_at(center - Vector2.ONE * minf(reach, 1.0e7))
	var max_key: Vector2i = _cell_key_at(center + Vector2.ONE * minf(reach, 1.0e7))
	for z: int in range(min_key.y, max_key.y + 1):
		for x: int in range(min_key.x, max_key.x + 1):
			var cell: TreeCell = _cells.get(Vector2i(x, z))
			if cell == null or cell.state != CellState.WAITING:
				continue
			var dist: float = _distance_to_cell(center, cell)
			if dist > reach:
				continue
			buckets[mini(floori(dist / CELL_SIZE), buckets.size() - 1)].append(cell)
	_scatter_queue.clear()
	for bucket: Array in buckets:
		for cell: Cell in bucket:
			_scatter_queue.append(cell)


## Per model: a copy of its mesh whose surfaces have their own copy of the tree material, with
## the species' textures, the model's foot and the ground's colour settings.
func _make_materials() -> void:
	_model_meshes.clear()
	var template: ShaderMaterial = _settings.material
	for model_index: int in _models.size():
		var model: TreeModel = _models[model_index]
		var species: TreeSpecies = _settings.get_model_species(model_index)
		var mesh: Mesh = model.mesh.duplicate() as Mesh
		if template:
			var to_mesh: Transform3D = model.mesh_to_tree.affine_inverse()
			var foot_local: Vector3 = to_mesh.origin
			for surface: int in mesh.get_surface_count():
				var material: ShaderMaterial = template.duplicate() as ShaderMaterial
				_share_settings(material)
				material.set_shader_parameter(&"is_leaf", model.is_leaf_surface[surface])
				material.set_shader_parameter(&"albedo_texture",
						species.leaf_texture if model.is_leaf_surface[surface] else species.trunk_texture)
				material.set_shader_parameter(&"foot_local", foot_local)
				material.set_shader_parameter(&"crown_center_local", to_mesh * model.crown_center)
				material.set_shader_parameter(&"height_local", model.height / model.mesh_to_tree.basis.x.length())
				mesh.surface_set_material(surface, material)
		_model_meshes.append(mesh)

	_impostor_material = null
	if _settings.impostor_material:
		_impostor_material = _settings.impostor_material.duplicate() as ShaderMaterial
		_share_settings(_impostor_material)
		if template:
			for param: StringName in SHARED_PARAMS:
				var value: Variant = template.get_shader_parameter(param)
				if value != null:
					_impostor_material.set_shader_parameter(param, value)
		_impostor_material.set_shader_parameter(&"baked", false)


## Ground colour settings and the model-to-billboard distances, shared by the model and
## billboard materials.
func _share_settings(material: ShaderMaterial) -> void:
	WorldShading.copy_color_uniforms(_contents.ground_material, material)
	_apply_detail_distance(material)


## Bakes the billboard atlases (a coroutine: done a couple of frames later), or reuses the
## last bake if the models and textures haven't changed.
func _bake_impostors() -> void:
	if _impostor_material == null:
		return
	var alpha_cut: float = WorldShading.get_float(_settings.material, &"alpha_cut", 0.5)
	var spherize: float = WorldShading.get_float(_settings.material, &"spherize", 0.85)
	var frames: int = _video.tree_billboard_frames
	var resolution: int = _video.tree_billboard_resolution
	# Everything the bake depends on, to tell whether the last one can be reused.
	var key_parts: PackedStringArray = PackedStringArray([str(frames), str(resolution),
			str(alpha_cut), str(spherize)])
	var textures: Array = []
	for model: int in _models.size():
		var species: TreeSpecies = _settings.get_model_species(model)
		textures.append([species.leaf_texture, species.trunk_texture])
		key_parts.append("%d/%d/%d" % [_models[model].mesh.get_instance_id(),
				species.leaf_texture.get_instance_id() if species.leaf_texture else 0,
				species.trunk_texture.get_instance_id() if species.trunk_texture else 0])
	var key: String = ",".join(key_parts)
	if _last_bake and key == _bake_key:
		_apply_bake()
		return

	var generation: int = _generation
	var baker: TreeImpostorBaker = TreeImpostorBaker.new()
	var ok: bool = await baker.bake(_host, _models, textures, frames, resolution, alpha_cut, spherize)
	if not ok or generation != _generation:
		return
	_last_bake = baker
	_bake_key = key
	_apply_bake()


## Hands the atlases and each model's frame proportions to the billboard material.
func _apply_bake() -> void:
	var row_data: Image = Image.create(maxi(_models.size(), 1), 1, false, Image.FORMAT_RGBAF)
	for model: int in _models.size():
		row_data.set_pixel(model, 0, Color(_models[model].frame_size / _models[model].height, 0.0, 0.0, 0.0))
	_impostor_material.set_shader_parameter(&"albedo_atlas", _last_bake.albedo_atlas)
	_impostor_material.set_shader_parameter(&"normal_atlas", _last_bake.normal_atlas)
	_impostor_material.set_shader_parameter(&"row_data", ImageTexture.create_from_image(row_data))
	_impostor_material.set_shader_parameter(&"frames", _last_bake.frames)
	_impostor_material.set_shader_parameter(&"rows", _last_bake.rows)
	_impostor_material.set_shader_parameter(&"baked", true)


# --- Loading and unloading ------------------------------------------------------------

## Cells whose nearest point is within this distance are scattered: the render distance, but
## never less than the trees the focus needs (models, entities) or the terrain needs settled
## footprints for (WorldContents.get_footprint_radius()), so those never wait on a cell that
## won't load.
func _load_radius() -> float:
	var reach: float = maxf(_model_reach(), _settings.entity_radius)
	reach = maxf(reach, _contents.get_footprint_radius() + _max_trunk_radius)
	return maxf(reach, _contents.get_render_radius())


## Forgets done cells a cell beyond the load radius: frees their models and drops their trees
## from the billboards. Cells still scattering are left; they go on the next pass.
func _unload_far(center: Vector2) -> void:
	var limit: float = _load_radius() + CELL_SIZE
	for key: Vector2i in _done_cells.keys():
		var cell: TreeCell = _done_cells[key]
		if _distance_to_cell(center, cell) <= limit:
			continue
		_done_cells.erase(key)
		if cell.has_models:
			_free_model_instances(cell)
			_cells_with_models.erase(key)
		if cell.data and cell.data.count > 0:
			_mark_chunk(cell)
		cell.scattered = null
		cell.data = null
		cell.state = CellState.WAITING


## Marks the billboard chunk holding `cell` for a rebuild, creating it if needed.
func _mark_chunk(cell: TreeCell) -> void:
	var chunk_key: Vector2i = cell.key / CHUNK_CELLS
	var chunk: Chunk = _chunks.get(chunk_key)
	if chunk == null:
		chunk = Chunk.new()
		chunk.key = chunk_key
		_chunks[chunk_key] = chunk
	chunk.dirty = true


# --- Models near the focus -------------------------------------------------------------

## Models are drawn up to the detail distance (crossfading into billboards before it).
func _model_reach() -> float:
	return _get_detail_distance()


## Gives cells in model range their MultiMeshes, frees them out of range and switches shadows.
func _update_model_cells(center: Vector2) -> void:
	var reach: float = _model_reach()
	for key: Vector2i in _cells_with_models.keys():
		var cell: TreeCell = _cells_with_models[key]
		var dist: float = _distance_to_cell(center, cell)
		if dist > reach + CELL_SIZE * 0.5:
			_free_model_instances(cell)
			_cells_with_models.erase(key)
		else:
			_set_shadows(cell, dist)
	var min_key: Vector2i = _cell_key_at(center - Vector2.ONE * reach)
	var max_key: Vector2i = _cell_key_at(center + Vector2.ONE * reach)
	for z: int in range(min_key.y, max_key.y + 1):
		for x: int in range(min_key.x, max_key.x + 1):
			var cell: TreeCell = _cells.get(Vector2i(x, z))
			if cell == null or cell.has_models or cell.state != CellState.DONE:
				continue
			var dist: float = _distance_to_cell(center, cell)
			if dist <= reach:
				_make_model_instances(cell, dist)


func _make_model_instances(cell: TreeCell, dist: float) -> void:
	cell.has_models = true
	_cells_with_models[cell.key] = cell
	var data: TreeScatter.CellData = cell.data
	if data.count == 0:
		return
	# Known bounds, so the engine doesn't scan the buffers. Padded for crowns and wind.
	var padding: float = data.max_crown_radius + 1.0
	var aabb: AABB = AABB(Vector3(cell.origin.x - padding, data.min_y - 1.0, cell.origin.y - padding),
			Vector3(CELL_SIZE + 2.0 * padding, data.max_y - data.min_y + data.max_tree_height + 2.0, CELL_SIZE + 2.0 * padding))
	var proxies: bool = _video.tree_shadow_proxies
	for model: int in data.model_buffers:
		var buffer: PackedFloat32Array = data.model_buffers[model]
		var instance: MultiMeshInstance3D = _add_multimesh_instance("Trees_%d_%d_%d" % [cell.key.x, cell.key.y, model],
				make_multimesh(_model_meshes[model], buffer, aabb), aabb)
		cell.model_instances.append(instance)
		if proxies:
			instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			var proxy: MultiMeshInstance3D = _add_multimesh_instance("TreeShadows_%d_%d_%d" % [cell.key.x, cell.key.y, model],
					make_multimesh(_models[model].shadow_mesh, buffer, aabb), aabb)
			proxy.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY
			cell.shadow_instances.append(proxy)
	cell.casts_shadows = true
	_set_shadows(cell, dist)


func _set_shadows(cell: TreeCell, dist: float) -> void:
	var casts_shadows: bool = dist < _video.tree_shadow_distance
	if casts_shadows == cell.casts_shadows:
		return
	cell.casts_shadows = casts_shadows
	if not cell.shadow_instances.is_empty():
		for proxy: MultiMeshInstance3D in cell.shadow_instances:
			proxy.visible = casts_shadows
		return
	for instance: MultiMeshInstance3D in cell.model_instances:
		instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON if casts_shadows \
				else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF


func _free_model_instances(cell: TreeCell) -> void:
	for instance: MultiMeshInstance3D in cell.model_instances:
		instance.queue_free()
	for instance: MultiMeshInstance3D in cell.shadow_instances:
		instance.queue_free()
	cell.model_instances.clear()
	cell.shadow_instances.clear()
	cell.has_models = false


# --- Billboards -----------------------------------------------------------------------

## One MultiMesh with the billboards of every finished cell in the chunk.
func _build_chunk(chunk: Chunk) -> void:
	chunk.dirty = false
	if _impostor_material == null:
		return
	var buffer: PackedFloat32Array = PackedFloat32Array()
	var min_y: float = INF
	var max_y: float = - INF
	var padding: float = 0.0
	for z: int in CHUNK_CELLS:
		for x: int in CHUNK_CELLS:
			var cell: TreeCell = _cells.get(chunk.key * CHUNK_CELLS + Vector2i(x, z))
			if cell == null or cell.state != CellState.DONE or cell.data.count == 0:
				continue
			buffer.append_array(cell.data.billboard_buffer)
			min_y = minf(min_y, cell.data.min_y)
			max_y = maxf(max_y, cell.data.max_y + cell.data.max_tree_height * 1.1)
			padding = maxf(padding, maxf(cell.data.max_crown_radius, cell.data.max_tree_height * 0.55))
	if buffer.is_empty():
		# Every cell in it was unloaded (or is empty).
		if chunk.instance:
			chunk.instance.queue_free()
		_chunks.erase(chunk.key)
		return
	var side: float = CHUNK_CELLS * CELL_SIZE
	var corner: Vector2 = _origin + Vector2(chunk.key) * side
	padding += 1.0
	var aabb: AABB = AABB(Vector3(corner.x - padding, min_y - 1.0, corner.y - padding),
			Vector3(side + 2.0 * padding, max_y - min_y + 2.0, side + 2.0 * padding))
	if _impostor_mesh == null:
		_impostor_mesh = QuadMesh.new()
		_impostor_mesh.size = Vector2.ONE
		_impostor_mesh.center_offset = Vector3(0.0, 0.5, 0.0)
	var multimesh: MultiMesh = make_multimesh(_impostor_mesh, buffer, aabb)
	if chunk.instance:
		chunk.instance.multimesh = multimesh
		chunk.instance.custom_aabb = aabb
		return
	chunk.instance = _add_multimesh_instance("TreeBillboards_%d_%d" % [chunk.key.x, chunk.key.y], multimesh, aabb)
	chunk.instance.material_override = _impostor_material
	chunk.instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF


# --- Helpers --------------------------------------------------------------------------

## The scattered cells reaching within `radius` of `center` (the square around it).
func get_done_cells_near(center: Vector2, radius: float) -> Array[TreeCell]:
	var found: Array[TreeCell] = []
	var min_key: Vector2i = _cell_key_at(center - Vector2.ONE * radius)
	var max_key: Vector2i = _cell_key_at(center + Vector2.ONE * radius)
	for z: int in range(min_key.y, max_key.y + 1):
		for x: int in range(min_key.x, max_key.x + 1):
			var cell: TreeCell = _cells.get(Vector2i(x, z))
			if cell and cell.state == CellState.DONE:
				found.append(cell)
	return found


## `cell` is still part of the current scatter and done (not dropped by a rebuild or unload).
func is_cell_done(cell: TreeCell) -> bool:
	return _cells.get(cell.key) == cell and cell.state == CellState.DONE


## Grid position of the cell holding `point`, clamped to the grid.
func _cell_key_at(point: Vector2) -> Vector2i:
	var grid_position: Vector2 = ((point - _origin) / CELL_SIZE).floor()
	return Vector2i(clampi(int(grid_position.x), 0, _cells_per_side - 1),
			clampi(int(grid_position.y), 0, _cells_per_side - 1))
