shader_type spatial;
// Far trees as billboards (TerrainTrees, one MultiMesh per big chunk, every model). Each tree
// is a quad standing on its foot and turned to the camera about its vertical axis; it shows
// the baked view of its model (TreeImpostorBaker) closest to the camera's direction, dithered
// with the next one. Baked normals keep it lit like the model, and the leaf mask lets the
// leaves take the tree's own leaf colour.
// Per tree (MultiMesh custom data, written by TreeScatter):
//   rgb = leaf colour (linear), a = model index * 4 + biome index (atlas row and bark tint).
// The instance basis carries the tree's turn and its frame size (TreeSpecies.Model.frame_size).
render_mode skip_vertex_transform, cull_disabled;

#include "tree_common.gdshaderinc"

// Set by TerrainTrees once the bake is done; nothing is drawn before.
uniform bool baked = false;
// rgb = albedo, a = coverage. Views around the tree in columns, one model per row.
uniform sampler2D albedo_atlas : source_color, filter_linear_mipmap;
// rg = view-space normal xy, b = leaf mask, a = coverage.
uniform sampler2D normal_atlas : source_color, filter_linear_mipmap;
// Per model (column): r = frame size / height.
uniform sampler2D row_data : filter_nearest;
uniform int frames = 8;
uniform int rows = 1;

// Billboards fade out over the last tenth of this distance.
uniform float max_distance = 6000.0;
uniform float alpha_cut : hint_range(0.0, 1.0, 0.01) = 0.5;
uniform float leaf_backlight : hint_range(0.0, 2.0, 0.01) = 0.6;

varying flat float fade;
varying flat float far_fade;
varying flat vec3 tint;
varying flat float frame_ratio;
varying flat int row;
varying flat int biome;
varying flat int frame_a;
varying flat int frame_b;
varying flat float frame_blend;
varying vec3 view_right;
varying vec3 view_up;
varying vec3 view_back;

void vertex() {
	vec3 foot = MODEL_MATRIX[3].xyz;
	float dist = distance(foot.xz, lod_center.xz);
	fade = tree_crossfade(foot);
	far_fade = 1.0 - smoothstep(max_distance * 0.9, max_distance, dist);
	int packed = int(INSTANCE_CUSTOM.a + 0.5);
	row = packed / 4;
	biome = packed % 4;
	if (!baked || fade <= 0.0 || far_fade <= 0.0) {
		// Collapse to a point so nothing is rasterised.
		VERTEX = vec3(0.0);
		view_right = vec3(0.0);
		view_up = vec3(0.0);
		view_back = vec3(0.0);
		tint = vec3(0.0);
		frame_ratio = 1.0;
		frame_a = 0;
		frame_b = 0;
		frame_blend = 0.0;
	} else {
		vec3 to_cam = CAMERA_POSITION_WORLD - foot;
		to_cam.y = 0.0;
		to_cam = length(to_cam) > 0.0001 ? normalize(to_cam) : vec3(0.0, 0.0, 1.0);
		vec3 up = vec3(0.0, 1.0, 0.0);
		vec3 right = cross(up, to_cam);
		float size = length(MODEL_MATRIX[1].xyz);
		vec3 world = foot + (right * VERTEX.x + up * VERTEX.y) * size;
		VERTEX = (VIEW_MATRIX * vec4(world, 1.0)).xyz;
		view_right = (VIEW_MATRIX * vec4(right, 0.0)).xyz;
		view_up = (VIEW_MATRIX * vec4(up, 0.0)).xyz;
		view_back = (VIEW_MATRIX * vec4(to_cam, 0.0)).xyz;
		NORMAL = view_back;

		// The camera's direction in the tree's own frame picks the baked view.
		vec3 tree_x = normalize(MODEL_MATRIX[0].xyz);
		vec3 tree_z = normalize(MODEL_MATRIX[2].xyz);
		float angle = atan(dot(to_cam, tree_x), dot(to_cam, tree_z));
		float f = fract(angle / 6.2832) * float(frames);
		frame_a = int(f) % frames;
		frame_b = (frame_a + 1) % frames;
		frame_blend = fract(f);

		tint = INSTANCE_CUSTOM.rgb;
		frame_ratio = texelFetch(row_data, ivec2(row, 0), 0).r;
	}
}

void fragment() {
	float threshold = tree_bayer4(FRAGCOORD.xy);
	if (threshold >= fade || threshold >= far_fade) {
		discard;
	}
	// Second, independent dither picks between the two nearest views.
	float pick = fract(52.9829189 * fract(dot(FRAGCOORD.xy, vec2(0.06711056, 0.00583715))));
	int frame = pick < frame_blend ? frame_b : frame_a;
	vec2 uv = (vec2(float(frame), float(row)) + clamp(UV, 0.001, 0.999)) / vec2(float(frames), float(rows));
	vec4 albedo = texture(albedo_atlas, uv);
	if (albedo.a < alpha_cut) {
		discard;
	}
	vec4 baked_normal = texture(normal_atlas, uv);
	// Mips average the coverage in, so undo it (the background is transparent black).
	vec3 color = albedo.rgb / albedo.a;
	vec3 n = vec3(baked_normal.rg / max(baked_normal.a, 0.001) * 2.0 - 1.0, 0.0);
	n.z = sqrt(max(1.0 - dot(n.xy, n.xy), 0.0));
	float leaf = clamp(baked_normal.b / max(baked_normal.a, 0.001), 0.0, 1.0);

	float shade = tree_crown_shade((1.0 - UV.y) * frame_ratio);
	ALBEDO = mix(tree_bark_color(color, biome), color * tint * shade, leaf);
	NORMAL = normalize(view_right * n.x + view_up * n.y + view_back * n.z);
	ROUGHNESS = 1.0;
	SPECULAR = 0.1;
	BACKLIGHT = ALBEDO * leaf_backlight * leaf;
}
