shader_type spatial;

// Pushed in from terrain.gd: the tallest possible point above sea level (y = 0).
// Gradient position 0 = waterline, 1 = highest possible peak. Anything underwater clamps to 0.
uniform float height = 32.0;

group_uniforms height_gradients;
uniform sampler2D color_gradient : source_color;  // default / temperate plains
uniform sampler2D forest_gradient : source_color; // magic forest (vertex COLOR.r)
uniform sampler2D frost_gradient : source_color;  // frostlands (vertex COLOR.g)
group_uniforms;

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

group_uniforms plates;
// Tectonic plates (they mark the biome areas). UV2.x = plate hue.
uniform float plate_tint : hint_range(0.0, 1.0) = 0.35;
uniform float plate_saturation : hint_range(0.0, 1.0) = 0.6;
group_uniforms;

varying float local_y;
varying float slope;
varying float plate_hue;

void vertex() {
	local_y = VERTEX.y;
	slope = 1.0 - NORMAL.y;
	plate_hue = UV2.x;
}

vec3 hue_to_rgb(float h) {
	vec3 k = abs(fract(h + vec3(0.0, 2.0 / 3.0, 1.0 / 3.0)) * 6.0 - 3.0) - 1.0;
	return clamp(k, 0.0, 1.0);
}

void fragment() {
	float gradient_uv = clamp(local_y / height, 0.0, 1.0);
	vec3 base = texture(color_gradient, vec2(gradient_uv)).rgb;
	vec3 forest = texture(forest_gradient, vec2(gradient_uv)).rgb;
	vec3 frost = texture(frost_gradient, vec2(gradient_uv)).rgb;

	// Biome weights come from the mesh's vertex colour (see terrain.gd).
	// COLOR.a = land profile (0 sea floor .. 1 inland), unused here but available.
	vec3 albedo = base;
	albedo = mix(albedo, forest, COLOR.r);
	albedo = mix(albedo, frost, COLOR.g);

	// Plates: tint the gradient with each plate's hue (brightness kept).
	vec3 plate_color = mix(vec3(1.0), hue_to_rgb(plate_hue), plate_saturation);
	float luma = dot(albedo, vec3(0.299, 0.587, 0.114));
	vec3 tinted = plate_color * luma / max(dot(plate_color, vec3(0.299, 0.587, 0.114)), 0.001);
	albedo = mix(albedo, tinted, plate_tint);

	// Cliffs first, so sand never ends up on steep faces.
	float rock = smoothstep(rock_slope_min, rock_slope_max, slope);
	float sand = 1.0 - smoothstep(sea_level + sand_height, sea_level + sand_height + sand_softness, local_y);
	albedo = mix(albedo, sand_color, sand * (1.0 - rock));
	albedo = mix(albedo, rock_color, rock);

	// Everything below sea level is tinted blue, darker with depth. Applied last so it covers sand and rock.
	float underwater = 1.0 - smoothstep(sea_level - water_edge_softness, sea_level + water_edge_softness, local_y);
	float depth_t = clamp((sea_level - local_y) / water_depth_range, 0.0, 1.0);
	vec3 water = mix(shallow_water_color, deep_water_color, depth_t);
	albedo = mix(albedo, water, underwater * water_strength);

	ALBEDO = albedo;
	NORMAL_MAP = texture(normal_map, UV).xyz;
}