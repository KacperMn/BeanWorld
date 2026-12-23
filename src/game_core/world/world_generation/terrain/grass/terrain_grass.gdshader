shader_type spatial;
// Opaque with discard (alpha-tested), not alpha-blended: blended grass goes through the
// transparent pipeline (extra depth pass, blending, full overdraw), which is very costly.
// specular_disabled: grass shows no highlights anyway, and it saves per-pixel light work.
render_mode specular_disabled;
// Grass blades coloured like the ground they stand on. Based on BinbunGrass's grass shader
// (shape atlas, wind, dithered alpha); its palette lookup is replaced by the terrain's colour.
// Per blade (MultiMesh custom data, written by GrassScatter):
//   r, g = biome weights (as the terrain's vertex colour, see BiomeMap), b = unused,
//   a = rank 0..1 (random order), used to thin blades out with distance.
// The palette colours come from terrain_globals.gdshaderinc; the ground patches are copied
// over from the terrain material (WorldShading.copy_color_uniforms()), so blades follow them.
// Uniforms marked "set by TerrainGrass" come from GrassScatter; values saved here are unused.
// Lit with Godot's default model and an upward normal, like flat ground, so roots blend in.

#include "../../shading/terrain_color.gdshaderinc"
#include "../shading/camera_clearance.gdshaderinc"
// Blades shrink away over the detail fade, so the edge of the grass doesn't show as a line.
#include "../../shading/scatter_detail.gdshaderinc"

uniform bool billboard = true;

// Set by TerrainGrass: distance thinning. Must match GrassScatter.density_at():
// full density up to full_density_radius, then (dist / full_density_radius) ^ density_exponent,
// which falls by GrassScatter.density_falloff per doubling of the distance, never below
// far_density. TerrainGrass draws only the blades kept here, so thinned blades cost nothing.
// The rest grow wider, up to far_widen at far_density.
uniform float full_density_radius = 16.0;
uniform float density_exponent = -1.0;
uniform float far_density = 0.05;
uniform float far_widen = 0.6;

uniform sampler2D shape_texture;
uniform sampler2D shape_atlas;
uniform bool use_atlas = true;

group_uniforms Colors;
// Colour at the root (1 = exactly the ground) and at the tip.
uniform float root_brightness : hint_range(0.0, 2.0, 0.01) = 0.9;
uniform float tip_brightness : hint_range(0.0, 2.0, 0.01) = 1.25;
// Per-blade brightness spread (0.15 = +-15%).
uniform float blade_variation : hint_range(0.0, 1.0, 0.01) = 0.15;

group_uniforms Wind;
// The blades bend in the shared wind (terrain_globals.gdshaderinc), in gusts from this pattern.
uniform sampler2D wind_texture;
// How far a blade's tip bends per metre of the shared wind strength (which is the trees' sway
// 10 m up), times the gust.
uniform float wind_bend : hint_range(0.0, 4.0, 0.01) = 1.4;
// The gust pattern spans 1 / GUST_SCALE metres and travels GUST_TRAVEL m/s per unit of wind speed.
const float GUST_SCALE = 0.03;
const float GUST_TRAVEL = 0.43;

group_uniforms Transparency;
uniform float alpha_cut_start : hint_range(0.0, 1.0, 0.05) = 0.4;
uniform float alpha_cut_end : hint_range(0.0, 1.0, 0.05) = 0.6;
// Dithered edges look softer; off gives a hard cut.
uniform bool dithered_edges = true;

// Constant per blade, so flat: no per-pixel interpolation.
varying flat vec3 ground;
varying flat vec2 atlas_offset;

// Pseudo-random 0..1 from a 2D position (Dave Hoskins' hash12).
float hash12(vec2 p) {
	vec3 p3 = fract(vec3(p.xyx) * 0.1031);
	p3 += dot(p3, p3.yzx + 33.33);
	return fract((p3.x + p3.y) * p3.z);
}

void vertex() {
	NORMAL = vec3(0.0, 1.0, 0.0);
	vec4 blade = INSTANCE_CUSTOM;
	vec3 foot = MODEL_MATRIX[3].xyz;
	float dist = distance(foot.xz, terrain_focus.xz);
	float density = dist <= full_density_radius ? 1.0
			: max(far_density, pow(dist / full_density_radius, density_exponent));
	float fade = 1.0 - scatter_detail_cut(foot);

	if (blade.a >= density || fade <= 0.0) {
		// Thinned out or past the edge: collapse to a point so nothing is rasterised.
		VERTEX = vec3(0.0);
		ground = vec3(0.0);
		atlas_offset = vec2(0.0);
	} else {
		// Ground colour at the blade's foot (the instance origin, in the terrain's space).
		// Fine grain from a blurred mip: a blade covers more ground than a pixel of it.
		vec3 color = terrain_ground_color(foot.y, blade.r, blade.g, foot.xz) * terrain_grain(foot.xz, 1.0, 3.0);
		ground = color * (1.0 + (hash12(foot.xz) * 2.0 - 1.0) * blade_variation);

		int atlas_tile = INSTANCE_ID % 4;
		atlas_offset = vec2(float(atlas_tile % 2), float(atlas_tile / 2)) * 0.5;

		VERTEX.x *= 1.0 + far_widen * (1.0 - density) / max(1.0 - far_density, 0.001);
		VERTEX *= fade;

		// One wind sample per blade (at its foot), so the blade bends as a whole.
		// Gusts (wind_texture) travel downwind at GUST_TRAVEL times the shared wind speed.
		vec3 wind = vec3(0.0);
		if (terrain_wind_strength > 0.0) {
			vec2 travelled = terrain_wind_direction * terrain_wind_speed * GUST_TRAVEL * TIME;
			float gust = textureLod(wind_texture, (foot.xz - travelled) * GUST_SCALE, 0.0).r;
			vec2 bend = terrain_wind_direction * gust * terrain_wind_strength * wind_bend;
			wind = vec3(bend.x, 0.0, bend.y) * pow(1.0 - UV.y, 2.0);
		}

		if (billboard) {
			// Camera-facing, keeping the instance's scale.
			mat4 billboard_matrix = mat4(
					MAIN_CAM_INV_VIEW_MATRIX[0] * length(MODEL_MATRIX[0].xyz),
					MAIN_CAM_INV_VIEW_MATRIX[1] * length(MODEL_MATRIX[1].xyz),
					MAIN_CAM_INV_VIEW_MATRIX[2] * length(MODEL_MATRIX[2].xyz),
					MODEL_MATRIX[3]);
			MODELVIEW_MATRIX = VIEW_MATRIX * billboard_matrix;
			VERTEX += (VIEW_MATRIX * vec4(wind, 0.0)).xyz;
		} else {
			VERTEX += wind;
		}
	}
}

void fragment() {
	vec3 world_position = (INV_VIEW_MATRIX * vec4(VERTEX, 1.0)).xyz;
	float threshold = dither_threshold(FRAGCOORD.xy);
	if (camera_clearance(world_position, CAMERA_POSITION_WORLD, PROJECTION_MATRIX) > threshold) {
		discard;
	}
	float shape = use_atlas ? texture(shape_atlas, UV * 0.5 + atlas_offset).r : texture(shape_texture, UV).r;
	float alpha = clamp((shape - alpha_cut_start) / (alpha_cut_end - alpha_cut_start), 0.0, 1.0);
	if (alpha < (dithered_edges ? threshold : 0.1)) {
		discard;
	}
	ALBEDO = ground * mix(tip_brightness, root_brightness, UV.y);
}
