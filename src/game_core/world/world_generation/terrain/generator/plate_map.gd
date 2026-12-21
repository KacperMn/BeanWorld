@tool
class_name PlateMap
extends Resource
## Tectonic plates: scattered cells whose borders become mountain ranges.
## Knows nothing about mountains, so biomes can use the plates too.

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
		warp_noise = TerrainUtils.rewatch(warp_noise, v, emit_changed)
		emit_changed()

## How far the borders are pushed around, in metres.
@export_range(0.0, 400.0, 10.0) var warp_strength: float = 120.0:
	set(v):
		warp_strength = v
		emit_changed()

## Cells per side of the lookup grid that lists, per cell, the plates that can be among the
## four nearest to any point in it. Keeps sample() from testing every plate.
const LOOKUP_RES: int = 32

var _points: PackedVector2Array = PackedVector2Array()
var _is_range: PackedByteArray = PackedByteArray() ## count * count flags: does the border between plates a, b carry a range.
var _spacing: PackedFloat64Array = PackedFloat64Array() ## count * count: distance between plate centres a, b.
var _hues: PackedFloat32Array = PackedFloat32Array()
# Lookup grid (see LOOKUP_RES). Cell k lists _candidates[_cell_start[k] .. _cell_start[k + 1]).
var _candidates: PackedInt32Array = PackedInt32Array()
var _cell_start: PackedInt32Array = PackedInt32Array()
var _lookup_min: Vector2 = Vector2.ZERO
var _lookup_step: float = 1.0


func prepare(world_seed: int, size: float) -> void:
	if warp_noise == null:
		warp_noise = TerrainUtils.make_noise(500.0, 2, 0.5)
	TerrainUtils.seed_noise(warp_noise, TerrainUtils.sub_seed(world_seed, TerrainUtils.Stream.PLATE_WARP))

	var rng: RandomNumberGenerator = RandomNumberGenerator.new()
	rng.seed = TerrainUtils.sub_seed(world_seed, TerrainUtils.Stream.PLATES)
	_place_plates(rng, size)
	_pick_range_borders(rng)
	_pick_hues()
	_build_lookup(size)


## Takes over the prepared state of `other` (same settings, already prepared), so a copy
## doesn't have to run prepare() again.
func copy_prepared(other: PlateMap) -> void:
	_points = other._points
	_is_range = other._is_range
	_spacing = other._spacing
	_hues = other._hues
	_candidates = other._candidates
	_cell_start = other._cell_start
	_lookup_min = other._lookup_min
	_lookup_step = other._lookup_step


## Index of the plate containing the point.
func get_plate(x: float, z: float) -> int:
	return int(sample(x, z).z)


## The plate centred on the origin, or -1 if there is none (even plates_per_side,
## or central_plate off).
func get_central_plate() -> int:
	var n: int = plates_per_side
	if central_plate and n % 2 == 1:
		@warning_ignore("integer_division")
		return (n / 2) * n + n / 2
	return -1


## Position of a plate's centre in terrain-local XZ.
func get_plate_center(index: int) -> Vector2:
	return _points[index]


func get_plate_count() -> int:
	return _points.size()


## Colour hue (0..1) of a plate, for display. Neighbouring plates get clearly different hues.
func get_plate_hue(index: int) -> float:
	return _hues[index]


## x = distance in metres to the nearest plate border, y = distance to the nearest border that
## carries a range (INF if none is near).
func get_border(x: float, z: float) -> Vector2:
	var hit: Vector4 = sample(x, z)
	return Vector2(hit.x, hit.y)


