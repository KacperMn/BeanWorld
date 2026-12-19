@tool
class_name TerrainGenerator
extends Resource
## Pure terrain description: parameters + noises in, heights / biomes / foci out.
## No node, no mesh, no scene tree. Safe to share between the render node, gameplay code
## and (once chunking exists) worker threads.
##
## Usage: call prepare() once (and again after any change), then sample freely.
## Sampling functions only read state, so concurrent reads after prepare() are fine;
## do not call prepare() while other threads are sampling.

## Independent random streams, all derived from world_seed.
## Append new ones at the end so existing worlds don't change.
enum Stream {BASE, SHORE, EDGE, DETAIL, FOCUS, RANGE, RANGE_NOISE, HILLS, HILLINESS}

var _focus_positions := PackedVector2Array()
var _focus_radii := PackedFloat32Array()
var _range_angle := 0.0 # direction (radians, atan2 convention) from the island centre to the range
var _range_phase := 0.0 # shifts where the passes fall along the range

@export_group("Seed")
## Single source of all randomness: every noise and the layout derive from this.
## Same seed + changed parameters = same world shape, rebuilt with the new parameters.
## Note: the seed fields on the noise resources below are overridden by this.
@export var world_seed := 0:
	set(v):
		world_seed = v
		emit_changed()

## Side length of the square world in metres.
@export_range(256.0, 2048.0, 16.0) var size := 1024.0:
	set(v):
		size = v
		emit_changed()

@export_group("Base terrain")
@export var noise: FastNoiseLite:
	set(new_noise):
		noise = _watch(noise, new_noise)
		emit_changed()

## Minimum height of the plains above the water plane (y = 0).
@export var land_base := 2.0:
	set(v):
		land_base = v
		emit_changed()

## Peak-to-valley height of the broad base relief above land_base, in metres.
@export_range(0.0, 128.0, 1.0) var height := 14.0:
	set(v):
		height = v
		emit_changed()

## Wavelength of the base relief in metres (crest to crest). Overrides the noise's own frequency.
## Long wavelengths (500+) give gentle swells you notice from a distance, not underfoot.
@export_range(50.0, 3000.0, 10.0) var base_wavelength := 600.0:
	set(v):
		base_wavelength = v
		emit_changed()

@export_group("Hills")
## Mid-frequency noise for gentle rolling hills. Created automatically if left empty.
@export var hills_noise: FastNoiseLite:
	set(new_noise):
		hills_noise = _watch(hills_noise, new_noise)
		emit_changed()

## Very low-frequency noise deciding WHERE the land rolls and where it stays flat.
## Created automatically if left empty.
@export var hilliness_noise: FastNoiseLite:
	set(new_noise):
		hilliness_noise = _watch(hilliness_noise, new_noise)
		emit_changed()

## Peak-to-valley height of the rolling hills in metres (added on top of the plains).
@export_range(0.0, 60.0, 0.5) var hills_height := 6.0:
	set(v):
		hills_height = v
		emit_changed()

## Wavelength of the hills in metres. Overrides the noise's own frequency.
@export_range(50.0, 3000.0, 10.0) var hills_wavelength := 300.0:
	set(v):
		hills_wavelength = v
		emit_changed()

## Wavelength of the "where does it roll" mask in metres. Keep it well below the island
## size (about 700 m), otherwise the whole island falls in one region of the mask.
@export_range(200.0, 3000.0, 10.0) var hilliness_wavelength := 700.0:
	set(v):
		hilliness_wavelength = v
		emit_changed()

## How much of the hills remain in the calmest regions (1 = uniform everywhere).
@export_range(0.0, 1.0, 0.05) var hills_min_amount := 0.4:
	set(v):
		hills_min_amount = v
		emit_changed()

@export_group("Mountain range")
## Shapes the crests, the meander and the ragged edges. Created automatically if left empty.
@export var range_noise: FastNoiseLite:
	set(new_noise):
		range_noise = _watch(range_noise, new_noise)
		emit_changed()

## Peak height of the range above the plains, in metres. 0 disables it.
@export_range(0.0, 300.0, 5.0) var range_height := 110.0:
	set(v):
		range_height = v
		emit_changed()

## How much of the island's circumference the range spans, in degrees.
@export_range(30.0, 250.0, 5.0) var range_arc_degrees := 110.0:
	set(v):
		range_arc_degrees = v
		emit_changed()

