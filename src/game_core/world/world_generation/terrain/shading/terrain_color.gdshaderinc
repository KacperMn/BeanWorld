// Ground colour shared by the terrain, grass and tree shaders, so they all follow the biome
// palettes (palette/world_palette.gd). Terrain pushes the palette into the terrain material;
// TerrainGrass and TerrainTrees copy these uniforms from there (TerrainGrass.COLOR_PARAMS).
// Biome index order: 0 = plains, 1 = magic forest, 2 = frostlands. Arrays hold linear colours.

// Pushed in from terrain.gd (Terrain.rebuild()): the tallest possible point above sea level (y = 0).
// Gradient position 0 = waterline, 1 = highest possible peak. Anything underwater clamps to 0.
uniform float height = 32.0;

// Set from the WorldPalette (Terrain.palette): ground colour by height, per biome.
uniform sampler2D plains_gradient : source_color, filter_linear, repeat_disable;
uniform sampler2D forest_gradient : source_color, filter_linear, repeat_disable;
uniform sampler2D frost_gradient : source_color, filter_linear, repeat_disable;
uniform vec3 patch_colors[3];
uniform vec3 rock_colors[3];
uniform vec3 sand_colors[3];
uniform vec3 bark_tints[3];

group_uniforms ground_patches;
// Large patches pulled towards each biome's patch colour. The grass follows the same patches.
uniform sampler2D ground_noise : hint_default_black, filter_linear_mipmap, repeat_enable;
// Patch size in metres (one tile of the noise texture spans this).
uniform float patch_size = 90.0;
uniform float patch_strength : hint_range(0.0, 1.0, 0.01) = 0.5;
// Noise range that fades from no patch to full patch: lower = more patches.
uniform float patch_start : hint_range(0.0, 1.0, 0.01) = 0.45;
uniform float patch_end : hint_range(0.0, 1.0, 0.01) = 0.75;
group_uniforms;

group_uniforms ground_detail;
// Brightness grain: a fine and a coarser layer of tiling noise. Shared with the grass, which
// samples it at each blade's foot, so blades stay as bright as the ground under them.
uniform sampler2D detail_noise : hint_default_black, filter_linear_mipmap_anisotropic, repeat_enable;
// Size of one tile of the detail textures, in metres.
uniform float detail_size = 6.0;
// Brightness spread of the grain (0.15 = +-15%).
uniform float grain_strength : hint_range(0.0, 1.0, 0.01) = 0.12;
// The coarser grain layer is this many times detail_size, so the fine one doesn't tile visibly.
uniform float grain_coarse_scale = 7.3;
group_uniforms;

// Brightness multiplier from the grain at `xz` (world space, metres), `amount` 0..1 of it.
// Mip level `lod` (textureLod, so it also works in vertex()).
float terrain_grain(vec2 xz, float amount, float lod) {
	vec2 duv = xz / detail_size;
	float fine = textureLod(detail_noise, duv, lod).r;
	float coarse = textureLod(detail_noise, duv / grain_coarse_scale + vec2(0.37, 0.71), 0.0).r;
	return 1.0 + ((fine + coarse) - 1.0) * grain_strength * amount;
}

// Biome weights (plains, magic forest, frostlands) from the forest and frost weights.
vec3 terrain_biome_weights(float forest_weight, float frost_weight) {
	return vec3(max(1.0 - forest_weight - frost_weight, 0.0), forest_weight, frost_weight);
}

// Palette colours blended by biome weights `w`.
vec3 terrain_patch_color(vec3 w) {
	return (patch_colors[0] * w.x + patch_colors[1] * w.y + patch_colors[2] * w.z) / max(w.x + w.y + w.z, 0.001);
}
vec3 terrain_rock_color(vec3 w) {
	return (rock_colors[0] * w.x + rock_colors[1] * w.y + rock_colors[2] * w.z) / max(w.x + w.y + w.z, 0.001);
}
vec3 terrain_sand_color(vec3 w) {
	return (sand_colors[0] * w.x + sand_colors[1] * w.y + sand_colors[2] * w.z) / max(w.x + w.y + w.z, 0.001);
}

// Share of the patch colour at `xz` (world space, metres), 0..1.
float terrain_patch(vec2 xz) {
	float n = textureLod(ground_noise, xz / patch_size, 0.0).r;
	return smoothstep(patch_start, patch_end, n) * patch_strength;
}

// Height gradient and patches, blended by biome, at `xz` (world space). Excludes sand, rock
// and water. textureLod so it also works in vertex().
vec3 terrain_ground_color(float y, float forest_weight, float frost_weight, vec2 xz) {
	vec3 w = terrain_biome_weights(forest_weight, frost_weight);
	vec2 uv = vec2(clamp(y / height, 0.0, 1.0), 0.5);
	vec3 albedo = textureLod(plains_gradient, uv, 0.0).rgb * w.x
			+ textureLod(forest_gradient, uv, 0.0).rgb * w.y
			+ textureLod(frost_gradient, uv, 0.0).rgb * w.z;
	albedo /= max(w.x + w.y + w.z, 0.001);
	return mix(albedo, terrain_patch_color(w), terrain_patch(xz));
}
