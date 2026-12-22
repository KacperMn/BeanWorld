@tool
class_name TerrainUtils
extends RefCounted
## Small helpers shared by the terrain modules.

## Independent random streams, all derived from world_seed.
## Only append new ones at the end, so existing worlds don't change.
enum Stream {BASE, SHORE, EDGE, DETAIL, FOCUS, RANGE, RANGE_NOISE, PLATES, PLATE_WARP, MOUNTAIN_GAPS, GRASS,
		TREE_GROVES, TREES}


# --- Seeds & noise ----------------------------------------------------------------

static func sub_seed(world_seed: int, stream: Stream) -> int:
	var rng: RandomNumberGenerator = RandomNumberGenerator.new()
	rng.seed = world_seed
	var value: int = 0
	for i: int in int(stream) + 1:
		value = rng.randi()
	return value & 0x7fffffff


## Few octaves and a low gain keep the surface smooth.
static func make_noise(wavelength: float, octaves: int, gain: float) -> FastNoiseLite:
	var n: FastNoiseLite = FastNoiseLite.new()
	n.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	n.fractal_type = FastNoiseLite.FRACTAL_FBM
	n.fractal_octaves = octaves
	n.fractal_gain = gain
	n.frequency = 1.0 / wavelength
	return n


## Only assigns on change, so `changed` isn't emitted needlessly.
static func seed_noise(n: FastNoiseLite, new_seed: int) -> void:
	if n and n.seed != new_seed:
		n.seed = new_seed


static func set_wavelength(n: FastNoiseLite, wavelength: float) -> void:
	var f: float = 1.0 / maxf(wavelength, 1.0)
	if n and not is_equal_approx(n.frequency, f):
		n.frequency = f


## Maps raw noise (clustered around 0, rarely beyond +-0.5) onto 0..1.
static func unit(n: float) -> float:
	return smoothstep(-0.55, 0.55, n)


# --- Change propagation -------------------------------------------------------------

static func watch(res: Resource, on_changed: Callable) -> void:
	if res and not res.changed.is_connected(on_changed):
		res.changed.connect(on_changed)


static func unwatch(res: Resource, on_changed: Callable) -> void:
	if res and res.changed.is_connected(on_changed):
		res.changed.disconnect(on_changed)


## For property setters: moves the `changed` connection from the old resource to the new one.
static func rewatch(old: Resource, new: Resource, on_changed: Callable) -> Resource:
	unwatch(old, on_changed)
	watch(new, on_changed)
	return new


## Distance from `point` to the square with corner `origin` and side `size` (0 inside).
static func rect_distance(point: Vector2, origin: Vector2, size: float) -> float:
	var dx: float = maxf(0.0, maxf(origin.x - point.x, point.x - origin.x - size))
	var dz: float = maxf(0.0, maxf(origin.y - point.y, point.y - origin.y - size))
	return Vector2(dx, dz).length()
