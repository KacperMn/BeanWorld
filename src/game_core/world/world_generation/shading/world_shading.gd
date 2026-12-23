@tool
class_name WorldShading
extends RefCounted
## The script side of the shared shader includes in this folder: the names of their uniforms
## and how to set them, so no other script spells out those names.
## - terrain_globals.gdshaderinc: world-wide values every terrain, grass and tree shader reads
##   (global shader uniforms, declared in Project Settings > Shader Globals): the focus, the
##   render distance, the wind, the peak height and the biome palettes. Set once here, not per
##   material.
## - scatter_detail.gdshaderinc: how far grass and tree models are drawn in full detail
##   (VideoSettings "Grass" and "Trees"), set on each scatter layer's private material copies.
## - terrain_color.gdshaderinc: the ground colour settings authored on the terrain material and
##   copied onto the grass and tree materials.
## - camera_clearance.gdshaderinc: the grass kept out of the camera's view.
## - terrain.gdshader: the shore band the grass grows above.

## Uniforms of terrain_color.gdshaderinc authored on the terrain material, copied from there by
## copy_color_uniforms().
const COLOR_UNIFORMS: Array[StringName] = [&"ground_noise", &"patch_size", &"patch_strength",
		&"patch_start", &"patch_end", &"detail_noise", &"detail_size", &"grain_strength",
		&"grain_coarse_scale"]

## Layout of the biome palette texture (terrain_globals.gdshaderinc must match): one row per
## biome index with its ground gradient, GRADIENT_WIDTH texels from waterline to peak, then a
## row with PALETTE_COLORS texels per biome: patch, rock, sand, bark tint. Linear colours.
const GRADIENT_WIDTH: int = 256
const PALETTE_COLORS: int = 4

# The palette texture handed to the renderer, kept so it stays alive.
static var _palette_texture: ImageTexture


# --- terrain_globals.gdshaderinc ----------------------------------------------------

## The focus (render distance and level-of-detail centre), in world space. Every frame it moves.
static func set_focus(world_position: Vector3) -> void:
	RenderingServer.global_shader_parameter_set(&"terrain_focus", world_position)


## `radius` 0 = no limit; `fade` is the width of the dithered edge, in metres.
static func set_render_distance(radius: float, fade: float) -> void:
	RenderingServer.global_shader_parameter_set(&"terrain_render_radius", radius)
	RenderingServer.global_shader_parameter_set(&"terrain_render_fade", fade)


## The wind every grass blade and tree sways in: `direction` in the XZ plane (normalised here),
## `strength` (tree sway 10 m above the foot, in metres; grass bends by its own share of it)
## and `speed` (how fast it sways, and how fast gusts travel over the grass).
static func set_wind(direction: Vector2, strength: float, speed: float) -> void:
	RenderingServer.global_shader_parameter_set(&"terrain_wind_direction", direction.normalized())
	RenderingServer.global_shader_parameter_set(&"terrain_wind_strength", strength)
	RenderingServer.global_shader_parameter_set(&"terrain_wind_speed", speed)


## The tallest point the terrain can reach above sea level: the top of the colour gradients.
static func set_peak_height(peak_height: float) -> void:
	RenderingServer.global_shader_parameter_set(&"terrain_peak_height", peak_height)


## Packs the palettes of `biomes` (in biome index order, see BiomeMap) into the palette
## texture. Missing biome indices repeat the first biome.
static func set_biome_palettes(biomes: Array[Biome]) -> void:
	if biomes.is_empty():
		return
	var image: Image = Image.create_empty(GRADIENT_WIDTH, BiomeMap.MAX_BIOMES + 1, false, Image.FORMAT_RGBAF)
	for index: int in BiomeMap.MAX_BIOMES:
		var palette: BiomePalette = biomes[index if index < biomes.size() else 0].get_palette()
		var gradient: Gradient = palette.get_ground_gradient()
		for texel: int in GRADIENT_WIDTH:
			image.set_pixel(texel, index, gradient.sample(float(texel) / (GRADIENT_WIDTH - 1)).srgb_to_linear())
		var colors: Array[Color] = [palette.patch_color, palette.rock_color, palette.sand_color, palette.bark_tint]
		for kind: int in PALETTE_COLORS:
			image.set_pixel(index * PALETTE_COLORS + kind, BiomeMap.MAX_BIOMES, colors[kind].srgb_to_linear())
	if _palette_texture and _palette_texture.get_size() == Vector2(image.get_size()):
		_palette_texture.update(image)
	else:
		_palette_texture = ImageTexture.create_from_image(image)
	RenderingServer.global_shader_parameter_set(&"terrain_biome_palette", _palette_texture)


# --- scatter_detail.gdshaderinc -----------------------------------------------------

## Full detail up to `distance` from the focus, fading out over the last `fade` metres (see
## VideoSettings grass and tree detail distance).
static func set_scatter_detail(material: ShaderMaterial, distance: float, fade: float) -> void:
	if material:
		material.set_shader_parameter(&"scatter_detail_distance", distance)
		material.set_shader_parameter(&"scatter_detail_fade", fade)


# --- terrain_color.gdshaderinc ------------------------------------------------------

## Copies the ground colour settings (COLOR_UNIFORMS) from `source` (the terrain material) onto
## `target`, so grass and trees are coloured like the ground they stand on.
static func copy_color_uniforms(source: ShaderMaterial, target: ShaderMaterial) -> void:
	if source == null or target == null:
		return
	for uniform: StringName in COLOR_UNIFORMS:
		var value: Variant = source.get_shader_parameter(uniform)
		if value != null:
			target.set_shader_parameter(uniform, value)


# --- camera_clearance.gdshaderinc ---------------------------------------------------

## `target`: the point to keep in view (world space). `radius`: the clear cone's radius at the
## target. `near`: everything this close to the camera is hidden too.
static func set_clearance(material: ShaderMaterial, enabled: bool, target: Vector3, radius: float,
		near: float) -> void:
	if material == null:
		return
	material.set_shader_parameter(&"clearance_enabled", enabled)
	if enabled:
		material.set_shader_parameter(&"clearance_target", target)
		material.set_shader_parameter(&"clearance_radius", radius)
		material.set_shader_parameter(&"clearance_near", near)


# --- terrain.gdshader -----------------------------------------------------------------

## Heights above the sea (x = start, y = end) over which the terrain material's sand fades
## out, so other things (the grass) can fade in over the same band.
static func get_sand_fade_heights(terrain_material: ShaderMaterial) -> Vector2:
	var start: float = get_float(terrain_material, &"sand_height", 1.5)
	return Vector2(start, start + get_float(terrain_material, &"sand_softness", 1.5))


# --- Helpers --------------------------------------------------------------------------

## A float uniform of `material`, or `fallback` if the material or the value isn't set.
static func get_float(material: ShaderMaterial, uniform: StringName, fallback: float) -> float:
	var value: Variant = material.get_shader_parameter(uniform) if material else null
	return float(value) if value != null else fallback
