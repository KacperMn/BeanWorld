@tool
class_name MountainRange
extends Resource
## Mountains along the borders of a PlateMap: steep walls rising to a sharp ridge of peaks.
## Returns height to ADD on top of whatever is there, so ranges can run out into the sea.
##
## Shape: every cross-section is a steep-sided ridge whose top (the ridge line) follows the
## plate border. Peaks, gaps and sinking into the sea only lower the ridge line; the walls keep the same
## steepness, so lower parts are also narrower and ranges end in points, never in flat slabs.

## Peaks along the ridge and the wobble of the walls. Keep it smooth (fractal gain around 0.5):
## a high gain turns the ridge into pillars. Created automatically if left empty.
@export var peak_noise: FastNoiseLite:
	set(v):
		peak_noise = WorldUtils.rewatch(peak_noise, v, emit_changed)
		emit_changed()

## Decides where ranges are broken by openings. Created automatically if left empty.
@export var gap_noise: FastNoiseLite:
	set(v):
		gap_noise = WorldUtils.rewatch(gap_noise, v, emit_changed)
		emit_changed()

## Height of the tallest peaks above the ground, in metres. 0 disables the mountains.
@export_range(0.0, 400.0, 5.0) var height: float = 150.0:
	set(v):
		height = v
		emit_changed()

## Half-width of a range at its tallest peaks, in metres, measured from the plate border.
## Together with height it sets the wall steepness: height / width (2 = about 63 degrees).
@export_range(20.0, 300.0, 5.0) var width: float = 60.0:
	set(v):
		width = v
		emit_changed()

## Shape of the walls. 1 = straight walls to a sharp ridge. Higher = spires on a flared base,
## lower = bulkier shoulders under the ridge.
@export_range(0.5, 2.5, 0.05) var peak_sharpness: float = 1.0:
	set(v):
		peak_sharpness = v
		emit_changed()

## How much the peaks vary in height along the ridge (0 = even ridge, 1 = peaks and deep saddles).
@export_range(0.0, 1.0, 0.05) var jaggedness: float = 0.5:
	set(v):
		jaggedness = v
		emit_changed()

## Small-scale bumps on the walls, as a fraction of the height. Keeps slopes from looking planar.
@export_range(0.0, 0.3, 0.01) var roughness: float = 0.06:
	set(v):
		roughness = v
		emit_changed()

## How much noise pushes the walls in and out (fraction of the width).
@export_range(0.0, 0.8, 0.05) var edge_wobble: float = 0.3:
	set(v):
		edge_wobble = v
		emit_changed()

## Roughly how much of each range is left open (0 = unbroken walls). Never near the coast,
## so a range running into the sea stays attached to the land.
@export_range(0.0, 0.6, 0.05) var gap_fraction: float = 0.25:
	set(v):
		gap_fraction = v
		emit_changed()

@export_group("Coast")
## How far past the coastline a range can run before it has fully sunk, in metres.
## Ranges further out at sea than this don't exist at all.
@export_range(0.0, 1000.0, 10.0) var sea_reach: float = 160.0:
	set(v):
		sea_reach = v
		emit_changed()

## Distance over which a range sinks into the sea, in metres (ends at sea_reach).
## Small = cut off abruptly, large = slopes gently under the water.
@export_range(1.0, 500.0, 5.0) var sea_falloff: float = 100.0:
	set(v):
		sea_falloff = v
		emit_changed()

var _plates: PlateMap
var _island: IslandShape


func prepare(world_seed: int, plates: PlateMap, island: IslandShape) -> void:
	link(plates, island)
	if peak_noise == null:
		peak_noise = WorldUtils.make_noise(300.0, 3, 0.5)
	if gap_noise == null:
		gap_noise = WorldUtils.make_noise(500.0, 1, 0.5)
	WorldUtils.seed_noise(peak_noise, WorldUtils.sub_seed(world_seed, WorldUtils.Stream.RANGE_NOISE))
	WorldUtils.seed_noise(gap_noise, WorldUtils.sub_seed(world_seed, WorldUtils.Stream.MOUNTAIN_GAPS))


## Links this copy to its generator's other modules. All the prepared state there is: see
## TerrainGenerator.duplicate_prepared().
func link(plates: PlateMap, island: IslandShape) -> void:
	_plates = plates
	_island = island


