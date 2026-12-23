// Render distance (VideoSettings.render_distance): nothing is drawn farther than
// terrain_render_radius from the focus (in the XZ plane), with a dithered fade over the last
// terrain_render_fade metres. Terrain loads whole chunks, and coarse tiles at the edge reach
// well past the radius; this gives the loaded world a clean round edge. Both are global
// uniforms (terrain_globals.gdshaderinc), set by GeneratedWorld.

#include "terrain_globals.gdshaderinc"
#include "dither.gdshaderinc"

// 0 = drawn, 1 = beyond the edge, for a point at `world` (world space).
float render_distance_cut(vec3 world) {
	if (terrain_render_radius <= 0.0) {
		return 0.0;
	}
	float dist = distance(world.xz, terrain_focus.xz);
	return smoothstep(terrain_render_radius - max(terrain_render_fade, 0.001), terrain_render_radius, dist);
}
