@tool
class_name TerrainGrass
extends ScatterLayer
## Grass near the focus, on drawn full-detail tiles only: square cells, each a MultiMesh
## scattered on a worker (GrassScatter.scatter()) from its tile's height grid. What grows comes
## from the world (WorldDefinition.grass), how far and how densely it is drawn from the client
## (VideoSettings "Grass"). Grass keeps clear of contents' footprints: a cell waits until the
## footprints around it are settled (Terrain.get_footprints()), and is scattered again when they
## change. The cell and job life cycle comes from ScatterLayer.

## The focus must move this far (metres) before cells' blade counts are updated.
const VISIBILITY_STEP: float = 1.0
## Blade counts change in steps of 1/DENSITY_STEPS of a cell's blades.
const DENSITY_STEPS: float = 16.0
## Cells per scatter job. Jobs only start and finish once per frame, so one cell per job would
## cap grass at a couple of cells per frame however many cores are idle.
const CELLS_PER_JOB: int = 4
## Grass jobs running at the same time. Grass is the last thing a load waits for, and a cell
## is cheap, so it gets more workers than the other scatter layers.
const MAX_JOBS: int = 4


## One square of grass, on one full-detail tile.
class GrassCell extends ScatterLayer.Cell:
	var tile: TerrainTile
	var band: int = -1 ## Distance band of the blade mesh shown (see _band_at()).
	var instance: MultiMeshInstance3D
	## The blades, kept to rebuild the MultiMesh when the band changes (see _set_band()).
	var buffer: PackedFloat32Array
	var aabb: AABB ## Bounds of the blades, in the cell's space.
	var count: int = 0 ## Blades in `buffer`.


## Scatters a few grass cells. Per cell (in the order of `cells`) its ground, seed and
## footprints; each result is [buffer, count, min y, max y] (GrassScatter.scatter()).
class GrassJob extends ScatterLayer.Job:
	var settings: GrassScatter
	var cell_size: float
	var density_scale: float
	var grounds: Array[GrassScatter.Ground] = []
	var rng_seeds: PackedInt64Array = PackedInt64Array()
	var footprints: Array[Array] = [] ## Per cell: Array[ContentFootprint].

	func run() -> void:
		for index: int in cells.size():
			var cell_footprints: Array[ContentFootprint] = []
			cell_footprints.assign(footprints[index])
			results.append(settings.scatter(cells[index].origin, cell_size, grounds[index], rng_seeds[index],
					density_scale, cell_footprints))


var _terrain: Terrain
var _quadtree: TerrainQuadtree
var _settings: GrassScatter ## Prepared private copy the workers read.
var _material: Material ## Private copy of the grass material with the terrain colours.
var _visibility_at: Vector2 = Vector2.INF ## Focus at the last visibility update.


func _init(terrain: Terrain, quadtree: TerrainQuadtree) -> void:
	super(terrain)
	_terrain = terrain
	_quadtree = quadtree
	_cell_size = GrassScatter.CELL_SIZE
	_max_jobs = MAX_JOBS


## True once every grass cell around the focus is scattered and shown (see GameWorld.is_loaded()).
func is_loaded(_center: Vector2) -> bool:
	if _terrain.get_grass() == null:
		return true
	if _stale:
		return false
	for cell: Cell in _cells.values():
		if cell.state != CellState.DONE:
			return false
	return true


## Camera clearance (terrain/shading/camera_clearance.gdshaderinc), set every frame while
## active: the point to keep in view (world space) and the size of the clear area.
func set_clearance(enabled: bool, target: Vector3, radius: float, near: float) -> void:
	if not _owns_material():
		return
	WorldShading.set_clearance(_material as ShaderMaterial, enabled, target, radius, near)


## How far from the focus grass needs settled footprints: the farthest a cell can be scattered.
func get_footprint_reach() -> float:
	return _get_detail_distance() + _terrain.tile_size


func _get_detail_distance() -> float:
	return _video.grass_detail_distance if _video else 0.0


func _get_detail_fade() -> float:
	return _video.grass_detail_fade if _video else 0.0


# --- Cells ----------------------------------------------------------------------------

func _is_active() -> bool:
	return _settings != null and _settings.density > 0.0 and _quadtree.quads_per_side > 0


## Drops cells that fell out of range or whose tile is no longer drawn, and queues missing ones,
## nearest first.
func _update_cells(center: Vector2) -> void:
	var radius: float = _get_detail_distance()
	for key: Vector2i in _cells.keys():
		var cell: GrassCell = _cells[key]
		if cell.state == CellState.RUNNING:
			continue
		if not _grows_on(cell.tile) or _distance_to_cell(center, cell) > radius + _cell_size:
			_free_cell(cell)

	var cells_per_tile: int = GrassScatter.cells_per_tile(_terrain.tile_size)
	for tile: TerrainTile in _quadtree.tiles:
		if not _grows_on(tile) or tile.distance_to(center) > radius:
			continue
		for cz: int in cells_per_tile:
			for cx: int in cells_per_tile:
				var key: Vector2i = tile.coord * cells_per_tile + Vector2i(cx, cz)
				var origin: Vector2 = tile.corner + Vector2(cx, cz) * _cell_size
				if _cells.has(key) or WorldUtils.distance_to_square(center, origin, _cell_size) > radius:
					continue
				var cell: GrassCell = GrassCell.new()
				cell.key = key
				cell.tile = tile
				cell.origin = origin
				_cells[key] = cell

	_scatter_queue.clear()
	for cell: Cell in _cells.values():
		if cell.state == CellState.WAITING:
			_scatter_queue.append(cell)
	_scatter_queue.sort_custom(func(a: Cell, b: Cell) -> bool:
		return _distance_to_cell(center, a) < _distance_to_cell(center, b))