## Tallest the mountains can get, bumps included.
func get_max_height() -> float:
	return height * (1.0 + roughness)


## Mountain height at a point, from its PlateMap.sample() result.
func get_height(x: float, z: float, plate_sample: Vector4) -> float:
	if height <= 0.0:
		return 0.0
	# plate_sample.y: distance to the nearest plate border that carries a range.
	var range_distance: float = plate_sample.y
	if range_distance > width * (1.0 + edge_wobble):
		return 0.0

	var ridge_height: float = _relative_ridge_height(x, z)
	if ridge_height <= 0.0:
		return 0.0

	# Walls keep their steepness, so a lower ridge also means a narrower range.
	var wobble: float = peak_noise.get_noise_2d(x - 5000.0, z + 5000.0) * width * edge_wobble
	var distance_from_ridge: float = maxf(range_distance + wobble, 0.0)
	# 1 on the ridge line, falling to 0 at the foot of the wall.
	var up_the_wall: float = 1.0 - distance_from_ridge / (width * ridge_height)
	if up_the_wall <= 0.0:
		return 0.0

	var wall_profile: float = pow(up_the_wall, peak_sharpness)
	# Bumps at ~1/4 the peak spacing, faded out at the foot so the base stays clean.
	var bumps: float = peak_noise.get_noise_2d(x * 4.0 + 1234.0, z * 4.0 - 4321.0) * roughness \
			* minf(up_the_wall * 4.0, 1.0)
	return height * ridge_height * maxf(wall_profile + bumps, 0.0)


## Height of the ridge line at a point, relative to `height` (0..1): peaks, gaps and sinking
## into the sea.
func _relative_ridge_height(x: float, z: float) -> float:
	var coast_distance: float = _island.get_coast_distance(x, z)

	# Sinks into the sea within sea_reach. A little noise keeps the ends from being uniform.
	var noisy_coast_distance: float = coast_distance + peak_noise.get_noise_2d(x + 9000.0, z + 3000.0) * sea_falloff * 0.3
	var above_sea: float = smoothstep(-sea_reach, -sea_reach + sea_falloff, noisy_coast_distance)
	if above_sea <= 0.0:
		return 0.0

	# Gaps only well inland: the stretch that crosses the coast is always kept.
	var gap_free_distance: float = maxf(sea_reach, 100.0)
	var gaps_allowed: float = smoothstep(gap_free_distance, gap_free_distance * 2.0, coast_distance)
	var wall_presence: float = maxf(_wall_presence(x, z), 1.0 - gaps_allowed)
	if wall_presence <= 0.0:
		return 0.0

	var peak_value: float = WorldUtils.noise_to_unit(peak_noise.get_noise_2d(x, z))
	return lerpf(1.0 - jaggedness, 1.0, peak_value) * wall_presence * above_sea


## 0 inside a gap, rising to 1 over `width` metres from its edge. Measured in metres (noise
## value over its slope), so range ends slope down as steeply as the walls, not more.
func _wall_presence(x: float, z: float) -> float:
	var past_gap_edge: float = WorldUtils.noise_to_unit(gap_noise.get_noise_2d(x, z)) - gap_fraction
	if past_gap_edge <= 0.0:
		return 0.0
	const SLOPE_SAMPLE_OFFSET: float = 2.0
	var noise_slope: float = Vector2(
		WorldUtils.noise_to_unit(gap_noise.get_noise_2d(x + SLOPE_SAMPLE_OFFSET, z))
				- WorldUtils.noise_to_unit(gap_noise.get_noise_2d(x - SLOPE_SAMPLE_OFFSET, z)),
		WorldUtils.noise_to_unit(gap_noise.get_noise_2d(x, z + SLOPE_SAMPLE_OFFSET))
				- WorldUtils.noise_to_unit(gap_noise.get_noise_2d(x, z - SLOPE_SAMPLE_OFFSET)),
	).length() / (2.0 * SLOPE_SAMPLE_OFFSET)
	var metres_past_gap_edge: float = past_gap_edge / maxf(noise_slope, 0.00001)
	return clampf(metres_past_gap_edge / width, 0.0, 1.0)
