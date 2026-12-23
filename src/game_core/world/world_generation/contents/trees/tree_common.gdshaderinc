// Shared by the tree model and billboard shaders, so a tree looks the same in both and the
// crossfade between them is seamless.

#include "../../shading/terrain_color.gdshaderinc"
#include "../../shading/render_distance.gdshaderinc"
// Models near the focus, billboards beyond, crossfading over the detail fade.
#include "../../shading/scatter_detail.gdshaderinc"

group_uniforms Crown;
// Leaf brightness at the bottom and at the top of the tree: crowns read as one lit volume,
// darker underneath. TreeLayer copies these from the model material to the billboards.
uniform float crown_bottom : hint_range(0.0, 2.0, 0.01) = 0.5;
uniform float crown_top : hint_range(0.0, 2.0, 0.01) = 1.2;
group_uniforms;

group_uniforms Bark;
// Bark colour: the trunk texture tinted, brightened and (below 1) desaturated, then tinted
// by the tree's biome palette (its bark tint, from terrain_globals.gdshaderinc).
uniform vec3 bark_tint : source_color = vec3(1.0);
uniform float bark_brightness : hint_range(0.0, 2.0, 0.01) = 1.0;
uniform float bark_saturation : hint_range(0.0, 2.0, 0.01) = 1.0;
group_uniforms;

vec3 tree_bark_color(vec3 albedo, int biome) {
	float luma = dot(albedo, vec3(0.299, 0.587, 0.114));
	return mix(vec3(luma), albedo, bark_saturation) * bark_tint * bark_brightness * terrain_palette_color(clamp(biome, 0, TERRAIN_BIOMES - 1), TERRAIN_BARK);
}

// Leaf brightness at `height01` (0 = foot, 1 = top of the tree).
float tree_crown_shade(float height01) {
	return mix(crown_bottom, crown_top, smoothstep(0.2, 1.0, height01));
}

float tree_hash(vec2 p) {
	vec3 p3 = fract(vec3(p.xyx) * 0.1031);
	p3 += dot(p3, p3.yzx + 33.33);
	return fract((p3.x + p3.y) * p3.z);
}

// 0 = model, 1 = billboard, at `foot` (world space). The model draws where the dither
// threshold (dither.gdshaderinc) is at or above this, the billboard where it is below, so
// together they cover every pixel once.
float tree_crossfade(vec3 foot) {
	return scatter_detail_cut(foot);
}
