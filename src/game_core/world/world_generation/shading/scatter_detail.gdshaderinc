// How far grass blades and tree models are drawn in full detail (VideoSettings' grass and tree
// detail distance and fade): full detail up to scatter_detail_distance - scatter_detail_fade from the
// focus, faded out by scatter_detail_distance. Grass blades shrink away over the fade; tree
// models crossfade into their billboards. Set by TerrainGrass and TreeLayer on their private
// material copies, so values saved on a material are unused.
#ifndef SCATTER_DETAIL
#define SCATTER_DETAIL

#include "terrain_globals.gdshaderinc"

uniform float scatter_detail_distance = 180.0;
uniform float scatter_detail_fade = 30.0;

// 0 = full detail, 1 = past the detail distance, for a point at `world` (world space).
float scatter_detail_cut(vec3 world) {
	float dist = distance(world.xz, terrain_focus.xz);
	return smoothstep(scatter_detail_distance - max(scatter_detail_fade, 0.001), scatter_detail_distance, dist);
}

#endif
