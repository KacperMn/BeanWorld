@tool
class_name TerrainAtmosphere
extends RefCounted
## Blends the sky, haze and sun towards the biome palettes (BiomePalette "Sky and light") by
## the biome weights around the focus, smoothly over time. Runs only in the game, so the
## scene's own Environment and light stay untouched in the editor.
## Changing the sky makes Godot redraw its radiance, so the sky is only updated when its
## colours have moved visibly, at most a few times a second.

## Seconds to cover most (~63%) of the way to a new biome's look.
const BLEND_TIME: float = 2.5
## Biome weights are averaged over a ring this wide around the focus (metres), so crossing a
## sharp border still blends gradually.
const SAMPLE_RADIUS: float = 60.0
## Seconds between sky updates while blending.
const SKY_INTERVAL: float = 0.25
## Largest colour change (0..1 per channel) that skips a sky update.
const SKY_THRESHOLD: float = 0.004

var _terrain: Terrain
var _weights: Vector3 = Vector3(-1.0, 0.0, 0.0) ## Current blend (plains, forest, frost); x < 0 = unset.
var _target: Vector3 = Vector3(-1.0, 0.0, 0.0) ## x < 0 = not sampled yet.
var _sky_timer: float = 0.0
var _sky_top: Color = Color(0, 0, 0, 0) ## Last colours given to the sky.
var _sky_horizon: Color = Color(0, 0, 0, 0)


func _init(terrain: Terrain) -> void:
	_terrain = terrain


## Re-samples the biome weights at `center` (terrain space). Call a few times a second.
func update_target(center: Vector2) -> void:
	var generator: TerrainGenerator = _terrain.generator
	if generator == null or _terrain.palette == null or Engine.is_editor_hint():
		return
	var sum: Vector3 = Vector3.ZERO
	var offsets: Array[Vector2] = [Vector2.ZERO, Vector2(SAMPLE_RADIUS, 0.0), Vector2(-SAMPLE_RADIUS, 0.0),
			Vector2(0.0, SAMPLE_RADIUS), Vector2(0.0, -SAMPLE_RADIUS)]
	for offset: Vector2 in offsets:
		var w: Color = generator.get_biome_weights(center.x + offset.x, center.y + offset.y)
		sum += Vector3(maxf(0.0, 1.0 - w.r - w.g), w.r, w.g)
	var total: float = sum.x + sum.y + sum.z
	_target = sum / total if total > 0.0 else Vector3(1.0, 0.0, 0.0)


## Moves the blend towards the target and applies it. Call every frame.
func process(delta: float) -> void:
	var palette: WorldPalette = _terrain.palette
	if palette == null or Engine.is_editor_hint() or _target.x < 0.0:
		return
	var environment: Environment = _environment()
	var sun: DirectionalLight3D = _terrain.sun
	if environment == null and sun == null:
		return
	if _weights.x < 0.0:
		_weights = _target
	else:
		_weights = _weights.lerp(_target, 1.0 - exp(-delta / BLEND_TIME))

	var biomes: Array[BiomePalette] = [palette.get_biome(0), palette.get_biome(1), palette.get_biome(2)]
	if sun:
		sun.light_color = _blend_color(biomes, &"sun_color")
		sun.light_energy = _blend_float(biomes, &"sun_energy")
	if environment == null:
		return
	if environment.fog_enabled:
		environment.fog_light_color = _blend_color(biomes, &"fog_color")
		environment.fog_density = _blend_float(biomes, &"fog_density")

	_sky_timer -= delta
	var sky: ProceduralSkyMaterial = environment.sky.sky_material as ProceduralSkyMaterial \
			if environment.sky else null
	if sky == null or _sky_timer > 0.0:
		return
	var top: Color = _blend_color(biomes, &"sky_top_color")
	var horizon: Color = _blend_color(biomes, &"sky_horizon_color")
	if _color_delta(top, _sky_top) < SKY_THRESHOLD and _color_delta(horizon, _sky_horizon) < SKY_THRESHOLD:
		return
	_sky_timer = SKY_INTERVAL
	_sky_top = top
	_sky_horizon = horizon
	sky.sky_top_color = top
	sky.sky_horizon_color = horizon
	sky.ground_horizon_color = horizon


func _environment() -> Environment:
	var world: WorldEnvironment = _terrain.world_environment
	if world and world.environment:
		return world.environment
	return null


func _blend_color(biomes: Array[BiomePalette], property: StringName) -> Color:
	var c: Color = Color(0, 0, 0, 0)
	for i: int in 3:
		c += (biomes[i].get(property) as Color).srgb_to_linear() * _weights[i]
	return c.linear_to_srgb()


func _blend_float(biomes: Array[BiomePalette], property: StringName) -> float:
	var v: float = 0.0
	for i: int in 3:
		v += float(biomes[i].get(property)) * _weights[i]
	return v


static func _color_delta(a: Color, b: Color) -> float:
	return maxf(absf(a.r - b.r), maxf(absf(a.g - b.g), absf(a.b - b.b)))
