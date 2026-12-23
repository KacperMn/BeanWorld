shader_type spatial;
// Renders tree models into the billboard atlas (TreeImpostorBaker). Unshaded: the billboards
// are lit at runtime from the baked normals.
// Pass 0: albedo (leaves untinted: the billboard shader tints and shades them per tree).
// Pass 1: rg = view-space normal xy, b = leaf mask. Leaf normals are bent away from the
// crown's middle, as in tree.gdshader.
render_mode unshaded, cull_disabled;

uniform bool is_leaf = false;
uniform sampler2D albedo_texture : source_color, filter_linear_mipmap, repeat_enable;
uniform float alpha_cut = 0.5;
uniform int pass_mode = 0;
uniform vec3 crown_center_local;
uniform float spherize = 0.85;

void vertex() {
	if (is_leaf) {
		vec3 outward = normalize(VERTEX - crown_center_local + vec3(0.0, 0.001, 0.0));
		vec3 card = dot(NORMAL, outward) < 0.0 ? -NORMAL : NORMAL;
		NORMAL = normalize(mix(card, outward, spherize));
	}
}

void fragment() {
	vec4 texel = texture(albedo_texture, UV);
	if (is_leaf && texel.a < alpha_cut) {
		discard;
	}
	if (pass_mode == 0) {
		ALBEDO = texel.rgb;
	} else {
		// Godot flips NORMAL on back faces (no culling): right for bark, but spherized leaf
		// normals already point outwards on both faces.
		vec3 view_normal = normalize(is_leaf && !FRONT_FACING ? -NORMAL : NORMAL);
		ALBEDO = vec3(view_normal.xy * 0.5 + 0.5, is_leaf ? 1.0 : 0.0);
	}
}
