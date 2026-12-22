// Keeps the view clear of grass and trees: pixels very close to the camera, and pixels inside a
// cone from the camera to the player, are dithered away. Only perspective passes (the game
// camera) are affected: the sun's shadow passes are orthographic, so shadows stay whole.
// Terrain sets clearance_target every frame (see Terrain.clearance_target); until then nothing
// is hidden. Use in fragment(): camera_clearance(world position, CAMERA_POSITION_WORLD,
// PROJECTION_MATRIX).

group_uniforms camera_clearance;
// Set by Terrain: the point to keep in view (world space), and whether to use it.
uniform bool clearance_enabled = false;
uniform vec3 clearance_target;
// Everything within this distance of the camera is hidden (metres)...
uniform float clearance_near : hint_range(0.0, 5.0, 0.05) = 1.2;
// ...and everything within this distance of the line from the camera to the target, at the
// target's distance. The cone narrows towards the camera.
uniform float clearance_radius : hint_range(0.0, 5.0, 0.05) = 1.0;
// Share of each edge over which pixels fade out, dithered.
uniform float clearance_softness : hint_range(0.01, 1.0, 0.01) = 0.5;
group_uniforms;

// 0 = drawn, 1 = hidden, for a pixel at `world` (world space) seen from `camera_world` with
// `projection` (orthographic = a directional shadow pass: never hidden).
float camera_clearance(vec3 world, vec3 camera_world, mat4 projection) {
	if (!clearance_enabled || projection[3][3] > 0.5) {
		return 0.0;
	}
	vec3 rel = world - camera_world;
	float near = 1.0 - smoothstep(clearance_near * (1.0 - clearance_softness), clearance_near, length(rel));

	vec3 axis = clearance_target - camera_world;
	float len2 = dot(axis, axis);
	float cone = 0.0;
	if (len2 > 0.0001) {
		float t = dot(rel, axis) / len2; // 0 at the camera, 1 at the target
		if (t > 0.0 && t < 1.0) {
			float radius = max(clearance_radius * t, 0.001);
			float r = length(rel - axis * t);
			// Fades back in just before the target, so the ground at the player's feet stays.
			cone = (1.0 - smoothstep(radius * (1.0 - clearance_softness), radius, r))
					* (1.0 - smoothstep(0.85, 1.0, t));
		}
	}
	return max(near, cone);
}
