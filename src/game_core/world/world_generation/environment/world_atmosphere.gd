@tool
class_name WorldAtmosphere
extends RefCounted
## Blends the sky, haze and sun towards the biomes' palettes (BiomePalette "Sky and light") by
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

var _world: GameWorld
var _current_weights: Vector3 = Vector3(-1.0, 0.0, 0.0) ## Current blend per biome index; x < 0 = unset.
var _target_weights: Vector3 = Vector3(-1.0, 0.0, 0.0) ## x < 0 = not sampled yet.
var _sky_timer: float = 0.0
var _sky_top: Color = Color(0, 0, 0, 0) ## Last colours given to the sky.
var _sky_horizon: Color = Color(0, 0, 0, 0)


func _init(world: GameWorld) -> void:
	_world = world


## Re-samples the biome weights at `center` (the world's space). Call a few times a second.
func update_target(center: Vector2) -> void:
	var generator: TerrainGenerator = _world.get_generator()
	if generator == null or generator.biomes == null or Engine.is_editor_hint():
		return
	var sum: Vector3 = Vector3.ZERO
	var offsets: Array[Vector2] = [Vector2.ZERO, Vector2(SAMPLE_RADIUS, 0.0), Vector2(-SAMPLE_RADIUS, 0.0),
			Vector2(0.0, SAMPLE_RADIUS), Vector2(0.0, -SAMPLE_RADIUS)]
	for offset: Vector2 in offsets:
		var terrain_sample: Color = generator.sample(center.x + offset.x, center.y + offset.y)
		sum += BiomeMap.expand_weights(terrain_sample)
	var total: float = sum.x + sum.y + sum.z
	_target_weights = sum / total if total > 0.0 else Vector3(1.0, 0.0, 0.0)


## Moves the blend towards the target and applies it. Call every frame.
func process(delta: float) -> void:
	var generator: TerrainGenerator = _world.get_generator()
	if generator == null or generator.biomes == null or Engine.is_editor_hint() or _target_weights.x < 0.0:
		return
	var environment: Environment = _environment()
	var sun: DirectionalLight3D = _world.sun
	if environment == null and sun == null:
		return
	if _current_weights.x < 0.0:
		_current_weights = _target_weights
	else:
		_current_weights = _current_weights.lerp(_target_weights, 1.0 - exp(-delta / BLEND_TIME))

	# Per biome index; indices without a biome repeat the first (their weight is 0).
	var biome_list: Array[Biome] = generator.biomes.get_biome_list()
	var biomes: Array[BiomePalette] = []
	for index: int in BiomeMap.MAX_BIOMES:
		biomes.append(biome_list[index if index < biome_list.size() else 0].get_palette())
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
	if _max_channel_difference(top, _sky_top) < SKY_THRESHOLD \
			and _max_channel_difference(horizon, _sky_horizon) < SKY_THRESHOLD:
		return
	_sky_timer = SKY_INTERVAL
	_sky_top = top
	_sky_horizon = horizon
	sky.sky_top_color = top
	sky.sky_horizon_color = horizon
	sky.ground_horizon_color = horizon


func _environment() -> Environment:
	var world: WorldEnvironment = _world.world_environment
	if world and world.environment:
		return world.environment
	return null


func _blend_color(biomes: Array[BiomePalette], property: StringName) -> Color:
	var blended: Color = Color(0, 0, 0, 0)
	for i: int in BiomeMap.MAX_BIOMES:
		blended += (biomes[i].get(property) as Color).srgb_to_linear() * _current_weights[i]
	return blended.linear_to_srgb()


func _blend_float(biomes: Array[BiomePalette], property: StringName) -> float:
	var blended: float = 0.0
	for i: int in BiomeMap.MAX_BIOMES:
		blended += float(biomes[i].get(property)) * _current_weights[i]
	return blended


static func _max_channel_difference(a: Color, b: Color) -> float:
	return maxf(absf(a.r - b.r), maxf(absf(a.g - b.g), absf(a.b - b.b)))
