@tool
class_name WorldUtils
extends RefCounted
## Small helpers shared by world generation: terrain, decorators and contents.

## Independent random streams, all derived from world_seed.
## Only append new ones at the end, so existing worlds don't change.
enum Stream {BASE, SHORE, EDGE, DETAIL, FOCUS, RANGE, RANGE_NOISE, PLATES, PLATE_WARP, MOUNTAIN_GAPS, GRASS,
		TREE_GROVES, TREES}


# --- Seeds & noise ----------------------------------------------------------------

## The seed of random stream `stream`: the stream's position in the world seed's sequence.
static func sub_seed(world_seed: int, stream: Stream) -> int:
	var rng: RandomNumberGenerator = RandomNumberGenerator.new()
	rng.seed = world_seed
	var value: int = 0
	for i: int in int(stream) + 1:
		value = rng.randi()
	return value & 0x7fffffff


## Default noise for a module whose noise was left empty. `wavelength` in metres; few octaves
## and a low gain keep the surface smooth.
static func make_noise(wavelength: float, octaves: int, gain: float) -> FastNoiseLite:
	var noise: FastNoiseLite = FastNoiseLite.new()
	noise.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	noise.fractal_type = FastNoiseLite.FRACTAL_FBM
	noise.fractal_octaves = octaves
	noise.fractal_gain = gain
	noise.frequency = 1.0 / wavelength
	return noise


## Only assigns on change, so `changed` isn't emitted needlessly.
static func seed_noise(noise: FastNoiseLite, new_seed: int) -> void:
	if noise and noise.seed != new_seed:
		noise.seed = new_seed


## Maps raw noise (clustered around 0, rarely beyond +-0.5) onto 0..1.
static func noise_to_unit(noise_value: float) -> float:
	return smoothstep(-0.55, 0.55, noise_value)


# --- Change propagation -------------------------------------------------------------

static func watch(resource: Resource, on_changed: Callable) -> void:
	if resource and not resource.changed.is_connected(on_changed):
		resource.changed.connect(on_changed)


static func unwatch(resource: Resource, on_changed: Callable) -> void:
	if resource and resource.changed.is_connected(on_changed):
		resource.changed.disconnect(on_changed)


## For property setters: moves the `changed` connection from the old resource to the new one.
static func rewatch(old_resource: Resource, new_resource: Resource, on_changed: Callable) -> Resource:
	unwatch(old_resource, on_changed)
	watch(new_resource, on_changed)
	return new_resource


## Like rewatch(), for another signal of the resources (e.g. Biome.appearance_changed).
static func rewatch_signal(old_resource: Object, new_resource: Object, signal_name: StringName,
		on_signal: Callable) -> void:
	if old_resource and old_resource.is_connected(signal_name, on_signal):
		old_resource.disconnect(signal_name, on_signal)
	if new_resource and not new_resource.is_connected(signal_name, on_signal):
		new_resource.connect(signal_name, on_signal)


## Distance from `point` to the square with corner `origin` and side `size` (0 inside).
static func distance_to_square(point: Vector2, origin: Vector2, size: float) -> float:
	var outside_x: float = maxf(0.0, maxf(origin.x - point.x, point.x - origin.x - size))
	var outside_z: float = maxf(0.0, maxf(origin.y - point.y, point.y - origin.y - size))
	return Vector2(outside_x, outside_z).length()
