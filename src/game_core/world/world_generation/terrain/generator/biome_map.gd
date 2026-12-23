@tool
class_name BiomeMap
extends Resource
## Which biome each tectonic plate belongs to. Every entry of `biomes` claims one plate, and its
## landmark sits in the heart of that plate (the frostlands are the biome, the heart of winter
## its landmark). Unclaimed plates belong to base_biome (the plains).
## Mountain ranges along plate borders usually separate the biomes; where a border has no
## range, or the range has a gap, neighbouring biomes blend over blend_width.
## What a biome is (its relief, colours and vegetation) lives in its Biome resource; this map
## only places biomes and blends them.
##
## Biome index: 0 = base_biome, then each different entry of `biomes` in order (see
## get_biome_list()). The terrain carries the weights of biomes 1 and 2 in its vertex colour
## (r, g; see get_weights()); biome 0 gets the rest. So at most MAX_BIOMES biomes.

## Biomes with their own weight channel (r, g), plus the base biome.
const MAX_BIOMES: int = 3

## Emitted when a biome's palette or vegetation changes (Biome.appearance_changed): only
## colours and scattering need an update, not the terrain.
signal appearance_changed

## The biome of every plate that no entry of `biomes` claims.
@export var base_biome: Biome:
	set(v):
		_unwatch_biome(base_biome)
		base_biome = v
		_watch_biome(base_biome)
		emit_changed()

## Each entry claims one plate, picked at random from the eligible ones. List a biome twice to
## give it two plates. At most MAX_BIOMES - 1 different biomes; further ones are ignored.
@export var biomes: Array[Biome] = []:
	set(v):
		for biome: Biome in biomes:
			_unwatch_biome(biome)
		biomes = v
		for biome: Biome in biomes:
			_watch_biome(biome)
		emit_changed()

@export_group("Placement")
## Keeps the plate on the island's centre neutral (needs PlateMap.central_plate and an odd
## plates_per_side).
@export var neutral_center: bool = true:
	set(v):
		neutral_center = v
		emit_changed()

## Plates with at least this much land (fraction of their area) host biomes first, in a seeded
## random order. If there are fewer such plates than biomes, the remaining biomes take the
## landiest other plates, so every listed biome is placed while any plate with land is left.
@export_range(0.0, 1.0, 0.05) var min_land_fraction: float = 0.5:
	set(v):
		min_land_fraction = v
		emit_changed()

@export_group("Borders")
## Width in metres over which neighbouring biomes blend where no mountains separate them.
@export_range(0.0, 300.0, 5.0) var blend_width: float = 60.0:
	set(v):
		blend_width = v
		emit_changed()

@export_group("Biome relief")
## Shape of the biomes' own relief (Biome.relief_height and relief_shape). Its frequency sets
## how far apart the hills are (0.005 = about 200 m). Created automatically if left empty.
@export var relief_noise: FastNoiseLite:
	set(v):
		relief_noise = WorldUtils.rewatch(relief_noise, v, emit_changed)
		emit_changed()

var _plate_biome: PackedInt32Array = PackedInt32Array() ## Per plate: biome index (0 = base_biome).
var _plate_strength: PackedFloat32Array = PackedFloat32Array() ## Per plate: its biome's strength.
var _landmarks: PackedVector2Array = PackedVector2Array() ## Per claimed plate: the heart of the plate.
var _relief_heights: PackedFloat64Array = PackedFloat64Array() ## Per biome index: Biome.relief_height.
var _relief_shapes: PackedInt32Array = PackedInt32Array() ## Per biome index: Biome.relief_shape.
var _max_relief_height: float = 0.0
var _default_base_biome: Biome


func prepare(world_seed: int, island: IslandShape, plates: PlateMap, mountains: MountainRange) -> void:
	if relief_noise == null:
		relief_noise = WorldUtils.make_noise(200.0, 3, 0.4)
	WorldUtils.seed_noise(relief_noise, WorldUtils.sub_seed(world_seed, WorldUtils.Stream.DETAIL))

	var biome_list: Array[Biome] = get_biome_list()
	_relief_heights.resize(MAX_BIOMES)
	_relief_heights.fill(0.0)
	_relief_shapes.resize(MAX_BIOMES)
	_relief_shapes.fill(Biome.ReliefShape.ROLLING)
	_max_relief_height = 0.0
	for index: int in biome_list.size():
		_relief_heights[index] = biome_list[index].relief_height
		_relief_shapes[index] = biome_list[index].relief_shape
		_max_relief_height = maxf(_max_relief_height, biome_list[index].relief_height)

	var survey: Dictionary = _survey_plates(island, plates, mountains)
	var rng: RandomNumberGenerator = RandomNumberGenerator.new()
	rng.seed = WorldUtils.sub_seed(world_seed, WorldUtils.Stream.FOCUS)
	_assign_biomes_to_plates(rng, plates, survey, biome_list)


