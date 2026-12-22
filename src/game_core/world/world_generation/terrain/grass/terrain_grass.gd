@tool
class_name TerrainGrass
extends RefCounted
## Grass near the focus, on drawn full-detail tiles only: square cells, each a MultiMesh
## scattered on a worker (GrassScatter.scatter()) from its tile's height grid.
## Main thread only; every job is waited for.

## Grass cells scattered at the same time. Each takes a few ms on a worker.
const MAX_JOBS: int = 2

## The focus must move this far (metres) before cells' blade counts are updated.
const VISIBILITY_STEP: float = 1.0
## Blade counts change in steps of 1/DENSITY_STEPS of a cell's blades.
const DENSITY_STEPS: float = 16.0

## Terrain-material uniforms the grass shader shares (see shading/terrain_color.gdshaderinc).
const COLOR_PARAMS: Array[StringName] = [&"height", &"plains_gradient", &"forest_gradient",
		&"frost_gradient", &"patch_colors", &"rock_colors", &"sand_colors", &"bark_tints",
		&"ground_noise", &"patch_size", &"patch_strength", &"patch_start", &"patch_end",
		&"detail_noise", &"detail_size", &"grain_strength", &"grain_coarse_scale"]


enum CellState {WAITING, RUNNING, DONE}


## One square of grass.
class Cell extends RefCounted:
	var key: Vector2i ## Global cell coordinate.
	var tile: TerrainTile
	var origin: Vector2 ## Corner, in the terrain's space.
	var state: CellState = CellState.WAITING
	var task: int = -1
	var generation: int = 0
	var band: int = -1 ## Distance band of the blade mesh shown (see GrassScatter.band_at()).
	var result: Array ## [buffer, count, min y, max y], set by the worker.
	var instance: MultiMeshInstance3D
	## The blades, kept to rebuild the MultiMesh when the band changes (see _set_band()).
	var buffer: PackedFloat32Array
	var aabb: AABB ## Bounds of the blades, in the cell's space.
	var count: int = 0 ## Blades in `buffer`.


var _terrain: Terrain
var _quadtree: TerrainQuadtree
var _cells: Dictionary[Vector2i, Cell] = {}
var _todo: Array[Cell] = [] ## Waiting cells, nearest first.
var _jobs: Array[Cell] = []
var _settings: GrassScatter ## Prepared private copy the workers read.
var _material: Material ## Private copy of grass.material with the terrain colours.
var _generation: int = 0
var _stale: bool = true
var _visibility_at: Vector2 = Vector2.INF ## Focus at the last visibility update.


func _init(terrain: Terrain, quadtree: TerrainQuadtree) -> void:
	_terrain = terrain
	_quadtree = quadtree


## Settings, material or terrain changed: everything is scattered again on the next update().
func mark_stale() -> void:
	_stale = true


## Drops cells that fell out of range or whose tile is no longer drawn, and queues missing ones.
func update(center: Vector2) -> void:
	if _stale:
		_stale = false
		clear()
		_settings = null
		var grass: GrassScatter = _terrain.grass
		if grass and _terrain.generator:
			# Workers only read numbers and the patch noise; mesh and material stay shared.
			_settings = grass.duplicate()
			if grass.patch_noise:
				_settings.patch_noise = grass.patch_noise.duplicate()
			_fit_blades()
			_settings.prepare(_terrain.generator.world_seed)
			_material = _make_material()
	if _settings == null or _settings.density <= 0.0 or _quadtree.quads <= 0:
		return

	var tile_size: float = _terrain.tile_size
	var per_tile: int = _settings.cells_per_tile(tile_size)
	var cell_size: float = tile_size / per_tile
	var radius: float = _settings.radius

	for key: Vector2i in _cells.keys():
		var cell: Cell = _cells[key]
		if cell.state == CellState.RUNNING:
			continue
		if not _grows_on(cell.tile) or TerrainUtils.rect_distance(center, cell.origin, cell_size) > radius + cell_size:
			_free_cell(cell)

	for tile: TerrainTile in _quadtree.tiles:
		if not _grows_on(tile) or tile.distance_to(center) > radius:
			continue
		for cz: int in per_tile:
			for cx: int in per_tile:
				var key: Vector2i = tile.coord * per_tile + Vector2i(cx, cz)
				if _cells.has(key):
					continue
				var origin: Vector2 = tile.corner + Vector2(cx, cz) * cell_size
				if TerrainUtils.rect_distance(center, origin, cell_size) > radius:
					continue
				var cell: Cell = Cell.new()
				cell.key = key
				cell.tile = tile
				cell.origin = origin
				_cells[key] = cell

	_todo.clear()
	for cell: Cell in _cells.values():
		if cell.state == CellState.WAITING:
			_todo.append(cell)
	_todo.sort_custom(func(a: Cell, b: Cell) -> bool:
		return TerrainUtils.rect_distance(center, a.origin, cell_size) \
				< TerrainUtils.rect_distance(center, b.origin, cell_size))


