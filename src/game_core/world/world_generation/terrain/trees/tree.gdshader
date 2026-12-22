shader_type spatial;
// Tree models near the focus (TerrainTrees, one MultiMesh per model per cell). Bark and leaves
// use the same shader: TerrainTrees gives each surface its own copy with is_leaf, the texture
// and the model's measurements. Leaves are alpha-tested (opaque with discard), like the grass.
// Per tree (MultiMesh custom data, written by TreeScatter):
//   rgb = leaf colour (linear, picked from the biome palette), a = biome index + random 0..1.
// World-space vertices, so wind and distances are in metres whatever the model's import scale.
// Leaf normals are bent away from the crown's middle, so a crown is lit as one soft volume
// instead of card by card.
render_mode world_vertex_coords, cull_disabled;

#include "tree_common.gdshaderinc"

uniform bool is_leaf = false;
uniform sampler2D albedo_texture : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
// Set by TerrainTrees from the model (mesh space = the imported mesh's own).
uniform vec3 foot_local;
uniform vec3 crown_center_local;
uniform float height_local = 1.0;

uniform float alpha_cut : hint_range(0.0, 1.0, 0.01) = 0.5;
// How far leaf normals bend towards pointing away from the crown's middle. 0 = card normals.
uniform float spherize : hint_range(0.0, 1.0, 0.01) = 0.85;
// Light passing through the leaves, as a share of their colour (glows against the sun).
uniform float leaf_backlight : hint_range(0.0, 2.0, 0.01) = 0.6;

group_uniforms Wind;
uniform vec2 wind_direction = vec2(1.0, 0.3);
// Sway of a point 10 m above the foot, in metres. Grows with the square of the height.
uniform float wind_strength : hint_range(0.0, 2.0, 0.01) = 0.25;
uniform float wind_speed : hint_range(0.0, 5.0, 0.01) = 1.1;
// Leaf flutter, in metres.
uniform float flutter : hint_range(0.0, 0.5, 0.005) = 0.05;
uniform float flutter_speed : hint_range(0.0, 20.0, 0.1) = 6.0;
group_uniforms;

varying flat float fade;
varying flat vec3 tint;
varying flat int biome;
varying float shade;

void vertex() {
	vec3 foot = (MODEL_MATRIX * vec4(foot_local, 1.0)).xyz;
	fade = tree_crossfade(foot);
	shade = 1.0;
	biome = int(INSTANCE_CUSTOM.a);
	if (fade >= 1.0) {
		// Fully a billboard: collapse so nothing is rasterised.
		VERTEX = vec3(0.0);
		tint = vec3(0.0);
	} else {
		float h = max(VERTEX.y - foot.y, 0.0);
		if (is_leaf) {
			tint = INSTANCE_CUSTOM.rgb;
			float scale = length(MODEL_MATRIX[0].xyz);
			shade = tree_crown_shade(h / max(height_local * scale, 0.001));
			vec3 center = (MODEL_MATRIX * vec4(crown_center_local, 1.0)).xyz;
			vec3 outward = normalize(VERTEX - center + vec3(0.0, 0.001, 0.0));
			vec3 card = dot(NORMAL, outward) < 0.0 ? -NORMAL : NORMAL;
			NORMAL = normalize(mix(card, outward, spherize));
		} else {
			tint = vec3(1.0);
		}

		float phase = fract(INSTANCE_CUSTOM.a) * 6.2832;
		float t = TIME * wind_speed + phase;
		float sway = (sin(t) * 0.65 + sin(t * 0.43 + 1.7) * 0.35) * wind_strength * (h * h) / 100.0;
		vec2 dir = length(wind_direction) > 0.0 ? normalize(wind_direction) : vec2(0.0);
		VERTEX.xz += dir * sway;
		if (is_leaf) {
			float wobble = sin(TIME * flutter_speed + dot(VERTEX, vec3(1.7, 1.3, 2.1)) + phase);
			VERTEX += vec3(1.0, 0.4, 1.0) * wobble * flutter * min(h / 4.0, 1.0);
		}
	}
}

void fragment() {
	float threshold = tree_bayer4(FRAGCOORD.xy);
	if (fade > 0.0 && threshold < fade) {
		discard;
	}
	// Keeps the view to the player clear (shading/camera_clearance.gdshaderinc).
	if (camera_clearance((INV_VIEW_MATRIX * vec4(VERTEX, 1.0)).xyz, CAMERA_POSITION_WORLD, PROJECTION_MATRIX) > threshold) {
		discard;
	}
	vec4 tex = texture(albedo_texture, UV);
	if (is_leaf && tex.a < alpha_cut) {
		discard;
	}
	ALBEDO = is_leaf ? tex.rgb * tint * shade : tree_bark_color(tex.rgb, biome);
	ROUGHNESS = 1.0;
	SPECULAR = 0.1;
	if (is_leaf) {
		// Godot flips NORMAL on back faces (no culling); spherized normals already point
		// outwards on both faces, so undo that.
		if (!FRONT_FACING) {
			NORMAL = -NORMAL;
		}
		BACKLIGHT = ALBEDO * leaf_backlight;
	}
}