## Reachable ground is built first; grass waits for it.
func _can_start_jobs(center: Vector2) -> bool:
	return not _quadtree.ground_pending(center)


func _on_clear() -> void:
	for cell: GrassCell in _cells.values():
		if cell.instance:
			cell.instance.queue_free()


# --- Building -----------------------------------------------------------------------

func _rebuild() -> void:
	clear()
	_settings = null
	var grass: GrassScatter = _terrain.get_grass()
	var generator: TerrainGenerator = _terrain.get_generator()
	if grass == null or generator == null or _video == null:
		return
	# Workers only read numbers and the patch noise; meshes and material stay shared.
	_settings = grass.duplicate_for_workers()
	_fit_blades(grass)
	# Grass fades in where the terrain's sand fades out.
	var sand_fade: Vector2 = WorldShading.get_sand_fade_heights(_terrain.material)
	_settings.prepare(generator.world_seed, generator.biomes, sand_fade.x, sand_fade.y)
	_cell_size = _terrain.tile_size / GrassScatter.cells_per_tile(_terrain.tile_size)
	_material = _make_material(grass)


## Trims the default blade meshes to the blade texture the grass material draws.
func _fit_blades(grass: GrassScatter) -> void:
	var material: ShaderMaterial = grass.material as ShaderMaterial
	if material == null:
		return
	var use_atlas: bool = material.get_shader_parameter(&"use_atlas") == true
	var shape: Texture2D = material.get_shader_parameter(&"shape_atlas" if use_atlas else &"shape_texture")
	var threshold: Variant = material.get_shader_parameter(&"alpha_cut_start")
	_settings.fit_default_meshes(shape, 2 if use_atlas else 1, threshold if threshold != null else 0.0)


## A private copy of the grass material with the terrain's colour settings, so grass matches
## the ground, and the client's distance settings. The copy is never saved; the gradient
## textures stay shared, so editing a gradient shows on both. Other terrain colour changes
## reach the grass on the next rebuild.
func _make_material(grass: GrassScatter) -> Material:
	if grass.material is not ShaderMaterial:
		return grass.material
	var copy: ShaderMaterial = grass.material.duplicate()
	WorldShading.copy_color_uniforms(_terrain.material, copy)
	_apply_detail_distance(copy)
	copy.set_shader_parameter(&"full_density_radius", _get_full_density_radius())
	copy.set_shader_parameter(&"density_exponent", _get_density_exponent())
	copy.set_shader_parameter(&"far_density", _video.grass_far_density)
	copy.set_shader_parameter(&"far_widen", _video.grass_far_widen)
	return copy


## True when _material is this helper's own copy, so per-frame values can be set on it
## without touching the shared resource.
func _owns_material() -> bool:
	var grass: GrassScatter = _terrain.get_grass()
	return _material is ShaderMaterial and grass != null and _material != grass.material


# --- Jobs ---------------------------------------------------------------------------

func _task_name() -> String:
	return "Terrain grass"


## A job for the nearest few waiting cells whose footprints are settled (grass keeps clear of
## them).
func _create_job() -> Job:
	var job: GrassJob = GrassJob.new()
	job.settings = _settings
	job.cell_size = _cell_size
	job.density_scale = _video.grass_density_scale
	var world_seed: int = _terrain.get_generator().world_seed
	while job.cells.size() < CELLS_PER_JOB:
		var cell: GrassCell = _peek_waiting_cell()
		if cell == null:
			break
		var area: Rect2 = Rect2(cell.origin, Vector2.ONE * _cell_size).grow(_settings.content_gap)
		var footprints: Variant = _terrain.get_footprints(area, ContentFootprint.Effect.CLEAR_DECORATORS)
		if footprints == null:
			break
		_pop_waiting_cell()
		job.cells.append(cell)
		job.grounds.append(GrassScatter.Ground.new(cell.tile))
		job.rng_seeds.append(hash([world_seed, cell.key.x, cell.key.y]))
		job.footprints.append(footprints)
	return job if not job.cells.is_empty() else null


