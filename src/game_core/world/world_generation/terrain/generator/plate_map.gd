@tool
class_name PlateMap
extends Resource
## Tectonic plates: scattered cells whose borders become mountain ranges (MountainRange) and
## whose areas become biomes (BiomeMap). Knows nothing about either.

## Plates per world side. Total plates = this squared.
@export_range(2, 6, 1) var plates_per_side: int = 3:
	set(v):
		plates_per_side = v
		emit_changed()

## With an odd plates_per_side, the middle plate is centred on the world origin,
## which keeps the island's middle away from any border.
@export var central_plate: bool = true:
	set(v):
		central_plate = v
		emit_changed()

## How far plate centres wander from an even grid (fraction of a cell).
@export_range(0.0, 0.45, 0.05) var jitter: float = 0.35:
	set(v):
		jitter = v
		emit_changed()

## Fraction of plate borders that become mountain ranges.
@export_range(0.0, 1.0, 0.05) var border_density: float = 0.6:
	set(v):
		border_density = v
		emit_changed()

## Bends the borders so they aren't straight lines. Created automatically if left empty.
@export var warp_noise: FastNoiseLite:
	set(v):
		warp_noise = WorldUtils.rewatch(warp_noise, v, emit_changed)
		emit_changed()

## How far the borders are pushed around, in metres.
@export_range(0.0, 400.0, 10.0) var warp_strength: float = 120.0:
	set(v):
		warp_strength = v
		emit_changed()

## Cells per side of the lookup grid that lists, per cell, the plates that can be among the
## four nearest to any point in it. Keeps sample() from testing every plate.
const LOOKUP_RES: int = 32

var _plate_centers: PackedVector2Array = PackedVector2Array()
## plate_count * plate_count flags: does the border between plates a, b carry a range.
var _border_has_range: PackedByteArray = PackedByteArray()
## plate_count * plate_count: distance between the centres of plates a, b.
var _center_distances: PackedFloat64Array = PackedFloat64Array()
# Lookup grid (see LOOKUP_RES). Lookup cell c lists the plates
# _lookup_candidates[_lookup_cell_start[c] .. _lookup_cell_start[c + 1]).
var _lookup_candidates: PackedInt32Array = PackedInt32Array()
var _lookup_cell_start: PackedInt32Array = PackedInt32Array()
var _lookup_origin: Vector2 = Vector2.ZERO ## Minimum corner of the lookup grid.
var _lookup_cell_size: float = 1.0


func prepare(world_seed: int, size: float) -> void:
	if warp_noise == null:
		warp_noise = WorldUtils.make_noise(500.0, 2, 0.5)
	WorldUtils.seed_noise(warp_noise, WorldUtils.sub_seed(world_seed, WorldUtils.Stream.PLATE_WARP))

	var rng: RandomNumberGenerator = RandomNumberGenerator.new()
	rng.seed = WorldUtils.sub_seed(world_seed, WorldUtils.Stream.PLATES)
	_place_plates(rng, size)
	_pick_range_borders(rng)
	_build_lookup(size)


## Takes over the prepared state of `other` (same settings, already prepared), so a copy
## doesn't have to run prepare() again.
func copy_prepared(other: PlateMap) -> void:
	_plate_centers = other._plate_centers
	_border_has_range = other._border_has_range
	_center_distances = other._center_distances
	_lookup_candidates = other._lookup_candidates
	_lookup_cell_start = other._lookup_cell_start
	_lookup_origin = other._lookup_origin
	_lookup_cell_size = other._lookup_cell_size


## Index of the plate containing the point.
func get_plate(x: float, z: float) -> int:
	return int(sample(x, z).z)


## The plate centred on the origin, or -1 if there is none (even plates_per_side,
## or central_plate off).
func get_central_plate() -> int:
	var per_side: int = plates_per_side
	if central_plate and per_side % 2 == 1:
		@warning_ignore("integer_division")
		return (per_side / 2) * per_side + per_side / 2
	return -1


func get_plate_count() -> int:
	return _plate_centers.size()


