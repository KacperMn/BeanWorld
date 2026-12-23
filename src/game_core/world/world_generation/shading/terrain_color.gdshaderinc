// Ground colour shared by the terrain, grass and tree shaders, so they all follow the biome
// palettes (from terrain_globals.gdshaderinc). The patch and grain settings below are authored
// on the terrain material; TerrainGrass and TreeLayer copy them from there
// (WorldShading.copy_color_uniforms()), so values saved on their own materials are unused.

#include "terrain_globals.gdshaderinc"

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
	vec2 detail_uv = xz / detail_size;
	float fine = textureLod(detail_noise, detail_uv, lod).r;
	float coarse = textureLod(detail_noise, detail_uv / grain_coarse_scale + vec2(0.37, 0.71), 0.0).r;
	return 1.0 + ((fine + coarse) - 1.0) * grain_strength * amount;
}

vec3 terrain_patch_color(vec3 biome_weights) {
	return terrain_blended_color(biome_weights, TERRAIN_PATCH);
}
vec3 terrain_rock_color(vec3 biome_weights) {
	return terrain_blended_color(biome_weights, TERRAIN_ROCK);
}
vec3 terrain_sand_color(vec3 biome_weights) {
	return terrain_blended_color(biome_weights, TERRAIN_SAND);
}

// Share of the patch colour at `xz` (world space, metres), 0..1.
float terrain_patch(vec2 xz) {
	float patch_noise = textureLod(ground_noise, xz / patch_size, 0.0).r;
	return smoothstep(patch_start, patch_end, patch_noise) * patch_strength;
}

// Height gradient and patches, blended by biome, at `xz` (world space). Excludes sand, rock
// and water. Works in vertex() too.
vec3 terrain_ground_color(float height, float biome1_weight, float biome2_weight, vec2 xz) {
	vec3 biome_weights = terrain_biome_weights(biome1_weight, biome2_weight);
	float position = clamp(height / terrain_peak_height, 0.0, 1.0);
	vec3 albedo = terrain_gradient_color(0, position) * biome_weights.x
			+ terrain_gradient_color(1, position) * biome_weights.y
			+ terrain_gradient_color(2, position) * biome_weights.z;
	albedo /= max(biome_weights.x + biome_weights.y + biome_weights.z, 0.001);
	return mix(albedo, terrain_patch_color(biome_weights), terrain_patch(xz));
}