## Where the crest sits between the island centre (0) and the coast (1).
## The keep-out ring: keep this at 0.4 or more so the range stays out of the middle.
@export_range(0.3, 0.8, 0.01) var range_radius := 0.55:
	set(v):
		range_radius = v
		emit_changed()

## Half-width of the range in metres (the mountains fade out over this distance).
@export_range(30.0, 300.0, 5.0) var range_width := 90.0:
	set(v):
		range_width = v
		emit_changed()

## How far the crest wanders off its ideal arc (fraction of the island radius).
@export_range(0.0, 0.2, 0.01) var range_meander := 0.05:
	set(v):
		range_meander = v
		emit_changed()

## Number of saddles (low points) spread along the range.
@export_range(1, 8, 1) var range_passes := 3:
	set(v):
		range_passes = v
		emit_changed()

## How deep the saddles cut into the range (0 = none, 1 = down to the plains).
@export_range(0.0, 1.0, 0.05) var range_pass_depth := 0.8:
	set(v):
		range_pass_depth = v
		emit_changed()

@export_group("Island")
## Coastline radii as a fraction of half the world size (x, z). Keep < 1 so
## there is always a water border before the edge.
@export var island_radii := Vector2(0.7, 0.55):
	set(v):
		island_radii = v
		emit_changed()

## Width of the shore transition, in the same normalised units (0.1 = tight, 0.4 = very gradual).
@export_range(0.05, 0.5, 0.01) var shore_width := 0.22:
	set(v):
		shore_width = v
		emit_changed()

## How far the noise can push the coastline in/out.
@export_range(0.0, 0.5, 0.01) var shore_irregularity := 0.18:
	set(v):
		shore_irregularity = v
		emit_changed()

## Noise used for the coastline shape and for beach-vs-cliff variation.
@export var shore_noise: FastNoiseLite:
	set(new_noise):
		shore_noise = _watch(shore_noise, new_noise)
		emit_changed()

## Height of the sea floor in the water border (should be below your water plane).
@export var sea_floor_depth := -8.0:
	set(v):
		sea_floor_depth = v
		emit_changed()

@export_group("Biomes")
## Order matters: foci are spread evenly around the island in array order.
@export var foci: Array[MagicFocus] = []:
	set(new_foci):
		for f in foci:
			if f and f.changed.is_connected(emit_changed):
				f.changed.disconnect(emit_changed)
		foci = new_foci
		for f in foci:
			if f and not f.changed.is_connected(emit_changed):
				f.changed.connect(emit_changed)
		emit_changed()

## How far from the island centre to the coast the foci sit (0 = centre, 1 = coast).
@export_range(0.0, 0.9, 0.05) var focus_placement := 0.5:
	set(v):
		focus_placement = v
		emit_changed()

## Random wobble on angle and distance, so they aren't perfectly opposite.
@export_range(0.0, 1.0, 0.05) var focus_jitter := 0.3:
	set(v):
		focus_jitter = v
		emit_changed()

## Minimum neutral gap between neighbouring biomes, as a fraction of the space between their foci.
## MagicFocus.radius is treated as a maximum and shrunk when needed to respect this.
@export_range(0.0, 0.6, 0.05) var biome_gap := 0.2:
	set(v):
		biome_gap = v
		emit_changed()

## Noise used to make biome borders wobbly instead of perfect circles.
@export var biome_edge_noise: FastNoiseLite:
	set(new_noise):
		biome_edge_noise = _watch(biome_edge_noise, new_noise)
		emit_changed()

## Noise used for the per-biome terrain character (hills, ridges).
@export var detail_noise: FastNoiseLite:
	set(new_noise):
		detail_noise = _watch(detail_noise, new_noise)
		emit_changed()

## Wavelength of the biome terrain character in metres. Overrides the noise's own frequency.
@export_range(50.0, 1000.0, 10.0) var detail_wavelength := 200.0:
	set(v):
		detail_wavelength = v
		emit_changed()

@export_range(0.0, 1.0, 0.05) var edge_roughness := 0.35:
	set(v):
		edge_roughness = v
		emit_changed()

## Extra height of the magic forest's rolling hills (on top of the plains).
@export var forest_hill_height := 6.0:
	set(v):
		forest_hill_height = v
		emit_changed()

