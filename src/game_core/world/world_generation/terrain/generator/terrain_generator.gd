@tool
class_name TerrainGenerator
extends Resource
## Pure terrain description: parameters in, heights / biomes out.
## No nodes, no meshes. Call prepare() after any change, then sample freely.
## Don't call prepare() while other threads are sampling.
##
## Order of one sample (see TerrainTileBuilder, which does this once per vertex):
## 1. PlateMap.sample(): nearest plates and border distances (the costly part).
## 2. Biome weights and mountain height from that plate sample; island inland value.
## 3. Height: sea floor under water, else base relief + biomes shaped by the island ramp;
##    mountains are added on top in both cases.

@export_group("World")
## Single source of all randomness. The noises' own seed fields are overridden by it.
@export var world_seed: int = 0:
	set(v):
		world_seed = v
		emit_changed()

## Side length of the square world in metres.
@export_range(256.0, 4096.0, 16.0) var size: float = 1024.0:
	set(v):
		size = v
		emit_changed()

@export_group("Base terrain")
@export var noise: FastNoiseLite:
	set(v):
		noise = TerrainUtils.rewatch(noise, v, emit_changed)
		emit_changed()

## Minimum height of the plains above the water plane (y = 0).
@export var land_base: float = 2.0:
	set(v):
		land_base = v
		emit_changed()

## Peak-to-valley height of the broad base relief above land_base, in metres.
@export_range(0.0, 128.0, 1.0) var height: float = 14.0:
	set(v):
		height = v
		emit_changed()

## Wavelength of the base relief in metres. Overrides the noise's own frequency.
@export_range(50.0, 3000.0, 10.0) var base_wavelength: float = 600.0:
	set(v):
		base_wavelength = v
		emit_changed()

@export_group("Modules")
## Each module is created automatically if left empty.
@export var island: IslandShape:
	set(v):
		island = TerrainUtils.rewatch(island, v, emit_changed)
		emit_changed()

@export var plates: PlateMap:
	set(v):
		plates = TerrainUtils.rewatch(plates, v, emit_changed)
		emit_changed()

@export var mountains: MountainRange:
	set(v):
		mountains = TerrainUtils.rewatch(mountains, v, emit_changed)
		emit_changed()

@export var biomes: BiomeMap:
	set(v):
		biomes = TerrainUtils.rewatch(biomes, v, emit_changed)
		emit_changed()


# --- Setup ----------------------------------------------------------------------

func prepare() -> void:
	_ensure_defaults()
	TerrainUtils.seed_noise(noise, TerrainUtils.sub_seed(world_seed, TerrainUtils.Stream.BASE))
	TerrainUtils.set_wavelength(noise, base_wavelength)
	island.prepare(world_seed, size)
	plates.prepare(world_seed, size)
	mountains.prepare(world_seed, plates, island)
	biomes.prepare(world_seed, island, plates, mountains)


## A private, already prepared copy for worker threads. Call on a prepared generator: the
## copy takes over its computed tables instead of running prepare() again.
func duplicate_prepared() -> TerrainGenerator:
	var copy: TerrainGenerator = duplicate_deep(Resource.DEEP_DUPLICATE_ALL)
	copy.island.copy_prepared(island)
	copy.plates.copy_prepared(plates)
	copy.mountains.link(copy.plates, copy.island)
	copy.biomes.copy_prepared(biomes)
	return copy


func roll_new_seed() -> void:
	world_seed = randi()


func _ensure_defaults() -> void:
	if noise == null:
		noise = TerrainUtils.make_noise(base_wavelength, 2, 0.3)
	if island == null:
		island = IslandShape.new()
	if plates == null:
		plates = PlateMap.new()
	if mountains == null:
		mountains = MountainRange.new()
	if biomes == null:
		biomes = BiomeMap.new()


# --- Sampling ---------------------------------------------------------------------

func get_height(x: float, z: float) -> float:
	var plate: Vector4 = plates.sample(x, z)
	return get_height_from(x, z, biomes.get_weights_from(plate), island.get_inland(x, z),
			mountains.get_height_from(x, z, plate))


## Same as get_height(), for callers that already sampled the biome weights, inland value
## and mountain height (see TerrainTileBuilder for the pattern).
func get_height_from(x: float, z: float, weights: Color, inland: float, mountain: float) -> float:
	# Mountains sit on top of the island, so they rise from plains, coast or sea floor alike.
	# Under water the land relief isn't used, so it isn't computed.
	if island.is_underwater(inland):
		return island.get_sea_floor_height(inland) + mountain
	var relief: float = land_base + TerrainUtils.unit(noise.get_noise_2d(x, z)) * height
	relief += biomes.get_height(x, z, weights)
	return island.get_land_height(inland, relief, x, z) + mountain


## Land-ness for shading (vertex alpha): mountains count as land even out at sea.
func get_land_alpha(inland: float, mountain: float) -> float:
	return maxf(island.to_profile(inland), smoothstep(0.0, 6.0, mountain))


## Surface normal from finite differences. `epsilon` is the sampling distance in metres
## (use roughly the mesh quad size).
func get_normal(x: float, z: float, epsilon: float = 1.0) -> Vector3:
	var normal: Vector3 = Vector3(
		- (get_height(x + epsilon, z) - get_height(x - epsilon, z)) / (2.0 * epsilon),
		1.0,
		- (get_height(x, z + epsilon) - get_height(x, z - epsilon)) / (2.0 * epsilon),
	)
	return normal.normalized()


## Tallest point the terrain can reach above sea level (used to scale colour gradients).
func get_peak_height() -> float:
	return land_base + height + mountains.get_max_height() + biomes.get_max_height()


# --- Shortcuts to the modules -----------------------------------------------------

func get_land_profile(x: float, z: float) -> float:
	return island.get_land_profile(x, z)


func get_biome_weights(x: float, z: float) -> Color:
	return biomes.get_weights(plates, x, z)


## Biome at a point (MagicFocus.Biome), or -1 for neutral plains.
func get_biome(x: float, z: float) -> int:
	return biomes.get_plate_biome(plates.get_plate(x, z))


## Landmark positions of the placed foci, in terrain-local XZ.
func get_focus_positions() -> PackedVector2Array:
	return biomes.get_focus_positions()


func get_plate(x: float, z: float) -> int:
	return plates.get_plate(x, z)
