// Keeps the view clear of grass: pixels very close to the camera, and pixels inside a cone
// from the camera to the player, are dithered away. Only perspective passes (the game camera)
// are affected. Every uniform is set by GeneratedWorld (camera clearance group, see
// GeneratedWorld.clearance_target) every frame; until then nothing is hidden.
// Use in fragment(): camera_clearance(world position, CAMERA_POSITION_WORLD, PROJECTION_MATRIX).

#include "../../shading/dither.gdshaderinc"

// Share of each edge over which pixels fade out, dithered.
const float CLEARANCE_SOFTNESS = 0.65;

group_uniforms camera_clearance;
uniform bool clearance_enabled = false;
// The point to keep in view, world space.
uniform vec3 clearance_target;
// Radius of the cone at the target; it narrows towards the camera (metres).
uniform float clearance_radius = 5.0;
// Everything within this distance of the camera is hidden (metres).
uniform float clearance_near = 5.0;
group_uniforms;

// 0 = drawn, 1 = hidden, for a pixel at `world` (world space) seen from `camera_world` with
// `projection` (orthographic = a directional shadow pass: never hidden).
float camera_clearance(vec3 world, vec3 camera_world, mat4 projection) {
	if (!clearance_enabled || projection[3][3] > 0.5) {
		return 0.0;
	}
	vec3 camera_to_pixel = world - camera_world;
	float near_hidden = 1.0 - smoothstep(clearance_near * (1.0 - CLEARANCE_SOFTNESS), clearance_near,
			length(camera_to_pixel));

	vec3 axis = clearance_target - camera_world;
	float axis_length_sq = dot(axis, axis);
	float cone_hidden = 0.0;
	if (axis_length_sq > 0.0001) {
		float along_axis = dot(camera_to_pixel, axis) / axis_length_sq; // 0 at the camera, 1 at the target
		if (along_axis > 0.0 && along_axis < 1.0) {
			float cone_radius = max(clearance_radius * along_axis, 0.001);
			float from_axis = length(camera_to_pixel - axis * along_axis);
			// Fades back in just before the target, so the ground at the player's feet stays.
			cone_hidden = (1.0 - smoothstep(cone_radius * (1.0 - CLEARANCE_SOFTNESS), cone_radius, from_axis))
					* (1.0 - smoothstep(0.85, 1.0, along_axis));
		}
	}
	return max(near_hidden, cone_hidden);
}
