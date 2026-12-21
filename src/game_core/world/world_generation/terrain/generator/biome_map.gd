@tool
class_name BiomeMap
extends Resource
## Biomes are whole tectonic plates. Each MagicFocus claims one plate for its biome and
## becomes that biome's landmark, placed in the heart of the plate (the frostlands are the
## biome, the heart of winter is its focus). Unclaimed plates stay neutral plains.
## Mountain ranges along plate borders usually separate the biomes; where a border has no
## range, or the range has a gap, neighbouring biomes blend over blend_width.

## One biome per focus. Each claims a different plate, picked at random from the eligible ones.
@export var foci: Array[MagicFocus] = []:
	set(v):
		for f: MagicFocus in foci:
			TerrainUtils.unwatch(f, emit_changed)
		foci = v
		for f: MagicFocus in foci:
			TerrainUtils.watch(f, emit_changed)
		emit_changed()

@export_group("Placement")
## Keeps the plate on the island's centre neutral (needs PlateMap.central_plate and an odd
## plates_per_side).
@export var neutral_center: bool = true:
	set(v):
		neutral_center = v
		emit_changed()

## Plates with less land than this (fraction of their area) can't host a biome.
@export_range(0.0, 1.0, 0.05) var min_land: float = 0.5:
	set(v):
		min_land = v
		emit_changed()

@export_group("Borders")
## Width in metres over which neighbouring biomes blend where no mountains separate them.
@export_range(0.0, 300.0, 5.0) var blend_width: float = 60.0:
	set(v):
		blend_width = v
		emit_changed()

@export_group("Terrain character")
## Per-biome terrain character (hills, ridges). Created automatically if left empty.
@export var detail_noise: FastNoiseLite:
	set(v):
		detail_noise = TerrainUtils.rewatch(detail_noise, v, emit_changed)
		emit_changed()

## Wavelength of the terrain character in metres. Overrides the noise's own frequency.
@export_range(50.0, 1000.0, 10.0) var detail_wavelength: float = 200.0:
	set(v):
		detail_wavelength = v
		emit_changed()

## Extra height of the magic forest's rolling hills. 0 keeps it as flat as the plains.
@export var forest_hill_height: float = 0.0:
	set(v):
		forest_hill_height = v
		emit_changed()

## Extra height of the frostlands' ridges. 0 keeps it as flat as the plains.
@export var frost_ridge_height: float = 0.0:
	set(v):
		frost_ridge_height = v
		emit_changed()

## Grid used to survey the plates in prepare(), per world side.
const SURVEY_RES: int = 96

var _plate_biome: PackedInt32Array = PackedInt32Array() ## Per plate: MagicFocus.Biome, or -1 for neutral.
var _plate_strength: PackedFloat32Array = PackedFloat32Array() ## Per plate: the claiming focus's strength.
var _focus_plate: PackedInt32Array = PackedInt32Array() ## Per focus: the plate it claimed, or -1 if none was left.
var _positions: PackedVector2Array = PackedVector2Array() ## Landmarks of the placed foci only.


func prepare(world_seed: int, island: IslandShape, plates: PlateMap, mountains: MountainRange) -> void:
	if detail_noise == null:
		detail_noise = TerrainUtils.make_noise(detail_wavelength, 3, 0.4)
	TerrainUtils.seed_noise(detail_noise, TerrainUtils.sub_seed(world_seed, TerrainUtils.Stream.DETAIL))
	TerrainUtils.set_wavelength(detail_noise, detail_wavelength)

	var survey: Dictionary = _survey(island, plates, mountains)
	var rng: RandomNumberGenerator = RandomNumberGenerator.new()
	rng.seed = TerrainUtils.sub_seed(world_seed, TerrainUtils.Stream.FOCUS)
	_assign(rng, plates, survey)


## Takes over the prepared state of `other` (same settings, already prepared).
func copy_prepared(other: BiomeMap) -> void:
	_plate_biome = other._plate_biome
	_plate_strength = other._plate_strength
	_focus_plate = other._focus_plate
	_positions = other._positions


# --- Sampling ---------------------------------------------------------------------

## Biome weights packed in a Color: r = magic forest, g = frostlands, b = spare.
func get_weights(plates: PlateMap, x: float, z: float) -> Color:
	return get_weights_from(plates.sample(x, z))


## Same as get_weights(), from a PlateMap.sample() result.
func get_weights_from(plate: Vector4) -> Color:
	var own: int = int(plate.z)
	var other: int = int(plate.w)
	if _plate_biome[own] < 0 and _plate_biome[other] < 0:
		return Color(0.0, 0.0, 0.0, 1.0)

	# 0.5 / 0.5 on the border itself, so both sides agree there.
	var t: float = 1.0
	if blend_width > 0.0:
		t = smoothstep(0.0, 1.0, 0.5 + plate.x / blend_width)
	var w: Color = Color(0.0, 0.0, 0.0, 1.0)
	w = _add_weight(w, own, t)
	return _add_weight(w, other, 1.0 - t)