## Starts scatter jobs for the nearest waiting cells, once the ground near the player is built
## and the trees around the next cell are placed (grass keeps clear of their trunks).
func dispatch(center: Vector2) -> void:
	if _todo.is_empty() or _jobs.size() >= MAX_JOBS or _quadtree.ground_pending(center):
		return
	var tile_size: float = _terrain.tile_size
	var cell_size: float = tile_size / _settings.cells_per_tile(tile_size)
	while _jobs.size() < MAX_JOBS and not _todo.is_empty():
		var cell: Cell = _todo.front()
		if _cells.get(cell.key) != cell or cell.state != CellState.WAITING:
			_todo.pop_front()
			continue
		var clearings: Variant = _terrain.get_tree_clearings(cell.origin, cell_size)
		if clearings == null:
			return
		_todo.pop_front()
		var tile: TerrainTile = cell.tile
		var rng_seed: int = hash([_terrain.generator.world_seed, cell.key.x, cell.key.y])
		cell.state = CellState.RUNNING
		cell.generation = _generation
		cell.task = WorkerThreadPool.add_task(_scatter.bind(cell, _settings, cell_size,
				tile.heights, tile.colors, tile.plate_hues, tile.corner, tile.quads + 1,
				tile.size / tile.quads, rng_seed, clearings), false, "Terrain grass")
		_jobs.append(cell)


## Worker-thread entry point. Only reads its arguments and writes `cell.result`.
static func _scatter(cell: Cell, settings: GrassScatter, size: float,
		heights: PackedFloat32Array, colors: PackedColorArray, plate_hues: PackedFloat32Array,
		corner: Vector2, side: int, spacing: float, rng_seed: int,
		clearings: PackedFloat32Array) -> void:
	cell.result = settings.scatter(cell.origin, size, heights, colors, plate_hues, corner, side,
			spacing, rng_seed, clearings)


## Waits for (frees) finished scatter jobs and shows their grass.
func collect(center: Vector2) -> void:
	for i: int in range(_jobs.size() - 1, -1, -1):
		var cell: Cell = _jobs[i]
		if not WorkerThreadPool.is_task_completed(cell.task):
			continue
		WorkerThreadPool.wait_for_task_completion(cell.task)
		_jobs.remove_at(i)
		cell.task = -1
		cell.state = CellState.DONE
		if cell.generation != _generation or _cells.get(cell.key) != cell:
			continue
		_make_instance(cell, center)


## Blocks until every running job is done, then removes all grass.
func wait_for_jobs() -> void:
	for cell: Cell in _jobs:
		WorkerThreadPool.wait_for_task_completion(cell.task)
		cell.state = CellState.WAITING
		cell.task = -1
	_jobs.clear()
	clear()


## Removes all grass. Running jobs finish on their own; their results are dropped.
func clear() -> void:
	_generation += 1
	for cell: Cell in _cells.values():
		if cell.instance:
			cell.instance.queue_free()
	_cells.clear()
	_todo.clear()


## Per frame: moves the shader's fade centre and draws only the blades the shader keeps.
func update_view(center: Vector2) -> void:
	var grass: GrassScatter = _terrain.grass
	if _settings == null or grass == null:
		return
	if _material is ShaderMaterial and _material != grass.material:
		var world_center: Vector3 = _terrain.to_global(Vector3(center.x, 0.0, center.y))
		_material.set_shader_parameter(&"grass_center", world_center)
	_update_visibility(center)


## True once every grass cell around the focus is scattered and shown (see Terrain.is_loaded()).
func is_loaded() -> bool:
	if _terrain.grass == null:
		return true
	if _stale:
		return false
	for cell: Cell in _cells.values():
		if cell.state != CellState.DONE:
			return false
	return true


## Camera clearance (shading/camera_clearance.gdshaderinc): the point to keep in view, world
## space. Per frame.
func set_clearance(enabled: bool, target: Vector3) -> void:
	var material: ShaderMaterial = _material as ShaderMaterial
	if material == null or _terrain.grass == null or material == _terrain.grass.material:
		return
	material.set_shader_parameter(&"clearance_enabled", enabled)
	if enabled:
		material.set_shader_parameter(&"clearance_target", target)


func _make_instance(cell: Cell, center: Vector2) -> void:
	var count: int = cell.result[1]
	var grass: GrassScatter = _terrain.grass
	if count == 0 or grass == null:
		return
	var size: float = _terrain.tile_size / _settings.cells_per_tile(_terrain.tile_size)
	var min_y: float = cell.result[2]
	var max_y: float = cell.result[3]

	# Known bounds, so the engine doesn't scan the buffer. Padded for blade size and wind.
	var pad: float = 2.0 * _settings.get_max_blade_height()
	cell.aabb = AABB(Vector3(-pad, min_y - pad, -pad),
			Vector3(size + 2.0 * pad, max_y - min_y + 2.0 * pad, size + 2.0 * pad))
	cell.buffer = cell.result[0]
	cell.count = count
	cell.result = []

	var dist: float = TerrainUtils.rect_distance(center, cell.origin, size)
	var instance: MultiMeshInstance3D = MultiMeshInstance3D.new()
	instance.name = "Grass_%d_%d" % [cell.key.x, cell.key.y]
	instance.material_override = _material
	instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	instance.position = Vector3(cell.origin.x, 0.0, cell.origin.y)
	instance.custom_aabb = cell.aabb
	cell.instance = instance
	cell.band = -1
	_show_share(cell, dist)
	# No owner, so grass never gets serialised into the .tscn.
	_terrain.add_child(instance)


