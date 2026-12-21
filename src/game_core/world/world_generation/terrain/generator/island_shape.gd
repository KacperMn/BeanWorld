@tool
class_name IslandShape
extends Resource
## Island in three stages: outline (jagged distance field), waterline (fixed point on it),
## then height (sea floor below, beach or cliff ramp above).

## Output of get_land_profile() at the waterline. The terrain shader's sand band is tuned around it.
const SHORE_PROFILE: float = 0.8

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
		shore_noise = TerrainUtils.rewatch(shore_noise, v, emit_changed)
		emit_changed()

## Cells per side of the coast distance field. Coarse on purpose: it only steers broad
## features (where mountains may run, where landmarks go), never the shoreline itself.
const COAST_RES: int = 128

var half_size: float = 512.0
var _coast: PackedFloat32Array = PackedFloat32Array()
var _coast_step: float = 1.0


func prepare(world_seed: int, size: float) -> void:
	half_size = size * 0.5
	if shore_noise == null:
		shore_noise = TerrainUtils.make_noise(160.0, 3, 0.5)
	TerrainUtils.seed_noise(shore_noise, TerrainUtils.sub_seed(world_seed, TerrainUtils.Stream.SHORE))
	_build_coast_field()


## Takes over the prepared state of `other` (same settings, already prepared).
func copy_prepared(other: IslandShape) -> void:
	half_size = other.half_size
	_coast = other._coast
	_coast_step = other._coast_step


# --- Stage 1: outline ---------------------------------------------------------------

## 0 = open sea, 1 = fully inland. Only the outline noise shapes this.
func get_inland(x: float, z: float) -> float:
	var d: float = (Vector2(x, z) / half_size / radii).length()
	d += shore_noise.get_noise_2d(x, z) * shore_irregularity
	return clampf((1.0 - d) / shore_width, 0.0, 1.0)


## True where the outline puts the point below the waterline.
func is_underwater(inland: float) -> bool:
	return inland <= waterline


# --- Stage 3: height ----------------------------------------------------------------

## Height for an `inland` value. `relief` is the land height above the waterline (base noise
## and biomes); it is only used on land, so callers may skip computing it under water
## (see is_underwater(), get_sea_floor_height() and get_land_height()).
func get_height(inland: float, relief: float, x: float, z: float) -> float:
	if is_underwater(inland):
		return get_sea_floor_height(inland)
	return get_land_height(inland, relief, x, z)


## Height below the waterline: from sea_floor_depth up to 0 at the shore.
func get_sea_floor_height(inland: float) -> float:
	return lerpf(sea_floor_depth, 0.0, smoothstep(0.0, 1.0, inland / waterline))


## Height above the waterline: a beach or cliff ramp up to `relief`.
func get_land_height(inland: float, relief: float, x: float, z: float) -> float:
	var t: float = (inland - waterline) / (1.0 - waterline)
	var beach: float = smoothstep(0.0, 1.0, t)
	var cliff: float = 1.0 - pow(1.0 - t, 4.0)
	return relief * lerpf(beach, cliff, _cliffiness(x, z))


## 0 = beach, 1 = cliff. Sampled elsewhere in the noise so it's decorrelated from the outline.
func _cliffiness(x: float, z: float) -> float:
	var n: float = shore_noise.get_noise_2d(x + 1000.0, z - 1000.0) * 0.5 + 0.5
	return smoothstep(0.35, 0.65, clampf(n, 0.0, 1.0))


# --- Coast distance -------------------------------------------------------------------

## Signed distance to the main landmass's coastline in metres: positive inland, negative out
## at sea. Islets don't count as land here. Smooth but coarse (about size / COAST_RES).
func get_coast_distance(x: float, z: float) -> float:
	var res: int = COAST_RES
	var fx: float = clampf((x + half_size) / _coast_step - 0.5, 0.0, res - 1.0)
	var fz: float = clampf((z + half_size) / _coast_step - 0.5, 0.0, res - 1.0)
	var i: int = mini(int(fx), res - 2)
	var j: int = mini(int(fz), res - 2)
	var tx: float = fx - i
	var tz: float = fz - j
	var k: int = j * res + i
	var top: float = lerpf(_coast[k], _coast[k + 1], tx)
	var bottom: float = lerpf(_coast[k + res], _coast[k + res + 1], tx)
	return lerpf(top, bottom, tz)