## Takes over the prepared state of `other` (same settings, already prepared).
func copy_prepared(other: BiomeMap) -> void:
	_plate_biome = other._plate_biome
	_plate_strength = other._plate_strength
	_landmarks = other._landmarks
	_relief_heights = other._relief_heights
	_relief_shapes = other._relief_shapes
	_max_relief_height = other._max_relief_height


# --- Biomes -------------------------------------------------------------------------

## The biomes in index order: base_biome (a default one if empty), then each different entry
## of `biomes`, at most MAX_BIOMES in all. Main thread only.
func get_biome_list() -> Array[Biome]:
	if base_biome == null and _default_base_biome == null:
		_default_base_biome = Biome.new()
	var list: Array[Biome] = [base_biome if base_biome else _default_base_biome]
	for biome: Biome in biomes:
		if biome and not list.has(biome) and list.size() < MAX_BIOMES:
			list.append(biome)
	return list


## Per-biome weights (index 0, 1, 2) from terrain biome weights (r = biome 1, g = biome 2;
## biome 0 gets the rest).
static func expand_weights(weights: Color) -> Vector3:
	return Vector3(maxf(0.0, 1.0 - weights.r - weights.g), weights.r, weights.g)


# --- Sampling ---------------------------------------------------------------------

## Biome weights from a PlateMap.sample() result, packed in a Color: r = biome 1, g = biome 2,
## b = spare.
func get_weights(plate_sample: Vector4) -> Color:
	var own_plate: int = int(plate_sample.z)
	var neighbor_plate: int = int(plate_sample.w)
	if _plate_biome[own_plate] <= 0 and _plate_biome[neighbor_plate] <= 0:
		return Color(0.0, 0.0, 0.0, 1.0)

	# Share of the point's own plate: 0.5 / 0.5 on the border itself, so both sides agree there.
	var own_share: float = 1.0
	if blend_width > 0.0:
		own_share = smoothstep(0.0, 1.0, 0.5 + plate_sample.x / blend_width)
	var weights: Color = Color(0.0, 0.0, 0.0, 1.0)
	weights = _add_weight(weights, own_plate, own_share)
	return _add_weight(weights, neighbor_plate, 1.0 - own_share)


## The biomes' own relief at a point with `biome_weights`, blended by the weights. Biomes only
## ever add height, so they never dig below the base relief.
func get_height(x: float, z: float, biome_weights: Color) -> float:
	if _max_relief_height == 0.0:
		return 0.0
	var relief_value: float = relief_noise.get_noise_2d(x, z)
	var height: float = 0.0
	var plains_weight: float = maxf(0.0, 1.0 - biome_weights.r - biome_weights.g)
	for index: int in MAX_BIOMES:
		if _relief_heights[index] == 0.0:
			continue
		var weight: float = plains_weight if index == 0 else biome_weights[index - 1]
		height += weight * Biome.relief_at(_relief_shapes[index], _relief_heights[index], relief_value)
	return height


func get_max_height() -> float:
	return _max_relief_height


## Biome index of a plate (0 = base_biome).
func get_plate_biome(plate: int) -> int:
	return _plate_biome[plate]


## Landmark of every claimed plate (the heart of the plate), in terrain-local XZ.
func get_landmarks() -> PackedVector2Array:
	return _landmarks


## Color is passed by value, hence the return.
func _add_weight(weights: Color, plate: int, amount: float) -> Color:
	var biome: int = _plate_biome[plate]
	if biome > 0:
		var channel: int = biome - 1
		weights[channel] = minf(weights[channel] + amount * _plate_strength[plate], 1.0)
	return weights


func _watch_biome(biome: Biome) -> void:
	WorldUtils.watch(biome, emit_changed)
	WorldUtils.rewatch_signal(null, biome, &"appearance_changed", _emit_appearance_changed)


func _emit_appearance_changed() -> void:
	appearance_changed.emit()


func _unwatch_biome(biome: Biome) -> void:
	WorldUtils.unwatch(biome, emit_changed)
	WorldUtils.rewatch_signal(biome, null, &"appearance_changed", _emit_appearance_changed)