## Trims the default blade meshes to the blade texture the grass material draws.
func _fit_blades() -> void:
	var material: ShaderMaterial = _terrain.grass.material as ShaderMaterial
	if material == null:
		return
	var use_atlas: bool = material.get_shader_parameter(&"use_atlas") == true
	var shape: Texture2D = material.get_shader_parameter(&"shape_atlas" if use_atlas else &"shape_texture")
	var threshold: Variant = material.get_shader_parameter(&"alpha_cut_start")
	_settings.fit_default_meshes(shape, 2 if use_atlas else 1, threshold if threshold != null else 0.0)


## A private copy of the grass material with the terrain's colour settings, so grass matches
## the ground. The copy is never saved; the gradient textures stay shared, so editing a
## gradient shows on both. Other terrain colour changes reach the grass on the next rebuild.
func _make_material() -> Material:
	var grass: GrassScatter = _terrain.grass
	var terrain_material: ShaderMaterial = _terrain.material
	if grass.material is not ShaderMaterial or terrain_material == null:
		return grass.material
	var copy: ShaderMaterial = grass.material.duplicate()
	for param: StringName in COLOR_PARAMS:
		var value: Variant = terrain_material.get_shader_parameter(param)
		if value != null:
			copy.set_shader_parameter(param, value)
	copy.set_shader_parameter(&"fade_end", grass.radius)
	copy.set_shader_parameter(&"fade_start", grass.radius * 0.65)
	copy.set_shader_parameter(&"full_density_radius", grass.get_full_density_radius())
	copy.set_shader_parameter(&"density_exponent", grass.get_density_exponent())
	copy.set_shader_parameter(&"far_density", grass.far_density)
	copy.set_shader_parameter(&"far_widen", grass.far_widen)
	return copy


## Per cell, draws only the blades the shader keeps at the cell's nearest point (they come
## first in the buffer, see GrassScatter.STRIDE), so thinned-out blades cost nothing, hides
## cells past the grass radius, and swaps in the blade mesh for the cell's distance band.
## Moving the focus changes every cell's share only a little, so this runs once the focus has
## moved VISIBILITY_STEP metres, not every frame.
func _update_visibility(center: Vector2) -> void:
	if _cells.is_empty() or center.distance_to(_visibility_at) < VISIBILITY_STEP:
		return
	_visibility_at = center
	var size: float = _terrain.tile_size / _settings.cells_per_tile(_terrain.tile_size)
	for cell: Cell in _cells.values():
		if cell.instance:
			_show_share(cell, TerrainUtils.rect_distance(center, cell.origin, size))


func _show_share(cell: Cell, dist: float) -> void:
	var band: int = _settings.band_at(dist)
	if cell.band != band:
		_set_band(cell, band)
	var multimesh: MultiMesh = cell.instance.multimesh
	# Rounded up to steps: changing visible_instance_count makes the engine upload the whole
	# buffer again, so it must not change every frame. The shader thins blades exactly anyway
	# (it collapses the extra ones), so drawing a few more than needed only costs vertices.
	var density: float = _settings.density_at(dist)
	var shown: int = 0 if density <= 0.0 \
			else mini(multimesh.instance_count, ceili(multimesh.instance_count * ceilf(density * DENSITY_STEPS) / DENSITY_STEPS))
	if multimesh.visible_instance_count != shown:
		multimesh.visible_instance_count = shown
	cell.instance.visible = shown > 0


## Gives the cell a new MultiMesh with the blade mesh of `band`. Changing the mesh of an
## existing MultiMesh makes the engine read its whole buffer back from the GPU to work out new
## bounds, which stalls the frame for tens of ms; uploading the kept buffer again is cheap.
func _set_band(cell: Cell, band: int) -> void:
	cell.band = band
	var multimesh: MultiMesh = MultiMesh.new()
	multimesh.transform_format = MultiMesh.TRANSFORM_3D
	multimesh.use_custom_data = true
	multimesh.custom_aabb = cell.aabb
	multimesh.mesh = _settings.get_blade_mesh(band)
	multimesh.instance_count = cell.count
	multimesh.buffer = cell.buffer
	cell.instance.multimesh = multimesh


## Grass grows on drawn full-detail tiles, from their own height grid.
func _grows_on(tile: TerrainTile) -> bool:
	return tile.level == 0 and tile.shown and not tile.dead and not tile.heights.is_empty()


func _free_cell(cell: Cell) -> void:
	if cell.instance:
		cell.instance.queue_free()
		cell.instance = null
	_cells.erase(cell.key)