func _build_coast_field() -> void:
	var res: int = COAST_RES
	_coast_step = half_size * 2.0 / res
	var is_land: PackedByteArray = PackedByteArray()
	is_land.resize(res * res)
	for j: int in res:
		for i: int in res:
			var x: float = -half_size + (i + 0.5) * _coast_step
			var z: float = -half_size + (j + 0.5) * _coast_step
			is_land[j * res + i] = 0 if is_underwater(get_inland(x, z)) else 1
	_keep_largest_landmass(is_land, res)

	# Distance from each land cell to water, and from each water cell to land. Cell centres
	# sit half a cell from the boundary, hence the shift.
	var to_water: PackedFloat32Array = _chamfer(is_land, 1, res)
	var to_land: PackedFloat32Array = _chamfer(is_land, 0, res)
	_coast.resize(res * res)
	var half: float = _coast_step * 0.5
	for k: int in res * res:
		_coast[k] = to_water[k] - half if is_land[k] == 1 else half - to_land[k]


## Clears every land cell that isn't part of the largest connected landmass, so features
## measured from the coast (mountains, landmarks) ignore islets.
func _keep_largest_landmass(is_land: PackedByteArray, res: int) -> void:
	var label: PackedInt32Array = PackedInt32Array()
	label.resize(res * res)
	label.fill(-1)
	var best_label: int = -1
	var best_size: int = 0
	var stack: PackedInt32Array = PackedInt32Array()
	var next: int = 0
	for seed_cell: int in res * res:
		if is_land[seed_cell] == 0 or label[seed_cell] >= 0:
			continue
		var size: int = 0
		label[seed_cell] = next
		stack.append(seed_cell)
		while not stack.is_empty():
			var k: int = stack[stack.size() - 1]
			stack.resize(stack.size() - 1)
			size += 1
			var i: int = k % res
			@warning_ignore("integer_division")
			var j: int = k / res
			for n: int in [k - 1 if i > 0 else -1, k + 1 if i < res - 1 else -1,
					k - res if j > 0 else -1, k + res if j < res - 1 else -1]:
				if n >= 0 and is_land[n] == 1 and label[n] < 0:
					label[n] = next
					stack.append(n)
		if size > best_size:
			best_size = size
			best_label = next
		next += 1
	for k: int in res * res:
		if label[k] != best_label:
			is_land[k] = 0


## Two-pass chamfer distance transform: distance in metres from each cell whose mask equals
## `inside` to the nearest cell where it doesn't (0 for the other cells).
func _chamfer(mask: PackedByteArray, inside: int, res: int) -> PackedFloat32Array:
	var step: float = _coast_step
	var diag: float = step * sqrt(2.0)
	var d: PackedFloat32Array = PackedFloat32Array()
	d.resize(res * res)
	for k: int in res * res:
		d[k] = INF if mask[k] == inside else 0.0
	for j: int in res:
		for i: int in res:
			var k: int = j * res + i
			if i > 0:
				d[k] = minf(d[k], d[k - 1] + step)
			if j > 0:
				d[k] = minf(d[k], d[k - res] + step)
				if i > 0:
					d[k] = minf(d[k], d[k - res - 1] + diag)
				if i < res - 1:
					d[k] = minf(d[k], d[k - res + 1] + diag)
	for j: int in range(res - 1, -1, -1):
		for i: int in range(res - 1, -1, -1):
			var k: int = j * res + i
			if i < res - 1:
				d[k] = minf(d[k], d[k + 1] + step)
			if j < res - 1:
				d[k] = minf(d[k], d[k + res] + step)
				if i < res - 1:
					d[k] = minf(d[k], d[k + res + 1] + diag)
				if i > 0:
					d[k] = minf(d[k], d[k + res - 1] + diag)
	# No other cell anywhere (e.g. no land at all): treat as very far.
	for k: int in res * res:
		if is_inf(d[k]):
			d[k] = half_size * 4.0
	return d


# --- Shader value -------------------------------------------------------------------

## Land-ness for shading: 0 = sea floor, SHORE_PROFILE at the waterline, 1 = inland.
func get_land_profile(x: float, z: float) -> float:
	return to_profile(get_inland(x, z))


func to_profile(inland: float) -> float:
	if is_underwater(inland):
		return SHORE_PROFILE * inland / waterline
	return lerpf(SHORE_PROFILE, 1.0, (inland - waterline) / (1.0 - waterline))