# --- Placement --------------------------------------------------------------------

## Samples the world on a coarse grid. Per plate: land fraction, and the spot deepest inside
## it (farthest from both its border and the coast, never on a mountain).
## Returns {land_fraction: PackedFloat32Array, best_spot: PackedVector2Array,
## best_depth: PackedFloat32Array}.
func _survey_plates(island: IslandShape, plates: PlateMap, mountains: MountainRange) -> Dictionary:
	var plate_count: int = plates.get_plate_count()
	var cell_count: PackedInt32Array = PackedInt32Array()
	var land_cell_count: PackedInt32Array = PackedInt32Array()
	var best_depth: PackedFloat32Array = PackedFloat32Array()
	var best_spot: PackedVector2Array = PackedVector2Array()
	cell_count.resize(plate_count)
	land_cell_count.resize(plate_count)
	best_depth.resize(plate_count)
	best_spot.resize(plate_count)

	const SURVEY_CELLS: int = 96 # Grid cells per world side.
	var cell_size: float = island.half_size * 2.0 / SURVEY_CELLS

	for cell_z: int in SURVEY_CELLS:
		for cell_x: int in SURVEY_CELLS:
			var x: float = -island.half_size + (cell_x + 0.5) * cell_size
			var z: float = -island.half_size + (cell_z + 0.5) * cell_size
			var plate_sample: Vector4 = plates.sample(x, z)
			var plate: int = int(plate_sample.z)
			cell_count[plate] += 1
			var coast_distance: float = island.get_coast_distance(x, z)
			if coast_distance <= 0.0:
				continue
			land_cell_count[plate] += 1
			# How deep inside both the plate and the land this spot is.
			var depth: float = minf(plate_sample.x, coast_distance)
			if depth > best_depth[plate] and mountains.get_height(x, z, plate_sample) <= 0.0:
				best_depth[plate] = depth
				best_spot[plate] = Vector2(x, z)

	var land_fraction: PackedFloat32Array = PackedFloat32Array()
	land_fraction.resize(plate_count)
	for plate: int in plate_count:
		land_fraction[plate] = float(land_cell_count[plate]) / maxi(cell_count[plate], 1)
	return {land_fraction = land_fraction, best_spot = best_spot, best_depth = best_depth}


## Gives each entry of `biomes` its own plate: the plates with min_land_fraction land in a
## seeded random order, then (if biomes are left) the other plates with land, landiest first.
func _assign_biomes_to_plates(rng: RandomNumberGenerator, plates: PlateMap, survey: Dictionary,
		biome_list: Array[Biome]) -> void:
	var plate_count: int = plates.get_plate_count()
	var land_fraction: PackedFloat32Array = survey.land_fraction
	var best_depth: PackedFloat32Array = survey.best_depth
	var best_spot: PackedVector2Array = survey.best_spot

	var eligible_plates: Array[int] = []
	var fallback_plates: Array[int] = []
	for plate: int in plate_count:
		if neutral_center and plate == plates.get_central_plate():
			continue
		if best_depth[plate] <= 0.0:
			continue # No land away from mountains for a landmark.
		if land_fraction[plate] >= min_land_fraction:
			eligible_plates.append(plate)
		else:
			fallback_plates.append(plate)
	# Fisher-Yates with the seeded rng (Array.shuffle() would ignore the world seed).
	for i: int in range(eligible_plates.size() - 1, 0, -1):
		var j: int = rng.randi_range(0, i)
		var swap: int = eligible_plates[i]
		eligible_plates[i] = eligible_plates[j]
		eligible_plates[j] = swap
	fallback_plates.sort_custom(func(a: int, b: int) -> bool: return land_fraction[a] > land_fraction[b])
	eligible_plates.append_array(fallback_plates)

	_plate_biome.resize(plate_count)
	_plate_biome.fill(0)
	_plate_strength.resize(plate_count)
	_plate_strength.fill(0.0)
	_landmarks.clear()

	var next_eligible: int = 0
	for biome: Biome in biomes:
		var index: int = biome_list.find(biome)
		if index <= 0:
			continue
		if next_eligible >= eligible_plates.size():
			push_warning("BiomeMap: no plate with land left for biome '%s'." % biome.resource_name)
			continue
		var plate: int = eligible_plates[next_eligible]
		next_eligible += 1
		_plate_biome[plate] = index
		_plate_strength[plate] = biome.strength
		_landmarks.append(best_spot[plate])