## Everything the plate search finds, in one go: (distance to the nearest border, distance to
## the nearest range border, nearest plate, second nearest plate). It's the costly part of a
## terrain sample, so the generator does it once per point and hands the result to the
## mountains and the biomes.
func sample(x: float, z: float) -> Vector4:
	var p: Vector2 = Vector2(x, z)
	if warp_strength > 0.0:
		p += Vector2(warp_noise.get_noise_2d(x, z), warp_noise.get_noise_2d(x + 7000.0, z - 7000.0)) \
				* warp_strength

	# The four nearest plates, sorted (squared distances). Kept in locals: small packed arrays
	# would be allocated on every call, and this runs for every vertex.
	var d0: float = INF
	var d1: float = INF
	var d2: float = INF
	var d3: float = INF
	var i0: int = 0
	var i1: int = 0
	var i2: int = 0
	var i3: int = 0
	var first: int = 0
	var last: int = _points.size()
	var use_lookup: bool = false
	var cx: int = floori((p.x - _lookup_min.x) / _lookup_step)
	var cz: int = floori((p.y - _lookup_min.y) / _lookup_step)
	if cx >= 0 and cx < LOOKUP_RES and cz >= 0 and cz < LOOKUP_RES:
		var cell: int = cz * LOOKUP_RES + cx
		first = _cell_start[cell]
		last = _cell_start[cell + 1]
		use_lookup = true
	for c: int in range(first, last):
		var i: int = _candidates[c] if use_lookup else c
		var d: float = p.distance_squared_to(_points[i])
		if d >= d3:
			continue
		if d >= d2:
			d3 = d
			i3 = i
		elif d >= d1:
			d3 = d2
			i3 = i2
			d2 = d
			i2 = i
		elif d >= d0:
			d3 = d2
			i3 = i2
			d2 = d1
			i2 = i1
			d1 = d
			i1 = i
		else:
			d3 = d2
			i3 = i2
			d2 = d1
			i2 = i1
			d1 = d0
			i1 = i0
			d0 = d
			i0 = i

	var count: int = mini(_points.size(), 4)
	var n: int = _points.size()
	# How far the point is from entering each nearby plate's cell (0 for its own plate): the
	# exact distance to the bisector with the nearest plate.
	var into1: float = (d1 - d0) / (2.0 * _spacing[i0 * n + i1]) if count > 1 else 0.0
	var into2: float = (d2 - d0) / (2.0 * _spacing[i0 * n + i2]) if count > 2 else 0.0
	var into3: float = (d3 - d0) / (2.0 * _spacing[i0 * n + i3]) if count > 3 else 0.0

	# Distance to the border between plates a and b: on their bisector, and inside both cells.
	# Taking the largest of those distances keeps it continuous around plate corners, so ranges
	# round off where they meet a border without one, instead of being cut off by it.
	var range_dist: float = INF
	if count > 1:
		range_dist = _range_distance(range_dist, i0, i1, d0, d1, 0.0, into1)
	if count > 2:
		range_dist = _range_distance(range_dist, i0, i2, d0, d2, 0.0, into2)
		range_dist = _range_distance(range_dist, i1, i2, d1, d2, into1, into2)
	if count > 3:
		range_dist = _range_distance(range_dist, i0, i3, d0, d3, 0.0, into3)
		range_dist = _range_distance(range_dist, i1, i3, d1, d3, into1, into3)
		range_dist = _range_distance(range_dist, i2, i3, d2, d3, into2, into3)

	return Vector4(into1, range_dist, i0, i1)


## `best` lowered to the distance to the border between plates a and b, if that border
## carries a range.
func _range_distance(best: float, a: int, b: int, da: float, db: float,
		into_a: float, into_b: float) -> float:
	var n: int = _points.size()
	if _is_range[a * n + b] == 0:
		return best
	var bisector: float = absf(db - da) / (2.0 * _spacing[a * n + b])
	return minf(best, maxf(bisector, maxf(into_a, into_b)))


