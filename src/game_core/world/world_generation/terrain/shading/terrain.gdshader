shader_type spatial;
// Terrain tiles (see tiles/terrain_tile_builder.gd for the vertex layout):
//   COLOR.rgb = biome weights (r = magic forest, g = frostlands), COLOR.a = land-ness
//   UV2.x = plate hue, UV2.y = height used for the colour bands. On skirt vertices that is
//   the rim's height, so a skirt showing in a crack is coloured like the edge above it.
// Ground colour (height gradients, biomes, plate tint) comes from the include, shared with
// the grass shader so grass matches the ground.

#include "terrain_color.gdshaderinc"

// hint_normal: with no texture assigned the surface stays flat (a plain white default would
// turn every normal sideways and light flat ground like a wall).
uniform sampler2D normal_map : hint_normal;

group_uniforms shore;
uniform float sea_level = 0.0;
uniform float sand_height = 1.5;     // sand from sea floor up to sea_level + this
uniform float sand_softness = 1.5;   // blend distance above that
uniform vec3 sand_color : source_color = vec3(0.76, 0.70, 0.50);
group_uniforms;

group_uniforms water;
uniform vec3 shallow_water_color : source_color = vec3(0.25, 0.62, 0.70);
uniform vec3 deep_water_color : source_color = vec3(0.04, 0.18, 0.40);
uniform float water_depth_range = 8.0;      // depth at which it reaches the deep colour
uniform float water_edge_softness = 0.3;    // blend width around the waterline
uniform float water_strength : hint_range(0.0, 1.0) = 0.9;
group_uniforms;

group_uniforms cliffs;
uniform vec3 rock_color : source_color = vec3(0.35, 0.33, 0.32);
uniform float rock_slope_min = 0.3;  // 1 - normal.y where rock starts showing
uniform float rock_slope_max = 0.55; // ...and where it's fully rock
group_uniforms;

varying float ground_y;
varying float slope;
varying float plate_hue;

void vertex() {
	ground_y = UV2.y;
	slope = 1.0 - NORMAL.y;
	plate_hue = UV2.x;
}

void fragment() {
	vec3 albedo = terrain_ground_color(ground_y, COLOR.r, COLOR.g, plate_hue);

	// Cliffs first, so sand never ends up on steep faces.
	float rock = smoothstep(rock_slope_min, rock_slope_max, slope);
	float sand = 1.0 - smoothstep(sea_level + sand_height, sea_level + sand_height + sand_softness, ground_y);
	albedo = mix(albedo, sand_color, sand * (1.0 - rock));
	albedo = mix(albedo, rock_color, rock);

	// Everything below sea level is tinted blue, darker with depth. Applied last so it covers sand and rock.
	float underwater = 1.0 - smoothstep(sea_level - water_edge_softness, sea_level + water_edge_softness, ground_y);
	float depth_t = clamp((sea_level - ground_y) / water_depth_range, 0.0, 1.0);
	vec3 water = mix(shallow_water_color, deep_water_color, depth_t);
	albedo = mix(albedo, water, underwater * water_strength);

	ALBEDO = albedo;
	// UV spans the whole world (0..1), so a normal map here would be stretched across it;
	// give it its own scale before assigning one.
	NORMAL_MAP = texture(normal_map, UV).xyz;
}