## Everything the plate search finds, in one go:
## x = distance in metres to the nearest plate border,
## y = distance to the nearest border that carries a range (INF if none is near),
## z = nearest plate, w = second nearest plate.
## It's the costly part of a terrain sample, so TerrainGenerator.sample() does it once per
## point and hands the result to the mountains and the biomes.
func sample(x: float, z: float) -> Vector4:
	var point: Vector2 = Vector2(x, z)
	if warp_strength > 0.0:
		point += Vector2(warp_noise.get_noise_2d(x, z), warp_noise.get_noise_2d(x + 7000.0, z - 7000.0)) \
				* warp_strength

	# The four nearest plates, sorted, with their squared distances. Kept in locals: small
	# packed arrays would be allocated on every call, and this runs for every vertex.
	var dist_sq_1: float = INF
	var dist_sq_2: float = INF
	var dist_sq_3: float = INF
	var dist_sq_4: float = INF
	var plate_1: int = 0
	var plate_2: int = 0
	var plate_3: int = 0
	var plate_4: int = 0
	# Plates to test: the lookup cell's candidates, or every plate outside the lookup grid.
	var first_candidate: int = 0
	var end_candidate: int = _plate_centers.size()
	var use_lookup: bool = false
	var lookup_x: int = floori((point.x - _lookup_origin.x) / _lookup_cell_size)
	var lookup_z: int = floori((point.y - _lookup_origin.y) / _lookup_cell_size)
	if lookup_x >= 0 and lookup_x < LOOKUP_RES and lookup_z >= 0 and lookup_z < LOOKUP_RES:
		var lookup_cell: int = lookup_z * LOOKUP_RES + lookup_x
		first_candidate = _lookup_cell_start[lookup_cell]
		end_candidate = _lookup_cell_start[lookup_cell + 1]
		use_lookup = true
	for candidate: int in range(first_candidate, end_candidate):
		var plate: int = _lookup_candidates[candidate] if use_lookup else candidate
		var dist_sq: float = point.distance_squared_to(_plate_centers[plate])
		# Insert into the sorted four, shifting the farther ones down.
		if dist_sq >= dist_sq_4:
			continue
		if dist_sq >= dist_sq_3:
			dist_sq_4 = dist_sq
			plate_4 = plate
		elif dist_sq >= dist_sq_2:
			dist_sq_4 = dist_sq_3
			plate_4 = plate_3
			dist_sq_3 = dist_sq
			plate_3 = plate
		elif dist_sq >= dist_sq_1:
			dist_sq_4 = dist_sq_3
			plate_4 = plate_3
			dist_sq_3 = dist_sq_2
			plate_3 = plate_2
			dist_sq_2 = dist_sq
			plate_2 = plate
		else:
			dist_sq_4 = dist_sq_3
			plate_4 = plate_3
			dist_sq_3 = dist_sq_2
			plate_3 = plate_2
			dist_sq_2 = dist_sq_1
			plate_2 = plate_1
			dist_sq_1 = dist_sq
			plate_1 = plate

	var found: int = mini(_plate_centers.size(), 4)
	var plate_count: int = _plate_centers.size()
	# How far the point is from entering each nearby plate's cell (0 for its own plate): the
	# exact distance to the bisector with the nearest plate.
	var to_cell_2: float = (dist_sq_2 - dist_sq_1) / (2.0 * _center_distances[plate_1 * plate_count + plate_2]) \
			if found > 1 else 0.0
	var to_cell_3: float = (dist_sq_3 - dist_sq_1) / (2.0 * _center_distances[plate_1 * plate_count + plate_3]) \
			if found > 2 else 0.0
	var to_cell_4: float = (dist_sq_4 - dist_sq_1) / (2.0 * _center_distances[plate_1 * plate_count + plate_4]) \
			if found > 3 else 0.0

	# Distance to the border between plates a and b: on their bisector, and inside both cells.
	# Taking the largest of those distances keeps it continuous around plate corners, so ranges
	# round off where they meet a border without one, instead of being cut off by it.
	var range_distance: float = INF
	if found > 1:
		range_distance = _closer_range_border(range_distance, plate_1, plate_2, dist_sq_1, dist_sq_2, 0.0, to_cell_2)
	if found > 2:
		range_distance = _closer_range_border(range_distance, plate_1, plate_3, dist_sq_1, dist_sq_3, 0.0, to_cell_3)
		range_distance = _closer_range_border(range_distance, plate_2, plate_3, dist_sq_2, dist_sq_3,
				to_cell_2, to_cell_3)
	if found > 3:
		range_distance = _closer_range_border(range_distance, plate_1, plate_4, dist_sq_1, dist_sq_4, 0.0, to_cell_4)
		range_distance = _closer_range_border(range_distance, plate_2, plate_4, dist_sq_2, dist_sq_4,
				to_cell_2, to_cell_4)
		range_distance = _closer_range_border(range_distance, plate_3, plate_4, dist_sq_3, dist_sq_4,
				to_cell_3, to_cell_4)

	return Vector4(to_cell_2, range_distance, plate_1, plate_2)