func _place_plates(rng: RandomNumberGenerator, size: float) -> void:
	var n: int = plates_per_side
	var cell: float = size / n
	_points.resize(n * n)
	for j: int in n:
		for i: int in n:
			var center: Vector2 = Vector2(-size * 0.5 + (i + 0.5) * cell, -size * 0.5 + (j + 0.5) * cell)
			var offset: Vector2 = Vector2(rng.randf_range(-1.0, 1.0), rng.randf_range(-1.0, 1.0))
			_points[j * n + i] = center + offset * jitter * cell
	var central: int = get_central_plate()
	if central >= 0:
		_points[central] = Vector2.ZERO

	var count: int = _points.size()
	_spacing.resize(count * count)
	for a: int in count:
		for b: int in count:
			_spacing[a * count + b] = _points[a].distance_to(_points[b])


func _pick_range_borders(rng: RandomNumberGenerator) -> void:
	var count: int = _points.size()
	_is_range.resize(count * count)
	_is_range.fill(0)
	for a: int in count:
		for b: int in range(a + 1, count):
			if rng.randf() < border_density:
				_is_range[a * count + b] = 1
				_is_range[b * count + a] = 1


## Greedy colouring on the plate grid: each plate takes the hue (out of 12) farthest from
## those of its already coloured grid neighbours, diagonals included.
func _pick_hues() -> void:
	const STEPS: int = 12
	var n: int = plates_per_side
	_hues.resize(n * n)
	for j: int in n:
		for i: int in n:
			var best_hue: float = 0.0
			var best_gap: float = -1.0
			for step: int in STEPS:
				var hue: float = float(step) / STEPS
				var gap: float = 1.0
				for dj: int in range(-1, 2):
					for di: int in range(-1, 2):
						var ni: int = i + di
						var nj: int = j + dj
						var done: bool = nj < j or (nj == j and ni < i)
						if (di == 0 and dj == 0) or not done or ni < 0 or ni >= n or nj < 0:
							continue
						var d: float = absf(hue - _hues[nj * n + ni])
						gap = minf(gap, minf(d, 1.0 - d))
				if gap > best_gap + 0.001:
					best_gap = gap
					best_hue = hue
			_hues[j * n + i] = best_hue


## Per lookup cell, the plates that can be among the four nearest to some point in the cell:
## those whose nearest distance to the cell is within the 4th smallest farthest distance.
## The grid covers the world plus the warp, so warped points still land in it; points that
## don't fall back to testing every plate.
func _build_lookup(size: float) -> void:
	var count: int = _points.size()
	var extent: float = size + 2.0 * (warp_strength + 1.0)
	_lookup_step = extent / LOOKUP_RES
	_lookup_min = Vector2.ONE * (-extent * 0.5)
	_candidates.clear()
	_cell_start.resize(LOOKUP_RES * LOOKUP_RES + 1)
	var farthest: PackedFloat64Array = PackedFloat64Array()
	farthest.resize(count)
	for cz: int in LOOKUP_RES:
		for cx: int in LOOKUP_RES:
			var lo: Vector2 = _lookup_min + Vector2(cx, cz) * _lookup_step
			var hi: Vector2 = lo + Vector2.ONE * _lookup_step
			for i: int in count:
				var q: Vector2 = _points[i]
				var fx: float = maxf(absf(q.x - lo.x), absf(q.x - hi.x))
				var fz: float = maxf(absf(q.y - lo.y), absf(q.y - hi.y))
				farthest[i] = fx * fx + fz * fz
			var sorted: PackedFloat64Array = farthest.duplicate()
			sorted.sort()
			var limit: float = sorted[mini(count, 4) - 1] * 1.0001 + 1.0
			_cell_start[cz * LOOKUP_RES + cx] = _candidates.size()
			for i: int in count:
				var q: Vector2 = _points[i]
				var nx: float = maxf(0.0, maxf(lo.x - q.x, q.x - hi.x))
				var nz: float = maxf(0.0, maxf(lo.y - q.y, q.y - hi.y))
				if nx * nx + nz * nz <= limit:
					_candidates.append(i)
	_cell_start[LOOKUP_RES * LOOKUP_RES] = _candidates.size()
