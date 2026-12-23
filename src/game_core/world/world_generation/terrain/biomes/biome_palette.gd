@tool
class_name BiomePalette
extends Resource
## The colours of one biome (Biome.palette): ground, cliffs, shore, trees, and the sky and
## light over it. Terrain packs every biome's palette into one texture for the terrain, grass
## and tree shaders (WorldShading.set_biome_palettes()), which blend them across biome
## borders; WorldAtmosphere blends the sky and light. Colours are in sRGB, as picked.

@export_group("Ground")
## Ground colour by height: left = waterline, right = the highest possible peak.
@export var ground: Gradient:
	set(v):
		ground = WorldUtils.rewatch(ground, v, emit_changed)
		emit_changed()

## Large patches of the ground (and the grass on it) are pulled towards this colour, following
## the terrain material's ground_noise. E.g. dry grass, fallen leaves, blue snow.
@export var patch_color: Color = Color(0.72, 0.68, 0.26):
	set(v):
		patch_color = v
		emit_changed()

## Steep slopes.
@export var rock_color: Color = Color(0.45, 0.42, 0.38):
	set(v):
		rock_color = v
		emit_changed()

## Beaches, up to the terrain material's sand_height.
@export var sand_color: Color = Color(0.8, 0.73, 0.52):
	set(v):
		sand_color = v
		emit_changed()

@export_group("Trees")
## Leaf colours and how often each is picked. Every tree in this biome picks one at random,
## whatever its species (species only decide the shape).
@export var leaf_colors: Dictionary[Color, float] = {Color(0.6, 0.68, 0.22): 1.0}:
	set(v):
		leaf_colors = v
		emit_changed()

## Multiplies the bark texture (on top of the tree material's bark settings).
@export var bark_tint: Color = Color(1.0, 1.0, 1.0):
	set(v):
		bark_tint = v
		emit_changed()

@export_group("Sky and light")
## Sun colour and strength.
@export var sun_color: Color = Color(1.0, 0.87, 0.7):
	set(v):
		sun_color = v
		emit_changed()

@export_range(0.0, 4.0, 0.01) var sun_energy: float = 1.35:
	set(v):
		sun_energy = v
		emit_changed()

## Sky straight up and at the horizon (a ProceduralSkyMaterial's colours).
@export var sky_top_color: Color = Color(0.11, 0.46, 0.68):
	set(v):
		sky_top_color = v
		emit_changed()

@export var sky_horizon_color: Color = Color(0.93, 0.84, 0.67):
	set(v):
		sky_horizon_color = v
		emit_changed()

## Distance haze.
@export var fog_color: Color = Color(0.93, 0.83, 0.66):
	set(v):
		fog_color = v
		emit_changed()

@export_range(0.0, 0.01, 0.0001) var fog_density: float = 0.0006:
	set(v):
		fog_density = v
		emit_changed()


## The ground gradient, or a plain green-to-ochre one if none is set.
func get_ground_gradient() -> Gradient:
	if ground:
		return ground
	var fallback: Gradient = Gradient.new()
	fallback.set_color(0, Color(0.36, 0.52, 0.16))
	fallback.set_color(1, Color(0.66, 0.62, 0.3))
	return fallback


## The leaf colours as linear colours with cumulative weights (0..1), for picking.
## Falls back to one mid green if the list is empty or all weights are 0.
func get_leaf_table() -> Array:
	var colors: PackedColorArray = PackedColorArray()
	var cumulative: PackedFloat32Array = PackedFloat32Array()
	var total: float = 0.0
	for color: Color in leaf_colors:
		var weight: float = maxf(leaf_colors[color], 0.0)
		if weight <= 0.0:
			continue
		total += weight
		colors.append(color.srgb_to_linear())
		cumulative.append(total)
	if total <= 0.0:
		return [PackedColorArray([Color(0.4, 0.55, 0.2).srgb_to_linear()]), PackedFloat32Array([1.0])]
	for i: int in cumulative.size():
		cumulative[i] /= total
	return [colors, cumulative]
