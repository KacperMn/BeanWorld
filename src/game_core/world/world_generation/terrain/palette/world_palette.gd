@tool
class_name WorldPalette
extends Resource
## One BiomePalette per biome. Terrain pushes it into the terrain material (and from there into
## the grass and tree materials), the trees pick their leaf colours from it, and
## TerrainAtmosphere blends its sky and light by the biome around the focus.
## Biome index order everywhere: 0 = plains, 1 = magic forest, 2 = frostlands (the terrain's
## vertex colour: plains = 1 - r - g, magic forest = r, frostlands = g).

const BIOME_COUNT: int = 3
const GRADIENT_WIDTH: int = 256

## Shader parameters set by apply(). TerrainGrass and TerrainTrees copy them on (with the
## terrain material's other colour settings, see TerrainGrass.COLOR_PARAMS).
const PARAMS: Array[StringName] = [&"plains_gradient", &"forest_gradient", &"frost_gradient",
		&"patch_colors", &"rock_colors", &"sand_colors", &"bark_tints"]

@export var plains: BiomePalette:
	set(v):
		plains = TerrainUtils.rewatch(plains, v, _on_biome_changed)
		_on_biome_changed()

@export var magic_forest: BiomePalette:
	set(v):
		magic_forest = TerrainUtils.rewatch(magic_forest, v, _on_biome_changed)
		_on_biome_changed()

@export var frostlands: BiomePalette:
	set(v):
		frostlands = TerrainUtils.rewatch(frostlands, v, _on_biome_changed)
		_on_biome_changed()

var _gradients: Array[GradientTexture1D] = []


## Palette of biome `index` (see the order above); never null.
func get_biome(index: int) -> BiomePalette:
	var palette: BiomePalette = [plains, magic_forest, frostlands][index]
	if palette == null:
		palette = BiomePalette.new()
	return palette


## Sets the palette's shader parameters (PARAMS) on `material`. Colours go in linear.
func apply(material: ShaderMaterial) -> void:
	if material == null:
		return
	if _gradients.is_empty():
		_make_gradients()
	material.set_shader_parameter(&"plains_gradient", _gradients[0])
	material.set_shader_parameter(&"forest_gradient", _gradients[1])
	material.set_shader_parameter(&"frost_gradient", _gradients[2])
	var patch: PackedVector3Array = PackedVector3Array()
	var rock: PackedVector3Array = PackedVector3Array()
	var sand: PackedVector3Array = PackedVector3Array()
	var bark: PackedVector3Array = PackedVector3Array()
	for i: int in BIOME_COUNT:
		var biome: BiomePalette = get_biome(i)
		patch.append(_linear(biome.patch_color))
		rock.append(_linear(biome.rock_color))
		sand.append(_linear(biome.sand_color))
		bark.append(_linear(biome.bark_tint))
	material.set_shader_parameter(&"patch_colors", patch)
	material.set_shader_parameter(&"rock_colors", rock)
	material.set_shader_parameter(&"sand_colors", sand)
	material.set_shader_parameter(&"bark_tints", bark)


## Per biome: [linear colours, cumulative weights], see BiomePalette.get_leaf_table().
func get_leaf_tables() -> Array:
	var tables: Array = []
	for i: int in BIOME_COUNT:
		tables.append(get_biome(i).get_leaf_table())
	return tables


static func _linear(color: Color) -> Vector3:
	var c: Color = color.srgb_to_linear()
	return Vector3(c.r, c.g, c.b)


func _make_gradients() -> void:
	_gradients.clear()
	for i: int in BIOME_COUNT:
		var texture: GradientTexture1D = GradientTexture1D.new()
		texture.width = GRADIENT_WIDTH
		var gradient: Gradient = get_biome(i).ground
		if gradient == null:
			gradient = Gradient.new()
			gradient.set_color(0, Color(0.36, 0.52, 0.16))
			gradient.set_color(1, Color(0.66, 0.62, 0.3))
		texture.gradient = gradient
		_gradients.append(texture)


func _on_biome_changed() -> void:
	_gradients.clear()
	emit_changed()