## Extra height of the frostlands' ridges (on top of the plains).
@export var frost_ridge_height := 12.0:
	set(v):
		frost_ridge_height = v
		emit_changed()


func _watch(old: Resource, new: Resource) -> Resource:
	if old and old.changed.is_connected(emit_changed):
		old.changed.disconnect(emit_changed)
	if new and not new.changed.is_connected(emit_changed):
		new.changed.connect(emit_changed)
	return new


# --- Setup ----------------------------------------------------------------------

## Applies seeds, creates missing default noises, and lays out the range and foci.
## Call after any parameter change, before sampling.
func prepare() -> void:
	_ensure_default_noises()
	_apply_seed()
	_apply_wavelengths()
	_layout_range()
	_place_foci()


## Maps raw noise (clustered around 0, rarely beyond +-0.5) onto the full 0..1 range,
## flattening the extremes. This is what makes `height` / `hills_height` mean what they say.
func _unit(n: float) -> float:
	return smoothstep(-0.55, 0.55, n)


func _set_wavelength(n: FastNoiseLite, wavelength: float) -> void:
	var f := 1.0 / maxf(wavelength, 1.0)
	if n and not is_equal_approx(n.frequency, f):
		n.frequency = f


func _apply_wavelengths() -> void:
	_set_wavelength(noise, base_wavelength)
	_set_wavelength(hills_noise, hills_wavelength)
	_set_wavelength(hilliness_noise, hilliness_wavelength)
	_set_wavelength(detail_noise, detail_wavelength)


## Picks a new random world seed. Call prepare() (or rebuild the node) afterwards.
func roll_new_seed() -> void:
	world_seed = randi()


## Tallest point the terrain can reach above sea level (used to scale colour gradients).
func get_peak_height() -> float:
	return land_base + height + hills_height * 1.3 + range_height \
			+ maxf(forest_hill_height, frost_ridge_height)


## Deterministic sub-seed for one random stream, derived from world_seed.
func _sub_seed(stream: Stream) -> int:
	var rng := RandomNumberGenerator.new()
	rng.seed = world_seed
	var value := 0
	for i in int(stream) + 1:
		value = rng.randi()
	return value & 0x7fffffff


func _seed_noise(n: FastNoiseLite, new_seed: int) -> void:
	# Only assign on change, so we don't emit `changed` needlessly.
	if n and n.seed != new_seed:
		n.seed = new_seed


## Few octaves and a low gain keep the surface smooth: with gain 0.5 every octave adds
## the same amount of slope, which is what makes terrain feel bumpy underfoot.
func _make_noise(wavelength: float, octaves: int, gain: float) -> FastNoiseLite:
	var n := FastNoiseLite.new()
	n.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	n.fractal_type = FastNoiseLite.FRACTAL_FBM
	n.fractal_octaves = octaves
	n.fractal_gain = gain
	n.frequency = 1.0 / wavelength
	return n


## Gives every layer a sensible noise if none was assigned, so a fresh generator works out of the box.
func _ensure_default_noises() -> void:
	if noise == null:
		noise = _make_noise(base_wavelength, 2, 0.3)
	if shore_noise == null:
		shore_noise = _make_noise(160.0, 3, 0.5)
	if biome_edge_noise == null:
		biome_edge_noise = _make_noise(100.0, 2, 0.5)
	if detail_noise == null:
		detail_noise = _make_noise(detail_wavelength, 3, 0.4)
	if hills_noise == null:
		hills_noise = _make_noise(hills_wavelength, 2, 0.3)
	if hilliness_noise == null:
		hilliness_noise = _make_noise(hilliness_wavelength, 1, 0.5)
	if range_noise == null:
		range_noise = _make_noise(170.0, 4, 0.5)


func _apply_seed() -> void:
	_seed_noise(noise, _sub_seed(Stream.BASE))
	_seed_noise(shore_noise, _sub_seed(Stream.SHORE))
	_seed_noise(biome_edge_noise, _sub_seed(Stream.EDGE))
	_seed_noise(detail_noise, _sub_seed(Stream.DETAIL))
	_seed_noise(range_noise, _sub_seed(Stream.RANGE_NOISE))
	_seed_noise(hills_noise, _sub_seed(Stream.HILLS))
	_seed_noise(hilliness_noise, _sub_seed(Stream.HILLINESS))


# --- Island shape -----------------------------------------------------------