## `closest` lowered to the distance to the border between plates a and b, if that border
## carries a range. `to_cell_a` / `to_cell_b`: how far the point is from entering each cell.
func _closer_range_border(closest: float, plate_a: int, plate_b: int, dist_sq_a: float, dist_sq_b: float,
		to_cell_a: float, to_cell_b: float) -> float:
	var plate_count: int = _plate_centers.size()
	if _border_has_range[plate_a * plate_count + plate_b] == 0:
		return closest
	var to_bisector: float = absf(dist_sq_b - dist_sq_a) / (2.0 * _center_distances[plate_a * plate_count + plate_b])
	return minf(closest, maxf(to_bisector, maxf(to_cell_a, to_cell_b)))


func _place_plates(rng: RandomNumberGenerator, size: float) -> void:
	var per_side: int = plates_per_side
	var grid_cell_size: float = size / per_side
	_plate_centers.resize(per_side * per_side)
	for row: int in per_side:
		for column: int in per_side:
			var grid_center: Vector2 = Vector2(-size * 0.5 + (column + 0.5) * grid_cell_size,
					-size * 0.5 + (row + 0.5) * grid_cell_size)
			var offset: Vector2 = Vector2(rng.randf_range(-1.0, 1.0), rng.randf_range(-1.0, 1.0))
			_plate_centers[row * per_side + column] = grid_center + offset * jitter * grid_cell_size
	var central: int = get_central_plate()
	if central >= 0:
		_plate_centers[central] = Vector2.ZERO

	var plate_count: int = _plate_centers.size()
	_center_distances.resize(plate_count * plate_count)
	for plate_a: int in plate_count:
		for plate_b: int in plate_count:
			_center_distances[plate_a * plate_count + plate_b] = _plate_centers[plate_a].distance_to(_plate_centers[plate_b])


func _pick_range_borders(rng: RandomNumberGenerator) -> void:
	var plate_count: int = _plate_centers.size()
	_border_has_range.resize(plate_count * plate_count)
	_border_has_range.fill(0)
	for plate_a: int in plate_count:
		for plate_b: int in range(plate_a + 1, plate_count):
			if rng.randf() < border_density:
				_border_has_range[plate_a * plate_count + plate_b] = 1
				_border_has_range[plate_b * plate_count + plate_a] = 1


## Per lookup cell, the plates that can be among the four nearest to some point in the cell:
## those whose nearest distance to the cell is within the 4th smallest farthest distance.
## The grid covers the world plus the warp, so warped points still land in it; points that
## don't fall back to testing every plate.
func _build_lookup(size: float) -> void:
	var plate_count: int = _plate_centers.size()
	var extent: float = size + 2.0 * (warp_strength + 1.0)
	_lookup_cell_size = extent / LOOKUP_RES
	_lookup_origin = Vector2.ONE * (-extent * 0.5)
	_lookup_candidates.clear()
	_lookup_cell_start.resize(LOOKUP_RES * LOOKUP_RES + 1)
	var farthest_dist_sq: PackedFloat64Array = PackedFloat64Array()
	farthest_dist_sq.resize(plate_count)
	for lookup_z: int in LOOKUP_RES:
		for lookup_x: int in LOOKUP_RES:
			var cell_min: Vector2 = _lookup_origin + Vector2(lookup_x, lookup_z) * _lookup_cell_size
			var cell_max: Vector2 = cell_min + Vector2.ONE * _lookup_cell_size
			# Squared distance from each plate centre to the cell's farthest corner.
			for plate: int in plate_count:
				var center: Vector2 = _plate_centers[plate]
				var far_x: float = maxf(absf(center.x - cell_min.x), absf(center.x - cell_max.x))
				var far_z: float = maxf(absf(center.y - cell_min.y), absf(center.y - cell_max.y))
				farthest_dist_sq[plate] = far_x * far_x + far_z * far_z
			var sorted_farthest: PackedFloat64Array = farthest_dist_sq.duplicate()
			sorted_farthest.sort()
			# Any plate nearer than this to some point of the cell may be among its four nearest.
			var max_near_dist_sq: float = sorted_farthest[mini(plate_count, 4) - 1] * 1.0001 + 1.0
			_lookup_cell_start[lookup_z * LOOKUP_RES + lookup_x] = _lookup_candidates.size()
			for plate: int in plate_count:
				var center: Vector2 = _plate_centers[plate]
				var near_x: float = maxf(0.0, maxf(cell_min.x - center.x, center.x - cell_max.x))
				var near_z: float = maxf(0.0, maxf(cell_min.y - center.y, center.y - cell_max.y))
				if near_x * near_x + near_z * near_z <= max_near_dist_sq:
					_lookup_candidates.append(plate)
	_lookup_cell_start[LOOKUP_RES * LOOKUP_RES] = _lookup_candidates.size()