## Keeps the cell's blades and shows them, replacing what it showed before.
func _on_cell_scattered(scattered: Cell, result: Variant, center: Vector2) -> void:
	var cell: GrassCell = scattered
	if cell.instance:
		# Detached now, so the replacement below gets the same node name.
		_host.remove_child(cell.instance)
		cell.instance.queue_free()
		cell.instance = null
	var count: int = result[1]
	cell.count = count
	if count == 0:
		return
	var min_y: float = result[2]
	var max_y: float = result[3]

	# Known bounds, so the engine doesn't scan the buffer. Padded for blade size and wind.
	var padding: float = 2.0 * _settings.max_blade_height
	cell.aabb = AABB(Vector3(-padding, min_y - padding, -padding),
			Vector3(_cell_size + 2.0 * padding, max_y - min_y + 2.0 * padding, _cell_size + 2.0 * padding))
	cell.buffer = result[0]

	var dist: float = _distance_to_cell(center, cell)
	cell.band = _band_at(dist)
	cell.instance = _add_multimesh_instance("Grass_%d_%d" % [cell.key.x, cell.key.y],
			make_multimesh(_settings.get_blade_mesh(cell.band), cell.buffer, cell.aabb), cell.aabb,
			Vector3(cell.origin.x, 0.0, cell.origin.y))
	cell.instance.material_override = _material
	cell.instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_update_cell_density(cell, dist)


# --- Drawing ------------------------------------------------------------------------

## Draws only the blades the shader keeps. (The shader follows the focus by itself, see
## WorldShading.set_focus().)
func _update_view(center: Vector2) -> void:
	if _settings == null:
		return
	_update_visibility(center)


## Per cell, draws only the blades the shader keeps at the cell's nearest point (they come
## first in the buffer, see GrassScatter), so thinned-out blades cost nothing, hides
## cells past the grass radius, and swaps in the blade mesh for the cell's distance band.
## Moving the focus changes every cell's share only a little, so this runs once the focus has
## moved VISIBILITY_STEP metres, not every frame.
func _update_visibility(center: Vector2) -> void:
	if _cells.is_empty() or center.distance_to(_visibility_at) < VISIBILITY_STEP:
		return
	_visibility_at = center
	for cell: GrassCell in _cells.values():
		if cell.instance:
			_update_cell_density(cell, _distance_to_cell(center, cell))


func _update_cell_density(cell: GrassCell, dist: float) -> void:
	var band: int = _band_at(dist)
	if cell.band != band:
		_set_band(cell, band)
	var multimesh: MultiMesh = cell.instance.multimesh
	# Rounded up to steps: changing visible_instance_count makes the engine upload the whole
	# buffer again, so it must not change every frame. The shader thins blades exactly anyway
	# (it collapses the extra ones), so drawing a few more than needed only costs vertices.
	var density: float = _density_at(dist)
	var steps: float = ceilf(density * DENSITY_STEPS) / DENSITY_STEPS
	var shown: int = 0 if density <= 0.0 else mini(multimesh.instance_count, ceili(multimesh.instance_count * steps))
	if multimesh.visible_instance_count != shown:
		multimesh.visible_instance_count = shown
	cell.instance.visible = shown > 0


## Gives the cell a new MultiMesh with the blade mesh of `band`. Changing the mesh of an
## existing MultiMesh makes the engine read its whole buffer back from the GPU to work out new
## bounds, which stalls the frame for tens of ms; uploading the kept buffer again is cheap.
func _set_band(cell: GrassCell, band: int) -> void:
	cell.band = band
	cell.instance.multimesh = make_multimesh(_settings.get_blade_mesh(band), cell.buffer, cell.aabb)


# --- Thinning (VideoSettings "Grass") ------------------------------------------------

## Where thinning starts; kept inside the detail distance (where the grass ends).
func _get_full_density_radius() -> float:
	return minf(_video.grass_full_density_radius, _get_detail_distance() - 1.0)


## Exponent of the density curve: density = (dist / full density radius) ^ this, which
## multiplies the density by grass_density_falloff each time the distance doubles.
func _get_density_exponent() -> float:
	return log(_video.grass_density_falloff) / log(2.0)


## Share of blades drawn at `dist` from the focus. Mirrors the grass shader, which keeps a
## blade while its rank (custom data a) is below this; only that many are drawn.
func _density_at(dist: float) -> float:
	if dist >= _get_detail_distance():
		return 0.0
	var full_radius: float = _get_full_density_radius()
	if dist <= full_radius:
		return 1.0
	return maxf(_video.grass_far_density, pow(dist / full_radius, _get_density_exponent()))


## Distance band at `dist`: 0 within the full density radius, then one more per doubling.
func _band_at(dist: float) -> int:
	var full_radius: float = _get_full_density_radius()
	if dist <= full_radius:
		return 0
	return 1 + floori(log(dist / full_radius) / log(2.0))


# --- Helpers ------------------------------------------------------------------------

## Grass grows on drawn full-detail tiles, from their own height grid.
func _grows_on(tile: TerrainTile) -> bool:
	return tile.level == 0 and tile.shown and not tile.dead and not tile.heights.is_empty()


func _free_cell(cell: GrassCell) -> void:
	if cell.instance:
		cell.instance.queue_free()
		cell.instance = null
	_cells.erase(cell.key)
