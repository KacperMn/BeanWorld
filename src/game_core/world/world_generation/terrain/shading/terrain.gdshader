shader_type spatial;
// Terrain tiles (see tiles/terrain_tile_builder.gd for the vertex layout):
//   COLOR.rg = biome weights (r = biome 1, g = biome 2; see BiomeMap)
//   UV2.y = height used for the colour bands. On skirt vertices that is the rim's height, so
//   a skirt showing in a crack is coloured like the edge above it.
// Ground, sand and rock colours come from the biome palettes (terrain_color.gdshaderinc,
// shared with the grass and trees). On top: large colour patches, fine grain and a little
// bump, all from tiling noise in world metres.

#include "../../shading/terrain_color.gdshaderinc"
#include "../../shading/render_distance.gdshaderinc"

// The sea is the plane y = 0 (TerrainGenerator); not a setting, so the colours can't disagree
// with the land.
const float sea_level = 0.0;

group_uniforms ground_bump;
// Bump from the rgb of an as_normal_map noise texture, tiled every detail_size metres like
// the grain (terrain_color.gdshaderinc).
uniform sampler2D detail_normal : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;
uniform float bump_strength : hint_range(0.0, 2.0, 0.01) = 0.35;
// Grain and bump fade out by this distance from the camera (metres); flat colour beyond.
uniform float detail_distance = 180.0;
group_uniforms;

group_uniforms shore;
// Sand from the sea floor up to sea_level + sand_height, fading out over sand_softness above.
// Grass fades in over the same band (GrassScatter).
uniform float sand_height = 1.5;
uniform float sand_softness = 1.5;
group_uniforms;

group_uniforms water;
uniform vec3 shallow_water_color : source_color = vec3(0.25, 0.62, 0.70);
uniform vec3 deep_water_color : source_color = vec3(0.04, 0.18, 0.40);
uniform float water_depth_range = 8.0;      // depth at which it reaches the deep colour
uniform float water_edge_softness = 0.3;    // blend width around the waterline
uniform float water_strength : hint_range(0.0, 1.0) = 0.9;
group_uniforms;

group_uniforms cliffs;
uniform float rock_slope_min = 0.3;  // 1 - normal.y where rock starts showing
uniform float rock_slope_max = 0.55; // ...and where it's fully rock
group_uniforms;

varying float ground_y;
varying float slope;
varying vec3 world_pos;
varying vec3 world_normal;

void vertex() {
	ground_y = UV2.y;
	slope = 1.0 - NORMAL.y;
	// World space, like the grass (blade feet) and trees: tile meshes have their own origin.
	world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	world_normal = normalize((MODEL_MATRIX * vec4(NORMAL, 0.0)).xyz);
}

void fragment() {
	// Past the render distance (render_distance.gdshaderinc).
	if (render_distance_cut(world_pos) > dither_threshold(FRAGCOORD.xy)) {
		discard;
	}
	vec3 biome_weights = terrain_biome_weights(COLOR.r, COLOR.g);
	vec2 xz = world_pos.xz;
	vec3 albedo = terrain_ground_color(ground_y, COLOR.r, COLOR.g, xz);

	// Cliffs first, so sand never ends up on steep faces.
	float rock = smoothstep(rock_slope_min, rock_slope_max, slope);
	float sand = 1.0 - smoothstep(sea_level + sand_height, sea_level + sand_height + sand_softness, ground_y);
	albedo = mix(albedo, terrain_sand_color(biome_weights), sand * (1.0 - rock));
	albedo = mix(albedo, terrain_rock_color(biome_weights), rock);

	// Mip picked from the screen-space footprint, as texture() would. Derivatives outside the
	// branch, where every pixel takes part.
	vec2 detail_uv = xz / detail_size;
	float detail_lod = log2(max(length(dFdx(detail_uv)), length(dFdy(detail_uv))) * float(textureSize(detail_noise, 0).x));
	float detail_amount = 1.0 - smoothstep(detail_distance * 0.5, detail_distance, length(VERTEX));
	if (detail_amount > 0.0) {
		albedo *= terrain_grain(xz, detail_amount, max(detail_lod, 0.0));

		// Bump: the noise normal (tangent space, z up) laid flat on the ground in world X/Z.
		vec3 bump_normal = textureLod(detail_normal, detail_uv, max(detail_lod, 0.0)).rgb * 2.0 - 1.0;
		vec3 bumped = normalize(world_normal + vec3(bump_normal.x, 0.0, bump_normal.y) * bump_strength * detail_amount);
		NORMAL = normalize((VIEW_MATRIX * vec4(bumped, 0.0)).xyz);
	}

	// Everything below sea level is tinted blue, darker with depth. Applied last so it covers sand and rock.
	float underwater = 1.0 - smoothstep(sea_level - water_edge_softness, sea_level + water_edge_softness, ground_y);
	float depth_fraction = clamp((sea_level - ground_y) / water_depth_range, 0.0, 1.0);
	vec3 water = mix(shallow_water_color, deep_water_color, depth_fraction);
	albedo = mix(albedo, water, underwater * water_strength);

	ALBEDO = albedo;
}
