// World-wide values that every terrain, grass and tree shader reads, set by GeneratedWorld through
// WorldShading (global shader uniforms: declared in Project Settings > Shader Globals, set
// once for every material instead of per material). Included by the other includes; the guard
// keeps a shader that includes several of them from declaring these twice.
#ifndef TERRAIN_GLOBALS
#define TERRAIN_GLOBALS

// The focus (GeneratedWorld.focus) in world space: the centre of the render distance, the tree
// crossfade and the grass. Distances are measured from it, not the camera, so shadow passes
// cut exactly like the main pass.
global uniform vec3 terrain_focus;
// VideoSettings.render_distance in metres (0 = no limit), and the dithered edge before it.
global uniform float terrain_render_radius;
global uniform float terrain_render_fade;
// The wind (GeneratedWorld wind settings): direction in the XZ plane (unit length), strength (tree
// sway 10 m above the foot, in metres) and speed (sway rate; grass gusts travel with it).
global uniform vec2 terrain_wind_direction;
global uniform float terrain_wind_strength;
global uniform float terrain_wind_speed;
// The tallest point the terrain can reach above sea level (y = 0): the top of the gradients.
global uniform float terrain_peak_height;
// Every biome's palette (Biome.palette), packed by WorldShading.set_biome_palettes():
// rows 0..TERRAIN_BIOMES-1 = ground gradient per biome index (waterline to peak), then one row
// with TERRAIN_PALETTE_COLORS texels per biome: patch, rock, sand, bark tint. Linear colours.
global uniform sampler2D terrain_biome_palette;

const int TERRAIN_BIOMES = 3; // BiomeMap.MAX_BIOMES
const int TERRAIN_GRADIENT_WIDTH = 256; // WorldShading.GRADIENT_WIDTH
const int TERRAIN_PALETTE_COLORS = 4; // WorldShading.PALETTE_COLORS
const int TERRAIN_PATCH = 0;
const int TERRAIN_ROCK = 1;
const int TERRAIN_SAND = 2;
const int TERRAIN_BARK = 3;

// Per-biome weights (biome 0, 1, 2) from the terrain's vertex colour weights (r = biome 1,
// g = biome 2; biome 0 gets the rest). See BiomeMap.
vec3 terrain_biome_weights(float biome1_weight, float biome2_weight) {
	return vec3(max(1.0 - biome1_weight - biome2_weight, 0.0), biome1_weight, biome2_weight);
}

// Colour `kind` (TERRAIN_PATCH...) of biome `biome`'s palette.
vec3 terrain_palette_color(int biome, int kind) {
	return texelFetch(terrain_biome_palette, ivec2(biome * TERRAIN_PALETTE_COLORS + kind, TERRAIN_BIOMES), 0).rgb;
}

// Colour `kind` blended by `biome_weights`.
vec3 terrain_blended_color(vec3 biome_weights, int kind) {
	vec3 w = biome_weights;
	return (terrain_palette_color(0, kind) * w.x + terrain_palette_color(1, kind) * w.y
			+ terrain_palette_color(2, kind) * w.z) / max(w.x + w.y + w.z, 0.001);
}

// Biome `biome`'s ground gradient at `position` (0 = waterline, 1 = peak), filtered linearly
// between texel centres like a 1D texture.
vec3 terrain_gradient_color(int biome, float position) {
	float texel = clamp(position * float(TERRAIN_GRADIENT_WIDTH) - 0.5, 0.0, float(TERRAIN_GRADIENT_WIDTH - 1));
	int left = int(floor(texel));
	int right = min(left + 1, TERRAIN_GRADIENT_WIDTH - 1);
	return mix(texelFetch(terrain_biome_palette, ivec2(left, biome), 0).rgb,
			texelFetch(terrain_biome_palette, ivec2(right, biome), 0).rgb, texel - float(left));
}

#endif