## 0 = open sea, 1 = fully inland. Shapes the beach / cliff profile.
func get_land_profile(x: float, z: float) -> float:
	var p := Vector2(x, z) / (size * 0.5)
	var d := (p / island_radii).length()
	if shore_noise:
		d += shore_noise.get_noise_2d(x, z) * shore_irregularity
	var t := clampf((1.0 - d) / shore_width, 0.0, 1.0)

	var beach := smoothstep(0.0, 1.0, t) # slow, gentle rise
	var cliff := 1.0 - pow(1.0 - t, 4.0) # abrupt rise, then plateau
	var cliffiness := 0.0
	if shore_noise:
		# Sample somewhere else in the noise so it's decorrelated from the outline.
		cliffiness = clampf(shore_noise.get_noise_2d(x + 1000.0, z - 1000.0) * 0.5 + 0.5, 0.0, 1.0)
		cliffiness = smoothstep(0.35, 0.65, cliffiness)
	return lerpf(beach, cliff, cliffiness)


# --- Hills ----------------------------------------------------------------------

## Gentle rolling hills. `foothill` (0..1) is how close we are to the mountain range:
## near it the land always rolls, which gives natural foothills.
func _hills_height(x: float, z: float, foothill: float) -> float:
	if hills_noise == null or hills_height <= 0.0:
		return 0.0
	var h := _unit(hills_noise.get_noise_2d(x, z))
	var amount := 1.0
	if hilliness_noise:
		# Broad regions where the land rolls a little more or a little less.
		amount = lerpf(hills_min_amount, 1.0,
				smoothstep(-0.3, 0.3, hilliness_noise.get_noise_2d(x, z)))
	amount = lerpf(amount, 1.3, foothill)
	return h * hills_height * amount


# --- Mountain range -------------------------------------------------------------

func _layout_range() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = _sub_seed(Stream.RANGE)
	_range_angle = rng.randf_range(-PI, PI)
	_range_phase = rng.randf() * TAU


## Direction (radians, atan2 convention in the island-normalised XZ plane) from the centre
## to the middle of the range. Useful for placing things relative to it.
func get_range_angle() -> float:
	return _range_angle


## x = core mask (1 on the crest, 0 at the edge of the range),
## y = foothill mask (wider than the core), z = position along the range (-1..1).
func get_range_mask(x: float, z: float) -> Vector3:
	if range_height <= 0.0:
		return Vector3.ZERO
	var half := size * 0.5
	var q := Vector2(x, z) / (half * island_radii)
	var rho := q.length()
	var theta := atan2(q.y, q.x)

	# Only a limited arc of the island is covered, tapering to nothing at both ends.
	var along := wrapf(theta - _range_angle, -PI, PI) / (deg_to_rad(range_arc_degrees) * 0.5)
	var taper := 1.0 - smoothstep(0.55, 1.0, absf(along))
	if taper <= 0.0:
		return Vector3(0.0, 0.0, along)

	# Crest line: a ring around the island centre (the keep-out ring keeps it off the middle),
	# meandering with noise.
	var centre := range_radius
	if range_noise:
		var spine := Vector2(cos(theta) * island_radii.x, sin(theta) * island_radii.y) * half * range_radius
		centre += range_noise.get_noise_2d(spine.x + 3000.0, spine.y - 3000.0) * range_meander

	# Distance from the crest in metres (rho is in island-normalised units).
	var avg_radius := half * (island_radii.x + island_radii.y) * 0.5
	var dist := absf(rho - centre) * avg_radius
	if range_noise:
		dist = maxf(dist + range_noise.get_noise_2d(x - 5000.0, z + 5000.0) * range_width * 0.3, 0.0)
	var across := dist / range_width

	var core := (1.0 - smoothstep(0.0, 1.0, across)) * taper
	var foot := (1.0 - smoothstep(0.0, 2.6, across)) * taper
	return Vector3(core, foot, along)


func _mountain_height(x: float, z: float, m: Vector3) -> float:
	if m.x <= 0.0 or range_noise == null:
		return 0.0
	# Sharp crests and valleys within the range.
	var ridge := pow(1.0 - absf(range_noise.get_noise_2d(x, z)), 2.0)
	var shape := 0.35 + 0.65 * ridge
	# Evenly spaced saddles along the range, so there are always ways through.
	var pass_wave := 0.5 + 0.5 * cos(m.z * PI * range_passes + _range_phase)
	var passes := 1.0 - range_pass_depth * pow(pass_wave, 6.0)
	return m.x * range_height * shape * passes


