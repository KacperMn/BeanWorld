@tool
class_name IslandShape
extends Resource
## Island in three stages: outline (jagged distance field), waterline (fixed point on it),
## then height (sea floor below, beach or cliff ramp above). Also a coarse distance-to-coast
## field, which steers broad features (where mountains may run, where landmarks go).

## Cells per side of the coast distance grid. Coarse on purpose: it never shapes the
## shoreline itself.
const COAST_GRID_CELLS: int = 128

## Coastline radii as a fraction of half the world size (x, z). Keep < 1 so
## there is always a water border before the edge.
@export var radii: Vector2 = Vector2(0.7, 0.55):
	set(v):
		radii = v
		emit_changed()

## Width of the shore transition, in normalised units (0.1 = tight, 0.4 = very gradual).
@export_range(0.05, 0.5, 0.01) var shore_width: float = 0.22:
	set(v):
		shore_width = v
		emit_changed()

## Where the shoreline sits within the shore transition (0 = open sea, 1 = fully inland).
## Higher = more of the transition is underwater. Independent of the terrain height.
@export_range(0.3, 0.95, 0.01) var waterline: float = 0.75:
	set(v):
		waterline = v
		emit_changed()

## How far the noise can push the coastline in/out.
@export_range(0.0, 0.5, 0.01) var shore_irregularity: float = 0.18:
	set(v):
		shore_irregularity = v
		emit_changed()

## Height of the sea floor in the water border (should be below your water plane).
@export var sea_floor_depth: float = -8.0:
	set(v):
		sea_floor_depth = v
		emit_changed()

## Coastline outline and beach-vs-cliff variation. Created automatically if left empty.
@export var shore_noise: FastNoiseLite:
	set(v):
		shore_noise = WorldUtils.rewatch(shore_noise, v, emit_changed)
		emit_changed()

var half_size: float = 512.0 ## Half the world's side, set by prepare().
var _coast_distances: PackedFloat32Array = PackedFloat32Array() ## Per grid cell, see get_coast_distance().
var _coast_cell_size: float = 1.0 ## Metres.


func prepare(world_seed: int, size: float) -> void:
	half_size = size * 0.5
	if shore_noise == null:
		shore_noise = WorldUtils.make_noise(160.0, 3, 0.5)
	WorldUtils.seed_noise(shore_noise, WorldUtils.sub_seed(world_seed, WorldUtils.Stream.SHORE))
	_build_coast_distance_grid()


## Takes over the prepared state of `other` (same settings, already prepared).
func copy_prepared(other: IslandShape) -> void:
	half_size = other.half_size
	_coast_distances = other._coast_distances
	_coast_cell_size = other._coast_cell_size


# --- Stages 1 and 2: outline and waterline -------------------------------------------

## 0 = open sea, 1 = fully inland. Only the outline noise shapes this.
func get_inlandness(x: float, z: float) -> float:
	# 1 on the (noise-free) coastline ellipse, 0 at its centre.
	var ellipse_distance: float = (Vector2(x, z) / half_size / radii).length()
	ellipse_distance += shore_noise.get_noise_2d(x, z) * shore_irregularity
	return clampf((1.0 - ellipse_distance) / shore_width, 0.0, 1.0)


## True where the outline puts the point below the waterline.
func is_underwater(inlandness: float) -> bool:
	return inlandness <= waterline


# --- Stage 3: height (see TerrainGenerator._compute_height()) ----------------------------------

## Height below the waterline: from sea_floor_depth up to 0 at the shore.
func get_sea_floor_height(inlandness: float) -> float:
	return lerpf(sea_floor_depth, 0.0, smoothstep(0.0, 1.0, inlandness / waterline))


## Height above the waterline: a beach or cliff ramp up to `land_relief` (the land height
## inland: base relief plus biome relief).
func get_land_height(inlandness: float, land_relief: float, x: float, z: float) -> float:
	# 0 at the waterline, 1 where the shore transition ends.
	var ramp_position: float = (inlandness - waterline) / (1.0 - waterline)
	var beach_ramp: float = smoothstep(0.0, 1.0, ramp_position)
	var cliff_ramp: float = 1.0 - pow(1.0 - ramp_position, 4.0)
	return land_relief * lerpf(beach_ramp, cliff_ramp, _cliffiness(x, z))


## 0 = beach, 1 = cliff. Sampled elsewhere in the noise so it's decorrelated from the outline.
func _cliffiness(x: float, z: float) -> float:
	var noise_value: float = shore_noise.get_noise_2d(x + 1000.0, z - 1000.0) * 0.5 + 0.5
	return smoothstep(0.35, 0.65, clampf(noise_value, 0.0, 1.0))


# --- Coast distance -------------------------------------------------------------------

## Signed distance to the main landmass's coastline in metres: positive inland, negative out
## at sea. Islets don't count as land here. Smooth but coarse (about size / COAST_GRID_CELLS).
## Bilinear lookup in the coast distance grid, whose samples sit at cell centres.
func get_coast_distance(x: float, z: float) -> float:
	var cells: int = COAST_GRID_CELLS
	# Position in grid cells, measured from the first cell centre.
	var grid_x: float = clampf((x + half_size) / _coast_cell_size - 0.5, 0.0, cells - 1.0)
	var grid_z: float = clampf((z + half_size) / _coast_cell_size - 0.5, 0.0, cells - 1.0)
	var cell_x: int = mini(int(grid_x), cells - 2)
	var cell_z: int = mini(int(grid_z), cells - 2)
	var blend_x: float = grid_x - cell_x
	var blend_z: float = grid_z - cell_z
	var near_corner: int = cell_z * cells + cell_x
	var near_row: float = lerpf(_coast_distances[near_corner], _coast_distances[near_corner + 1], blend_x)
	var far_row: float = lerpf(_coast_distances[near_corner + cells],
			_coast_distances[near_corner + cells + 1], blend_x)
	return lerpf(near_row, far_row, blend_z)


