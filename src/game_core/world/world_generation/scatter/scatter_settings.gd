@tool
class_name ScatterSettings
extends Resource
## Base for the world's rules for things scattered over the terrain: decorators (GrassScatter)
## and generated contents (TreeScatter). Only what the world is like: how far each is drawn is
## a client choice (VideoSettings).
## Holds what decides whether a candidate spot grows something: its biome (coverage, from each
## Biome through _get_biome_coverage()), slope, height and the cluster pattern. Subclasses decide where the candidate spots are, what grows
## on them, and pack the result into MultiMesh buffers (write_instance()).
## Workers read a prepared private copy (duplicate_for_workers(), then the subclass's prepare(),
## which calls _prepare_scatter()).
## The defaults below are shared by every subclass: GDScript can't give a subclass its own
## default for an inherited property without breaking saving (Godot leaves out values equal to
## the declared default), so a subclass's resource files store its values explicitly.

## Floats per instance in a MultiMesh buffer: a 3D transform (12), then custom data (4).
const FLOATS_PER_INSTANCE: int = 16

@export_group("Slope")
## Steepest ground with full cover, in degrees.
@export_range(0.0, 90.0, 1.0) var full_slope: float = 30.0:
	set(v):
		full_slope = v
		emit_changed()

## Steepest ground with any cover, in degrees. The terrain shows rock from about 45° (terrain
## material's rock_slope_min).
@export_range(0.0, 90.0, 1.0) var max_slope: float = 40.0:
	set(v):
		max_slope = v
		emit_changed()

@export_group("Clusters")
## 0 = even cover, 1 = only in clusters (grass patches, groves) with open land between.
@export_range(0.0, 1.0, 0.01) var clustering: float = 0.5:
	set(v):
		clustering = v
		emit_changed()

## Cluster pattern; its frequency sets the cluster size. Created automatically if left empty;
## seeded from the world seed.
@export var cluster_noise: FastNoiseLite:
	set(v):
		cluster_noise = WorldUtils.rewatch(cluster_noise, v, emit_changed)
		emit_changed()

# Set by _prepare_scatter(), read by the workers.
var _grow_start: float = 0.0 ## Height where cover starts to grow...
var _grow_full: float = 1.0 ## ...and where it is full.
var _full_slope_cos: float = 1.0
var _max_slope_cos: float = 0.0
var _biome_coverage: PackedFloat64Array = PackedFloat64Array([1.0, 1.0, 1.0]) ## Per biome index.


## A copy for the workers: settings are shared read-only, but noise is not thread safe to share
## with the editor's copy, so the cluster noise gets its own. Subclasses with more noise
## duplicate theirs on top.
func duplicate_for_workers() -> ScatterSettings:
	var copy: ScatterSettings = duplicate()
	if cluster_noise:
		copy.cluster_noise = cluster_noise.duplicate()
	return copy


# --- Preparing ----------------------------------------------------------------------

## Called by the subclass's prepare(): takes each biome's coverage from `biome_map`, seeds the
## cluster noise from `cluster_stream` (creating one with `default_cluster_wavelength` metres if
## empty), and takes the height band where cover fades in.
func _prepare_scatter(world_seed: int, biome_map: BiomeMap, cluster_stream: WorldUtils.Stream,
		default_cluster_wavelength: float, grow_start: float, grow_full: float) -> void:
	var biomes: Array[Biome] = biome_map.get_biome_list() if biome_map else ([] as Array[Biome])
	_biome_coverage.resize(BiomeMap.MAX_BIOMES)
	for index: int in BiomeMap.MAX_BIOMES:
		_biome_coverage[index] = _get_biome_coverage(biomes[index]) if index < biomes.size() else 0.0
	if cluster_noise == null:
		cluster_noise = WorldUtils.make_noise(default_cluster_wavelength, 2, 0.5)
	WorldUtils.seed_noise(cluster_noise, WorldUtils.sub_seed(world_seed, cluster_stream))
	_grow_start = grow_start
	_grow_full = maxf(grow_full, grow_start + 0.01)
	_full_slope_cos = cos(deg_to_rad(full_slope))
	_max_slope_cos = cos(deg_to_rad(maxf(max_slope, full_slope + 0.01)))


## This scatter's coverage in `biome` (e.g. Biome.grass_coverage): the share of candidate spots
## that grow one there, before slope, height and clusters.
func _get_biome_coverage(_biome: Biome) -> float:
	return 1.0


## How the cluster noise (0..1) turns into cover inside clusters, before `clustering` blends it
## in. Override for sharper cluster edges.
func _cluster_shape(noise_value: float) -> float:
	return noise_value


# --- Growth factors (prepared copies, any thread) -----------------------------------
# Each is 0..1 (coverage can exceed 1); a spot grows something while their product is above its
# random roll. Subclasses multiply them in their cheapest order and reject early.

## Coverage at a point with terrain biome weights `weights` (r = biome 1, g = biome 2; biome 0
## gets the rest, see BiomeMap).
func get_coverage(weights: Color) -> float:
	var base_weight: float = maxf(0.0, 1.0 - weights.r - weights.g)
	return base_weight * _biome_coverage[0] + weights.r * _biome_coverage[1] + weights.g * _biome_coverage[2]


## The highest coverage of any biome: no spot grows anything above it.
func get_max_coverage() -> float:
	return maxf(_biome_coverage[0], maxf(_biome_coverage[1], _biome_coverage[2]))


## From the ground's normal's up component: 1 up to full_slope, 0 from max_slope.
func get_slope_factor(normal_y: float) -> float:
	return smoothstep(_max_slope_cos, _full_slope_cos, normal_y)


## 0 below the height band set in _prepare_scatter(), 1 above it.
func get_height_factor(height: float) -> float:
	return smoothstep(_grow_start, _grow_full, height)


## 1 inside clusters, falling towards 1 - clustering between them.
func get_cluster_factor(x: float, z: float) -> float:
	if clustering <= 0.0:
		return 1.0
	return lerpf(1.0, _cluster_shape(WorldUtils.noise_to_unit(cluster_noise.get_noise_2d(x, z))), clustering)


# --- MultiMesh buffers --------------------------------------------------------------

## Writes one instance at float `offset` of `buffer` (see FLOATS_PER_INSTANCE): the transform's
## rows, then `custom`.
static func write_instance(buffer: PackedFloat32Array, offset: int, transform: Transform3D,
		custom: Color) -> void:
	var basis: Basis = transform.basis
	var origin: Vector3 = transform.origin
	buffer[offset] = basis.x.x
	buffer[offset + 1] = basis.y.x
	buffer[offset + 2] = basis.z.x
	buffer[offset + 3] = origin.x
	buffer[offset + 4] = basis.x.y
	buffer[offset + 5] = basis.y.y
	buffer[offset + 6] = basis.z.y
	buffer[offset + 7] = origin.y
	buffer[offset + 8] = basis.x.z
	buffer[offset + 9] = basis.y.z
	buffer[offset + 10] = basis.z.z
	buffer[offset + 11] = origin.z
	buffer[offset + 12] = custom.r
	buffer[offset + 13] = custom.g
	buffer[offset + 14] = custom.b
	buffer[offset + 15] = custom.a