# --- Biomes -----------------------------------------------------------------

func _place_foci() -> void:
	var n := foci.size()
	_focus_positions.resize(n)
	_focus_radii.resize(n)
	if n == 0:
		return

	var rng := RandomNumberGenerator.new()
	rng.seed = _sub_seed(Stream.FOCUS)
	var start_angle := rng.randf() * TAU
	var half := size * 0.5
	for i in n:
		# Even spacing around the island; jitter up to ~0.6 rad and ~0.2 of the distance.
		var angle := start_angle + TAU * i / n + rng.randf_range(-1.0, 1.0) * focus_jitter * 0.6
		var dist := focus_placement + rng.randf_range(-1.0, 1.0) * focus_jitter * 0.2
		dist = clampf(dist, 0.0, 0.95)
		# Follows the elliptical island, so foci stay inland on both axes.
		_focus_positions[i] = Vector2(cos(angle) * island_radii.x, sin(angle) * island_radii.y) * half * dist

	# Cap each radius so neighbouring biomes can't touch, leaving a neutral gap.
	for i in n:
		var focus := foci[i]
		if focus == null:
			_focus_radii[i] = 0.0
			continue
		var r := focus.radius
		if n > 1:
			var nearest := INF
			for j in n:
				if j != i:
					nearest = minf(nearest, _focus_positions[i].distance_to(_focus_positions[j]))
			# Each biome gets at most half the distance, minus the margin and the edge wobble.
			r = minf(r, nearest * 0.5 * (1.0 - biome_gap) / (1.0 + edge_roughness))
		_focus_radii[i] = r


## Local XZ positions of the foci, for gameplay use (valid after prepare()).
func get_focus_positions() -> PackedVector2Array:
	return _focus_positions


## Returns biome weights packed in a Color: r = magic forest, g = frostlands, b = spare.
func get_biome_weights(x: float, z: float) -> Color:
	var w := PackedFloat32Array([0.0, 0.0, 0.0])
	var warp := 0.0
	if biome_edge_noise:
		warp = biome_edge_noise.get_noise_2d(x, z)
	var p := Vector2(x, z)
	for i in mini(foci.size(), _focus_positions.size()):
		var focus := foci[i]
		var r := _focus_radii[i]
		if focus == null or r <= 0.0:
			continue
		var d: float = p.distance_to(_focus_positions[i]) + warp * r * edge_roughness
		var influence := 1.0 - smoothstep(r * focus.core, r, d)
		var idx := int(focus.biome)
		w[idx] = maxf(w[idx], influence * focus.strength)
	var total := w[0] + w[1] + w[2]
	if total > 1.0:
		for i in 3:
			w[i] /= total
	return Color(w[0], w[1], w[2], 1.0)


## Biomes only ever add height, so they never dig below the plains.
func _biome_height(x: float, z: float, w: Color) -> float:
	if detail_noise == null:
		return 0.0
	var n := detail_noise.get_noise_2d(x, z)
	var h := 0.0
	h += w.r * _unit(n) * forest_hill_height # rolling hills
	h += w.g * pow(1.0 - absf(n), 2.0) * frost_ridge_height # ridged / jagged
	return h


# --- Height / normals --------------------------------------------------------

func get_height(x: float, z: float) -> float:
	var land := land_base
	if noise:
		land += _unit(noise.get_noise_2d(x, z)) * height
	var m := get_range_mask(x, z)
	land += _hills_height(x, z, m.y)
	land += _mountain_height(x, z, m)
	land += _biome_height(x, z, get_biome_weights(x, z))
	return lerpf(sea_floor_depth, land, get_land_profile(x, z))


## Surface normal from finite differences. `epsilon` is the sampling distance in metres
## (use roughly the mesh quad size).
func get_normal(x: float, z: float, epsilon: float = 1.0) -> Vector3:
	var normal := Vector3(
		- (get_height(x + epsilon, z) - get_height(x - epsilon, z)) / (2.0 * epsilon),
		1.0,
		- (get_height(x, z + epsilon) - get_height(x, z - epsilon)) / (2.0 * epsilon),
	)
	return normal.normalized()