func _build_coast_distance_grid() -> void:
	var cells: int = COAST_GRID_CELLS
	_coast_cell_size = half_size * 2.0 / cells
	var is_land: PackedByteArray = PackedByteArray()
	is_land.resize(cells * cells)
	for cell_z: int in cells:
		for cell_x: int in cells:
			var x: float = -half_size + (cell_x + 0.5) * _coast_cell_size
			var z: float = -half_size + (cell_z + 0.5) * _coast_cell_size
			is_land[cell_z * cells + cell_x] = 0 if is_underwater(get_inlandness(x, z)) else 1
	_keep_largest_landmass(is_land, cells)

	# Distance from each land cell to water, and from each water cell to land. Cell centres
	# sit half a cell from the boundary, hence the shift.
	var land_to_water: PackedFloat32Array = _distance_transform(is_land, 1, cells)
	var water_to_land: PackedFloat32Array = _distance_transform(is_land, 0, cells)
	_coast_distances.resize(cells * cells)
	var half_cell: float = _coast_cell_size * 0.5
	for cell: int in cells * cells:
		_coast_distances[cell] = land_to_water[cell] - half_cell if is_land[cell] == 1 \
				else half_cell - water_to_land[cell]


## Clears every land cell that isn't part of the largest connected landmass, so features
## measured from the coast (mountains, landmarks) ignore islets. Flood fill per landmass.
func _keep_largest_landmass(is_land: PackedByteArray, cells: int) -> void:
	var landmass_of_cell: PackedInt32Array = PackedInt32Array()
	landmass_of_cell.resize(cells * cells)
	landmass_of_cell.fill(-1)
	var largest_landmass: int = -1
	var largest_size: int = 0
	var fill_stack: PackedInt32Array = PackedInt32Array()
	var next_landmass: int = 0
	for start_cell: int in cells * cells:
		if is_land[start_cell] == 0 or landmass_of_cell[start_cell] >= 0:
			continue
		var landmass_size: int = 0
		landmass_of_cell[start_cell] = next_landmass
		fill_stack.append(start_cell)
		while not fill_stack.is_empty():
			var cell: int = fill_stack[fill_stack.size() - 1]
			fill_stack.resize(fill_stack.size() - 1)
			landmass_size += 1
			var cell_x: int = cell % cells
			@warning_ignore("integer_division")
			var cell_z: int = cell / cells
			# The four side neighbours, or -1 past the grid's edge.
			for neighbor: int in [cell - 1 if cell_x > 0 else -1, cell + 1 if cell_x < cells - 1 else -1,
					cell - cells if cell_z > 0 else -1, cell + cells if cell_z < cells - 1 else -1]:
				if neighbor >= 0 and is_land[neighbor] == 1 and landmass_of_cell[neighbor] < 0:
					landmass_of_cell[neighbor] = next_landmass
					fill_stack.append(neighbor)
		if landmass_size > largest_size:
			largest_size = landmass_size
			largest_landmass = next_landmass
		next_landmass += 1
	for cell: int in cells * cells:
		if landmass_of_cell[cell] != largest_landmass:
			is_land[cell] = 0


## Two-pass chamfer distance transform: distance in metres from each cell whose mask equals
## `inside_value` to the nearest cell where it doesn't (0 for the other cells).
func _distance_transform(mask: PackedByteArray, inside_value: int, cells: int) -> PackedFloat32Array:
	var straight_step: float = _coast_cell_size
	var diagonal_step: float = straight_step * sqrt(2.0)
	var distances: PackedFloat32Array = PackedFloat32Array()
	distances.resize(cells * cells)
	for cell: int in cells * cells:
		distances[cell] = INF if mask[cell] == inside_value else 0.0
	# Forward pass: take distances from the neighbours already visited (left and the row above).
	for cell_z: int in cells:
		for cell_x: int in cells:
			var cell: int = cell_z * cells + cell_x
			if cell_x > 0:
				distances[cell] = minf(distances[cell], distances[cell - 1] + straight_step)
			if cell_z > 0:
				distances[cell] = minf(distances[cell], distances[cell - cells] + straight_step)
				if cell_x > 0:
					distances[cell] = minf(distances[cell], distances[cell - cells - 1] + diagonal_step)
				if cell_x < cells - 1:
					distances[cell] = minf(distances[cell], distances[cell - cells + 1] + diagonal_step)
	# Backward pass: the same from the other side (right and the row below).
	for cell_z: int in range(cells - 1, -1, -1):
		for cell_x: int in range(cells - 1, -1, -1):
			var cell: int = cell_z * cells + cell_x
			if cell_x < cells - 1:
				distances[cell] = minf(distances[cell], distances[cell + 1] + straight_step)
			if cell_z < cells - 1:
				distances[cell] = minf(distances[cell], distances[cell + cells] + straight_step)
				if cell_x < cells - 1:
					distances[cell] = minf(distances[cell], distances[cell + cells + 1] + diagonal_step)
				if cell_x > 0:
					distances[cell] = minf(distances[cell], distances[cell + cells - 1] + diagonal_step)
	# No other cell anywhere (e.g. no land at all): treat as very far.
	for cell: int in cells * cells:
		if is_inf(distances[cell]):
			distances[cell] = half_size * 4.0
	return distances
