// Ground colour shared by the terrain and the grass shaders, so grass matches the ground under it.
// TerrainGrass copies these uniforms from the terrain material onto the grass material.

// Pushed in from terrain.gd (Terrain.rebuild()): the tallest possible point above sea level (y = 0).
// Gradient position 0 = waterline, 1 = highest possible peak. Anything underwater clamps to 0.
uniform float height = 32.0;

group_uniforms height_gradients;
uniform sampler2D color_gradient : source_color;  // default / temperate plains
uniform sampler2D forest_gradient : source_color; // magic forest (biome weight r)
uniform sampler2D frost_gradient : source_color;  // frostlands (biome weight g)
group_uniforms;

group_uniforms plates;
// Tectonic plates (they mark the biome areas).
uniform float plate_tint : hint_range(0.0, 1.0) = 0.35;
uniform float plate_saturation : hint_range(0.0, 1.0) = 0.6;
group_uniforms;

vec3 hue_to_rgb(float h) {
	vec3 k = abs(fract(h + vec3(0.0, 2.0 / 3.0, 1.0 / 3.0)) * 6.0 - 3.0) - 1.0;
	return clamp(k, 0.0, 1.0);
}

// Height gradient blended by biome, tinted by the plate's hue (brightness kept).
// Excludes sand, rock, water and plate borders. textureLod so it also works in vertex().
vec3 terrain_ground_color(float y, float forest_weight, float frost_weight, float plate_hue) {
	vec2 uv = vec2(clamp(y / height, 0.0, 1.0));
	vec3 albedo = textureLod(color_gradient, uv, 0.0).rgb;
	albedo = mix(albedo, textureLod(forest_gradient, uv, 0.0).rgb, forest_weight);
	albedo = mix(albedo, textureLod(frost_gradient, uv, 0.0).rgb, frost_weight);

	vec3 plate_color = mix(vec3(1.0), hue_to_rgb(plate_hue), plate_saturation);
	float luma = dot(albedo, vec3(0.299, 0.587, 0.114));
	vec3 tinted = plate_color * luma / max(dot(plate_color, vec3(0.299, 0.587, 0.114)), 0.001);
	return mix(albedo, tinted, plate_tint);
}
