@tool
class_name MountainRange
extends Resource
## Mountains along the borders of a PlateMap: steep walls rising to a sharp ridge of peaks.
## Returns height to ADD on top of whatever is there, so ranges can run out into the sea.
##
## Shape: every cross-section is a steep-sided ridge whose top (the apex) follows the plate
## border. Peaks, gaps and sinking into the sea only lower the apex; the walls keep the same
## steepness, so lower parts are also narrower and ranges end in points, never in flat slabs.

## Peaks along the ridge and the wobble of the walls. Keep it smooth (fractal gain around 0.5):
## a high gain turns the ridge into pillars. Created automatically if left empty.
@export var noise: FastNoiseLite:
	set(v):
		noise = TerrainUtils.rewatch(noise, v, emit_changed)
		emit_changed()

## Decides where ranges are broken by openings. Created automatically if left empty.
@export var gap_noise: FastNoiseLite:
	set(v):
		gap_noise = TerrainUtils.rewatch(gap_noise, v, emit_changed)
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
@export_range(0.0, 0.6, 0.05) var gaps: float = 0.25:
	set(v):
		gaps = v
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
	_plates = plates
	_island = island
	if noise == null:
		noise = TerrainUtils.make_noise(300.0, 3, 0.5)
	if gap_noise == null:
		gap_noise = TerrainUtils.make_noise(500.0, 1, 0.5)
	TerrainUtils.seed_noise(noise, TerrainUtils.sub_seed(world_seed, TerrainUtils.Stream.RANGE_NOISE))
	TerrainUtils.seed_noise(gap_noise, TerrainUtils.sub_seed(world_seed, TerrainUtils.Stream.MOUNTAIN_GAPS))


## Takes over the prepared state of another copy: only the links to this copy's own modules.
func link(plates: PlateMap, island: IslandShape) -> void:
	_plates = plates
	_island = island


## Tallest the mountains can get, bumps included.
func get_max_height() -> float:
	return height * (1.0 + roughness)


func get_height(x: float, z: float) -> float:
	return get_height_from(x, z, _plates.sample(x, z))


## Same as get_height(), for callers that already have PlateMap.sample() for this point.
func get_height_from(x: float, z: float, border: Vector4) -> float:
	if height <= 0.0:
		return 0.0
	# border.y: distance to the nearest plate border that carries a range.
	if border.y > width * (1.0 + edge_wobble):
		return 0.0

	var apex: float = _apex(x, z)
	if apex <= 0.0:
		return 0.0

	# Walls keep their steepness, so a lower apex also means a narrower range.
	var wobble: float = noise.get_noise_2d(x - 5000.0, z + 5000.0) * width * edge_wobble
	var dist: float = maxf(border.y + wobble, 0.0)
	var t: float = 1.0 - dist / (width * apex)
	if t <= 0.0:
		return 0.0

	var h: float = pow(t, peak_sharpness)
	# Bumps at ~1/4 the peak spacing, faded out at the foot so the base stays clean.
	var bumps: float = noise.get_noise_2d(x * 4.0 + 1234.0, z * 4.0 - 4321.0) * roughness * minf(t * 4.0, 1.0)
	return height * apex * maxf(h + bumps, 0.0)


## Relative ridge height (0..1) at a point: peaks, gaps and sinking into the sea.
func _apex(x: float, z: float) -> float:
	var coast: float = _island.get_coast_distance(x, z)

	# Sinks into the sea within sea_reach. A little noise keeps the ends from being uniform.
	var shore: float = coast + noise.get_noise_2d(x + 9000.0, z + 3000.0) * sea_falloff * 0.3
	var ashore: float = smoothstep(-sea_reach, -sea_reach + sea_falloff, shore)
	if ashore <= 0.0:
		return 0.0

	# Gaps only well inland: the stretch that crosses the coast is always kept.
	var inland: float = smoothstep(maxf(sea_reach, 100.0), maxf(sea_reach, 100.0) * 2.0, coast)
	var open: float = maxf(_openness(x, z), 1.0 - inland)
	if open <= 0.0:
		return 0.0

	var peaks: float = TerrainUtils.unit(noise.get_noise_2d(x, z))
	return lerpf(1.0 - jaggedness, 1.0, peaks) * open * ashore


## 0 inside a gap, rising to 1 over `width` metres from its edge. Measured in metres (noise
## value over its slope), so range ends slope down as steeply as the walls, not more.
func _openness(x: float, z: float) -> float:
	var u: float = TerrainUtils.unit(gap_noise.get_noise_2d(x, z)) - gaps
	if u <= 0.0:
		return 0.0
	const E: float = 2.0
	var slope: float = Vector2(
		TerrainUtils.unit(gap_noise.get_noise_2d(x + E, z)) - TerrainUtils.unit(gap_noise.get_noise_2d(x - E, z)),
		TerrainUtils.unit(gap_noise.get_noise_2d(x, z + E)) - TerrainUtils.unit(gap_noise.get_noise_2d(x, z - E)),
	).length() / (2.0 * E)
	return clampf(u / maxf(slope, 0.00001) / width, 0.0, 1.0)