## Biomes only ever add height, so they never dig below the plains.
func get_height(x: float, z: float, w: Color) -> float:
	if forest_hill_height == 0.0 and frost_ridge_height == 0.0:
		return 0.0
	var n: float = detail_noise.get_noise_2d(x, z)
	var h: float = w.r * TerrainUtils.unit(n) * forest_hill_height
	h += w.g * pow(1.0 - absf(n), 2.0) * frost_ridge_height
	return h


func get_max_height() -> float:
	return maxf(forest_hill_height, frost_ridge_height)


## MagicFocus.Biome of a plate, or -1 if it's neutral.
func get_plate_biome(plate: int) -> int:
	return _plate_biome[plate]


## Plate claimed by a focus (index into foci), or -1 if there weren't enough eligible plates.
func get_focus_plate(focus_index: int) -> int:
	return _focus_plate[focus_index]


## Landmark positions of the placed foci, in terrain-local XZ.
func get_focus_positions() -> PackedVector2Array:
	return _positions


## Color is passed by value, hence the return.
func _add_weight(w: Color, plate: int, amount: float) -> Color:
	var biome: int = _plate_biome[plate]
	if biome >= 0:
		w[biome] = minf(w[biome] + amount * _plate_strength[plate], 1.0)
	return w


# --- Placement --------------------------------------------------------------------

## Samples the world on a coarse grid. Per plate: land fraction, and the spot deepest inside
## it (farthest from both its border and the coast, never on a mountain).
## Returns {land: PackedFloat32Array, spot: PackedVector2Array, depth: PackedFloat32Array}.
func _survey(island: IslandShape, plates: PlateMap, mountains: MountainRange) -> Dictionary:
	var count: int = plates.get_plate_count()
	var cells: PackedInt32Array = PackedInt32Array()
	var land_cells: PackedInt32Array = PackedInt32Array()
	var depth: PackedFloat32Array = PackedFloat32Array()
	var spot: PackedVector2Array = PackedVector2Array()
	cells.resize(count)
	land_cells.resize(count)
	depth.resize(count)
	spot.resize(count)

	var res: int = SURVEY_RES
	var step: float = island.half_size * 2.0 / res

	for j: int in res:
		for i: int in res:
			var x: float = -island.half_size + (i + 0.5) * step
			var z: float = -island.half_size + (j + 0.5) * step
			var hit: Vector4 = plates.sample(x, z)
			var plate: int = int(hit.z)
			cells[plate] += 1
			var c: float = island.get_coast_distance(x, z)
			if c <= 0.0:
				continue
			land_cells[plate] += 1
			var d: float = minf(hit.x, c)
			if d > depth[plate] and mountains.get_height_from(x, z, hit) <= 0.0:
				depth[plate] = d
				spot[plate] = Vector2(x, z)

	var land: PackedFloat32Array = PackedFloat32Array()
	land.resize(count)
	for p: int in count:
		land[p] = float(land_cells[p]) / maxi(cells[p], 1)
	return {land = land, spot = spot, depth = depth}


## Gives each focus its own eligible plate, in a seeded random order.
func _assign(rng: RandomNumberGenerator, plates: PlateMap, survey: Dictionary) -> void:
	var count: int = plates.get_plate_count()
	var land: PackedFloat32Array = survey.land
	var depth: PackedFloat32Array = survey.depth
	var spot: PackedVector2Array = survey.spot

	var candidates: Array[int] = []
	for p: int in count:
		if neutral_center and p == plates.get_central_plate():
			continue
		if land[p] >= min_land and depth[p] > 0.0:
			candidates.append(p)
	# Fisher-Yates with the seeded rng (Array.shuffle() would ignore the world seed).
	for i: int in range(candidates.size() - 1, 0, -1):
		var j: int = rng.randi_range(0, i)
		var tmp: int = candidates[i]
		candidates[i] = candidates[j]
		candidates[j] = tmp

	_plate_biome.resize(count)
	_plate_biome.fill(-1)
	_plate_strength.resize(count)
	_plate_strength.fill(0.0)
	_focus_plate.resize(foci.size())
	_focus_plate.fill(-1)
	_positions.clear()

	var next: int = 0
	for i: int in foci.size():
		var focus: MagicFocus = foci[i]
		if focus == null or next >= candidates.size():
			continue
		var p: int = candidates[next]
		next += 1
		_plate_biome[p] = int(focus.biome)
		_plate_strength[p] = focus.strength
		_focus_plate[i] = p
		_positions.append(spot[p])
