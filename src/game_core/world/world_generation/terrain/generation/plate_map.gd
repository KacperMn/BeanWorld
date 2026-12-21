@tool
class_name PlateMap
extends Resource
## Tectonic plates: scattered cells whose borders become mountain ranges.
## Knows nothing about mountains, so biomes can use the plates too.

## Plates per world side. Total plates = this squared.
@export_range(2, 6, 1) var plates_per_side := 3:
	set(v):
		plates_per_side = v
		emit_changed()

## With an odd plates_per_side, the middle plate is centred on the world origin,
## which keeps the island's middle away from any border.
@export var central_plate := true:
	set(v):
		central_plate = v
		emit_changed()

## How far plate centres wander from an even grid (fraction of a cell).
@export_range(0.0, 0.45, 0.05) var jitter := 0.35:
	set(v):
		jitter = v
		emit_changed()

## Fraction of plate borders that become mountain ranges.
@export_range(0.0, 1.0, 0.05) var border_density := 0.6:
	set(v):
		border_density = v
		emit_changed()

## Bends the borders so they aren't straight lines. Created automatically if left empty.
@export var warp_noise: FastNoiseLite:
	set(v):
		warp_noise = TerrainUtils.rewatch(warp_noise, v, emit_changed)
		emit_changed()

## How far the borders are pushed around, in metres.
@export_range(0.0, 400.0, 10.0) var warp_strength := 120.0:
	set(v):
		warp_strength = v
		emit_changed()

var _points := PackedVector2Array()
var _is_range := PackedByteArray() # count * count flags: does the border between plates a, b carry a range
var _hues := PackedFloat32Array()


func prepare(world_seed: int, size: float) -> void:
	if warp_noise == null:
		warp_noise = TerrainUtils.make_noise(500.0, 2, 0.5)
	TerrainUtils.seed_noise(warp_noise, TerrainUtils.sub_seed(world_seed, TerrainUtils.Stream.PLATE_WARP))

	var rng := RandomNumberGenerator.new()
	rng.seed = TerrainUtils.sub_seed(world_seed, TerrainUtils.Stream.PLATES)
	_place_plates(rng, size)
	_pick_range_borders(rng)
	_pick_hues()


## Index of the plate containing the point.
func get_plate(x: float, z: float) -> int:
	return int(sample(x, z).z)


## The plate centred on the origin, or -1 if there is none (even plates_per_side,
## or central_plate off).
func get_central_plate() -> int:
	var n := plates_per_side
	if central_plate and n % 2 == 1:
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
	var hit := sample(x, z)
	return Vector2(hit.x, hit.y)


## Everything the plate search finds, in one go: (distance to the nearest border, distance to
## the nearest range border, nearest plate, second nearest plate). It's the costly part of a
## terrain sample, so the generator does it once per point and hands the result to the
## mountains and the biomes.
func sample(x: float, z: float) -> Vector4:
	var p := Vector2(x, z)
	if warp_strength > 0.0:
		p += Vector2(warp_noise.get_noise_2d(x, z), warp_noise.get_noise_2d(x + 7000.0, z - 7000.0)) \
				* warp_strength

	# The four nearest plates, sorted (squared distances).
	var near_d := PackedFloat32Array([INF, INF, INF, INF])
	var near_i := PackedInt32Array([0, 0, 0, 0])
	for i in _points.size():
		var d := p.distance_squared_to(_points[i])
		if d >= near_d[3]:
			continue
		var k := 3
		while k > 0 and d < near_d[k - 1]:
			near_d[k] = near_d[k - 1]
			near_i[k] = near_i[k - 1]
			k -= 1
		near_d[k] = d
		near_i[k] = i

	var count := mini(_points.size(), 4)
	var i1 := near_i[0]
	# How far the point is from entering each nearby plate's cell (0 for its own plate): the
	# exact distance to the bisector with the nearest plate.
	var into := PackedFloat32Array([0.0, 0.0, 0.0, 0.0])
	for k in range(1, count):
		into[k] = (near_d[k] - near_d[0]) / (2.0 * _points[i1].distance_to(_points[near_i[k]]))

	# Distance to the border between plates a and b: on their bisector, and inside both cells.
	# Taking the largest of those distances keeps it continuous around plate corners, so ranges
	# round off where they meet a border without one, instead of being cut off by it.
	var range_dist := INF
	var n := _points.size()
	for a in count:
		for b in range(a + 1, count):
			if _is_range[near_i[a] * n + near_i[b]] == 0:
				continue
			var bisector := absf(near_d[b] - near_d[a]) \
					/ (2.0 * _points[near_i[a]].distance_to(_points[near_i[b]]))
			range_dist = minf(range_dist, maxf(bisector, maxf(into[a], into[b])))

	return Vector4(into[1], range_dist, i1, near_i[1])


func _place_plates(rng: RandomNumberGenerator, size: float) -> void:
	var n := plates_per_side
	var cell := size / n
	_points.resize(n * n)
	for j in n:
		for i in n:
			var center := Vector2(-size * 0.5 + (i + 0.5) * cell, -size * 0.5 + (j + 0.5) * cell)
			var offset := Vector2(rng.randf_range(-1.0, 1.0), rng.randf_range(-1.0, 1.0))
			_points[j * n + i] = center + offset * jitter * cell
	var central := get_central_plate()
	if central >= 0:
		_points[central] = Vector2.ZERO


func _pick_range_borders(rng: RandomNumberGenerator) -> void:
	var count := _points.size()
	_is_range.resize(count * count)
	_is_range.fill(0)
	for a in count:
		for b in range(a + 1, count):
			if rng.randf() < border_density:
				_is_range[a * count + b] = 1
				_is_range[b * count + a] = 1


## Greedy colouring on the plate grid: each plate takes the hue (out of 12) farthest from
## those of its already coloured grid neighbours, diagonals included.
func _pick_hues() -> void:
	const STEPS := 12
	var n := plates_per_side
	_hues.resize(n * n)
	for j in n:
		for i in n:
			var best_hue := 0.0
			var best_gap := -1.0
			for step in STEPS:
				var hue := float(step) / STEPS
				var gap := 1.0
				for dj in range(-1, 2):
					for di in range(-1, 2):
						var ni := i + di
						var nj := j + dj
						var done := nj < j or (nj == j and ni < i)
						if (di == 0 and dj == 0) or not done or ni < 0 or ni >= n or nj < 0:
							continue
						var d := absf(hue - _hues[nj * n + ni])
						gap = minf(gap, minf(d, 1.0 - d))
				if gap > best_gap + 0.001:
					best_gap = gap
					best_hue = hue
			_hues[j * n + i] = best_hue
