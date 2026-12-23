@tool
class_name TerrainGenerator
extends Resource
## Pure terrain description: parameters in, heights and biomes out. No nodes, no meshes.
## Part of a WorldDefinition, which holds the seed and size. Call prepare() after any change,
## then sample freely. Don't call prepare() while other
## threads are sampling: workers sample their own copies (duplicate_prepared()).
##
## One sample (sample()):
## 1. PlateMap.sample(): nearest plates and border distances (the costly part).
## 2. Biome weights and mountain height from that plate sample; the island's inlandness.
## 3. Height (_compute_height()): sea floor under water, else base relief plus biome relief,
##    shaped by the island's shore ramp; mountains are added on top in both cases.
## The sea is the plane y = 0.

## Emitted when a biome's palette or vegetation changes (Biome.appearance_changed). Unlike
## `changed`, the terrain's shape stays the same.
signal appearance_changed

@export_group("Base relief")
## Broad rolling relief over the whole island. Its frequency sets how far apart the hills are
## (0.001 = about 1 km). Created automatically if left empty.
@export var base_relief_noise: FastNoiseLite:
	set(v):
		base_relief_noise = WorldUtils.rewatch(base_relief_noise, v, emit_changed)
		emit_changed()

## Lowest height of the land above the water plane (y = 0), in metres.
@export var land_base: float = 2.0:
	set(v):
		land_base = v
		emit_changed()

## Height of the base relief's hills above land_base, in metres.
@export_range(0.0, 128.0, 1.0, "suffix:m") var relief_height: float = 14.0:
	set(v):
		relief_height = v
		emit_changed()

@export_group("Modules")
## Each module is created automatically if left empty.
@export var island: IslandShape:
	set(v):
		island = WorldUtils.rewatch(island, v, emit_changed)
		emit_changed()

@export var plates: PlateMap:
	set(v):
		plates = WorldUtils.rewatch(plates, v, emit_changed)
		emit_changed()

@export var mountains: MountainRange:
	set(v):
		mountains = WorldUtils.rewatch(mountains, v, emit_changed)
		emit_changed()

## Which biome each plate belongs to; the biomes themselves (relief, colours, vegetation).
@export var biomes: BiomeMap:
	set(v):
		WorldUtils.rewatch_signal(biomes, v, &"appearance_changed", _emit_appearance_changed)
		biomes = WorldUtils.rewatch(biomes, v, emit_changed)
		emit_changed()


# Set by prepare() from the WorldDefinition; read by everything that samples.
var world_seed: int = 0
var size: float = 1024.0 ## Side length of the square world in metres.


# --- Setup ----------------------------------------------------------------------

## Seeds every noise from `seed_value` and computes the modules' tables for a world `world_size`
## metres across.
func prepare(seed_value: int, world_size: float) -> void:
	world_seed = seed_value
	size = world_size
	_ensure_defaults()
	WorldUtils.seed_noise(base_relief_noise, WorldUtils.sub_seed(world_seed, WorldUtils.Stream.BASE))
	island.prepare(world_seed, size)
	plates.prepare(world_seed, size)
	mountains.prepare(world_seed, plates, island)
	biomes.prepare(world_seed, island, plates, mountains)


## A private, already prepared copy for worker threads. Call on a prepared generator: the
## copy takes over its computed tables instead of running prepare() again. Every noise is
## copied (noise isn't safe to share between threads); the biomes are not: workers only read
## the numbers BiomeMap prepared from them, and copying them would copy their palettes, tree
## species and models too.
func duplicate_prepared() -> TerrainGenerator:
	var copy: TerrainGenerator = duplicate()
	copy.world_seed = world_seed
	copy.size = size
	copy.base_relief_noise = base_relief_noise.duplicate()
	copy.island = island.duplicate_deep(Resource.DEEP_DUPLICATE_ALL)
	copy.plates = plates.duplicate_deep(Resource.DEEP_DUPLICATE_ALL)
	copy.mountains = mountains.duplicate_deep(Resource.DEEP_DUPLICATE_ALL)
	copy.biomes = biomes.duplicate()
	copy.biomes.relief_noise = biomes.relief_noise.duplicate()
	copy.island.copy_prepared(island)
	copy.plates.copy_prepared(plates)
	copy.mountains.link(copy.plates, copy.island)
	copy.biomes.copy_prepared(biomes)
	return copy


func _ensure_defaults() -> void:
	if base_relief_noise == null:
		base_relief_noise = WorldUtils.make_noise(600.0, 2, 0.3)
	if island == null:
		island = IslandShape.new()
	if plates == null:
		plates = PlateMap.new()
	if mountains == null:
		mountains = MountainRange.new()
	if biomes == null:
		biomes = BiomeMap.new()


# --- Sampling ---------------------------------------------------------------------

## The full terrain sample at a point: biome weights (r = biome 1, g = biome 2, b = 0; see
## BiomeMap) with the height in metres in a. Everything that needs both takes them from here,
## so the costly plate search runs once per point.
func sample(x: float, z: float) -> Color:
	var plate_sample: Vector4 = plates.sample(x, z)
	var weights_and_height: Color = biomes.get_weights(plate_sample)
	weights_and_height.a = _compute_height(x, z, weights_and_height, plate_sample)
	return weights_and_height


func get_height(x: float, z: float) -> float:
	return sample(x, z).a


## Tallest point the terrain can reach above sea level (scales the colour gradients).
func get_peak_height() -> float:
	return land_base + relief_height + mountains.get_max_height() + biomes.get_max_height()


func _compute_height(x: float, z: float, biome_weights: Color, plate_sample: Vector4) -> float:
	# Mountains sit on top of the island, so they rise from plains, coast or sea floor alike.
	var mountain_height: float = mountains.get_height(x, z, plate_sample)
	var inlandness: float = island.get_inlandness(x, z)
	if island.is_underwater(inlandness):
		# Under water the land relief isn't used, so it isn't computed.
		return island.get_sea_floor_height(inlandness) + mountain_height
	var land_relief: float = land_base + WorldUtils.noise_to_unit(base_relief_noise.get_noise_2d(x, z)) * relief_height
	land_relief += biomes.get_height(x, z, biome_weights)
	return island.get_land_height(inlandness, land_relief, x, z) + mountain_height


# --- Gameplay queries ---------------------------------------------------------------

## The biome of the plate at a point (ignoring blending at borders). Main thread only.
func get_biome(x: float, z: float) -> Biome:
	return biomes.get_biome_list()[biomes.get_plate_biome(plates.get_plate(x, z))]


## Landmark of every biome's plate (the heart of the plate), in terrain-local XZ.
func get_biome_landmarks() -> PackedVector2Array:
	return biomes.get_landmarks()


func _emit_appearance_changed() -> void:
	appearance_changed.emit()
