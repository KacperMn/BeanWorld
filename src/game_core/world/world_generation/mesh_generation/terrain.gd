@tool
extends MeshInstance3D

const size := 1024.0

## Independent random streams, all derived from world_seed.
## Append new ones at the end so existing worlds don't change.
enum Stream {BASE, SHORE, EDGE, DETAIL, FOCUS}

var _dirty := false
var _focus_positions := PackedVector2Array()
var _focus_radii := PackedFloat32Array()
var _collision_shape: CollisionShape3D

@export_tool_button("Rebuild") var rebuild_button := update_mesh
@export_tool_button("Roll new seed") var roll_button := roll_new_seed

@export_group("Seed")
## Single source of all randomness: every noise and the focus placement derive from this.
## Same seed + changed parameters = same world shape, rebuilt with the new parameters.
## Note: the seed fields on the noise resources below are overridden by this.
@export var world_seed := 0:
	set(v):
		world_seed = v
		queue_rebuild()

@export_range(4, 256, 4) var resolution := 32:
	set(new_resolution):
		resolution = new_resolution
		queue_rebuild()

## Builds a heightfield collider at runtime (never in the editor, never saved into the scene).
@export var generate_collision := true

@export_group("Base terrain")
@export var noise: FastNoiseLite:
	set(new_noise):
		noise = _watch(noise, new_noise)
		queue_rebuild()

## Minimum height of the plains above the water plane (y = 0).
@export var land_base := 2.0:
	set(v):
		land_base = v
		queue_rebuild()

## How far the base hills can rise above land_base.
@export_range(4.0, 128.0, 4.0) var height := 24.0:
	set(new_height):
		height = new_height
		queue_rebuild()

@export_group("Island")
## Coastline radii as a fraction of half the mesh size (x, z). Keep < 1 so
## there is always a water border before the mesh edge.
@export var island_radii := Vector2(0.7, 0.55):
	set(v):
		island_radii = v
		queue_rebuild()

## Width of the shore transition, in the same normalised units (0.1 = tight, 0.4 = very gradual).
@export_range(0.05, 0.5, 0.01) var shore_width := 0.22:
	set(v):
		shore_width = v
		queue_rebuild()

## How far the noise can push the coastline in/out.
@export_range(0.0, 0.5, 0.01) var shore_irregularity := 0.18:
	set(v):
		shore_irregularity = v
		queue_rebuild()

## Noise used for the coastline shape and for beach-vs-cliff variation.
@export var shore_noise: FastNoiseLite:
	set(new_noise):
		shore_noise = _watch(shore_noise, new_noise)
		queue_rebuild()

## Height of the sea floor in the water border (should be below your water plane).
@export var sea_floor_depth := -8.0:
	set(v):
		sea_floor_depth = v
		queue_rebuild()

@export_group("Biomes")
## Order matters: foci are spread evenly around the island in array order.
@export var foci: Array[MagicFocus] = []:
	set(new_foci):
		for f in foci:
			if f and f.changed.is_connected(queue_rebuild):
				f.changed.disconnect(queue_rebuild)
		foci = new_foci
		for f in foci:
			if f and not f.changed.is_connected(queue_rebuild):
				f.changed.connect(queue_rebuild)
		queue_rebuild()

## How far from the island centre to the coast the foci sit (0 = centre, 1 = coast).
@export_range(0.0, 0.9, 0.05) var focus_placement := 0.5:
	set(v):
		focus_placement = v
		queue_rebuild()

## Random wobble on angle and distance, so they aren't perfectly opposite.
@export_range(0.0, 1.0, 0.05) var focus_jitter := 0.3:
	set(v):
		focus_jitter = v
		queue_rebuild()

## Minimum neutral gap between neighbouring biomes, as a fraction of the space between their foci.
## MagicFocus.radius is treated as a maximum and shrunk when needed to respect this.
@export_range(0.0, 0.6, 0.05) var biome_gap := 0.2:
	set(v):
		biome_gap = v
		queue_rebuild()

## Noise used to make biome borders wobbly instead of perfect circles.
@export var biome_edge_noise: FastNoiseLite:
	set(new_noise):
		biome_edge_noise = _watch(biome_edge_noise, new_noise)
		queue_rebuild()

## Noise used for the per-biome terrain character (hills, ridges).
@export var detail_noise: FastNoiseLite:
	set(new_noise):
		detail_noise = _watch(detail_noise, new_noise)
		queue_rebuild()

@export_range(0.0, 1.0, 0.05) var edge_roughness := 0.35:
	set(v):
		edge_roughness = v
		queue_rebuild()

## Extra height of the magic forest's rolling hills (on top of the plains).
@export var forest_hill_height := 6.0:
	set(v):
		forest_hill_height = v
		queue_rebuild()

## Extra height of the frostlands' ridges (on top of the plains).
@export var frost_ridge_height := 12.0:
	set(v):
		frost_ridge_height = v
		queue_rebuild()

func _watch(old: Resource, new: Resource) -> Resource:
	if old and old.changed.is_connected(queue_rebuild):
		old.changed.disconnect(queue_rebuild)
	if new and not new.changed.is_connected(queue_rebuild):
		new.changed.connect(queue_rebuild)
	return new


# --- Seeding ------------------------------------------------------------------

## Picks a new random world seed and rebuilds immediately.
func roll_new_seed() -> void:
	world_seed = randi()
	update_mesh()


## Deterministic sub-seed for one random stream, derived from world_seed.
func _sub_seed(stream: Stream) -> int:
	var rng := RandomNumberGenerator.new()
	rng.seed = world_seed
	var value := 0
	for i in int(stream) + 1:
		value = rng.randi()
	return value & 0x7fffffff


func _seed_noise(n: FastNoiseLite, new_seed: int) -> void:
	# Only assign on change, so we don't emit `changed` (and re-dirty) needlessly.
	if n and n.seed != new_seed:
		n.seed = new_seed


func _apply_seed() -> void:
	_seed_noise(noise, _sub_seed(Stream.BASE))
	_seed_noise(shore_noise, _sub_seed(Stream.SHORE))
	_seed_noise(biome_edge_noise, _sub_seed(Stream.EDGE))
	_seed_noise(detail_noise, _sub_seed(Stream.DETAIL))


# --- Island shape -----------------------------------------------------------

## 0 = open sea, 1 = fully inland. Shapes the beach / cliff profile.
func get_land_profile(x: float, z: float) -> float:
	var p := Vector2(x, z) / (size * 0.5)
	var d := (p / island_radii).length()
	if shore_noise:
		d += shore_noise.get_noise_2d(x, z) * shore_irregularity
	var t := clampf((1.0 - d) / shore_width, 0.0, 1.0)

	var beach := smoothstep(0.0, 1.0, t) # slow, gentle rise
	var cliff := 1.0 - pow(1.0 - t, 4.0) # abrupt rise, then plateau
	var cliffiness := 0.0
	if shore_noise:
		# Sample somewhere else in the noise so it's decorrelated from the outline.
		cliffiness = clampf(shore_noise.get_noise_2d(x + 1000.0, z - 1000.0) * 0.5 + 0.5, 0.0, 1.0)
		cliffiness = smoothstep(0.35, 0.65, cliffiness)
	return lerpf(beach, cliff, cliffiness)


# --- Biomes -----------------------------------------------------------------

func _place_foci() -> void:
	var n := foci.size()
	_focus_positions.resize(n)
	_focus_radii.resize(n)
	if n == 0:
		return

	var rng := RandomNumberGenerator.new()
	rng.seed = _sub_seed(Stream.FOCUS)
	var start_angle := rng.randf() * TAU
	var half := size * 0.5
	for i in n:
		# Even spacing around the island; jitter up to ~0.6 rad and ~0.2 of the distance.
		var angle := start_angle + TAU * i / n + rng.randf_range(-1.0, 1.0) * focus_jitter * 0.6
		var dist := focus_placement + rng.randf_range(-1.0, 1.0) * focus_jitter * 0.2
		dist = clampf(dist, 0.0, 0.95)
		# Follows the elliptical island, so foci stay inland on both axes.
		_focus_positions[i] = Vector2(cos(angle) * island_radii.x, sin(angle) * island_radii.y) * half * dist

	# Cap each radius so neighbouring biomes can't touch, leaving a neutral gap.
	for i in n:
		var focus := foci[i]
		if focus == null:
			_focus_radii[i] = 0.0
			continue
		var r := focus.radius
		if n > 1:
			var nearest := INF
			for j in n:
				if j != i:
					nearest = minf(nearest, _focus_positions[i].distance_to(_focus_positions[j]))
			# Each biome gets at most half the distance, minus the margin and the edge wobble.
			r = minf(r, nearest * 0.5 * (1.0 - biome_gap) / (1.0 + edge_roughness))
		_focus_radii[i] = r


## Local XZ positions of the foci, for gameplay use.
## Use to_global(Vector3(p.x, 0, p.y)) to get world space.
func get_focus_positions() -> PackedVector2Array:
	_place_foci()
	return _focus_positions


## Returns biome weights packed in a Color: r = magic forest, g = frostlands, b = spare.
func get_biome_weights(x: float, z: float) -> Color:
	var w := PackedFloat32Array([0.0, 0.0, 0.0])
	var warp := 0.0
	if biome_edge_noise:
		warp = biome_edge_noise.get_noise_2d(x, z)
	var p := Vector2(x, z)
	for i in mini(foci.size(), _focus_positions.size()):
		var focus := foci[i]
		var r := _focus_radii[i]
		if focus == null or r <= 0.0:
			continue
		var d: float = p.distance_to(_focus_positions[i]) + warp * r * edge_roughness
		var influence := 1.0 - smoothstep(r * focus.core, r, d)
		var idx := int(focus.biome)
		w[idx] = maxf(w[idx], influence * focus.strength)
	var total := w[0] + w[1] + w[2]
	if total > 1.0:
		for i in 3:
			w[i] /= total
	return Color(w[0], w[1], w[2], 1.0)


## Biomes only ever add height, so they never dig below the plains.
func _biome_height(x: float, z: float, w: Color) -> float:
	if detail_noise == null:
		return 0.0
	var n := detail_noise.get_noise_2d(x, z)
	var h := 0.0
	h += w.r * (n * 0.5 + 0.5) * forest_hill_height # rolling hills
	h += w.g * pow(1.0 - absf(n), 2.0) * frost_ridge_height # ridged / jagged
	return h


# --- Height / normals --------------------------------------------------------

func get_height(x: float, z: float) -> float:
	var land := land_base
	if noise:
		land += (noise.get_noise_2d(x, z) * 0.5 + 0.5) * height
	land += _biome_height(x, z, get_biome_weights(x, z))
	return lerpf(sea_floor_depth, land, get_land_profile(x, z))


func get_normal(x: float, z: float) -> Vector3:
	var epsilon := size / resolution
	var normal := Vector3(
		- (get_height(x + epsilon, z) - get_height(x - epsilon, z)) / (2.0 * epsilon),
		1.0,
		- (get_height(x, z + epsilon) - get_height(x, z - epsilon)) / (2.0 * epsilon),
	)
	return normal.normalized()


func update_mesh() -> void:
	# Seed first: assigning noise seeds can emit `changed`, so clear the dirty flag after.
	_apply_seed()
	_dirty = false
	_place_foci()

	# Shader gradient runs from y = 0 (waterline) to the tallest possible point.
	if material_override:
		material_override.set_shader_parameter(
			"height", land_base + height + maxf(forest_hill_height, frost_ridge_height))

	var plane := PlaneMesh.new()
	plane.subdivide_depth = resolution
	plane.subdivide_width = resolution
	plane.size = Vector2(size, size)

	var plane_arrays := plane.get_mesh_arrays()
	var vertex_array: PackedVector3Array = plane_arrays[ArrayMesh.ARRAY_VERTEX]
	var normal_array: PackedVector3Array = plane_arrays[ArrayMesh.ARRAY_NORMAL]
	var tangent_array: PackedFloat32Array = plane_arrays[ArrayMesh.ARRAY_TANGENT]
	var color_array := PackedColorArray()
	color_array.resize(vertex_array.size())

	for i: int in vertex_array.size():
		var vertex := vertex_array[i]
		var normal := get_normal(vertex.x, vertex.z)
		var tangent := Vector3.RIGHT.slide(normal).normalized()
		vertex.y = get_height(vertex.x, vertex.z)
		vertex_array[i] = vertex
		normal_array[i] = normal
		tangent_array[4 * i] = tangent.x
		tangent_array[4 * i + 1] = tangent.y
		tangent_array[4 * i + 2] = tangent.z
		# Biome weights go to vertex colour, so the shader can blend per-biome materials.
		# Alpha carries land-ness (0 = sea floor, 1 = land) for beach/sand blending.
		var c := get_biome_weights(vertex.x, vertex.z)
		c.a = get_land_profile(vertex.x, vertex.z)
		color_array[i] = c

	plane_arrays[ArrayMesh.ARRAY_COLOR] = color_array

	var array_mesh := ArrayMesh.new()
	array_mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, plane_arrays)
	mesh = array_mesh
	_build_collision()
	if Engine.is_editor_hint():
		update_configuration_warnings()

# --- Collision ----------------------------------------------------------------

func _ensure_collision_body() -> void:
	if _collision_shape:
		return
	var body := StaticBody3D.new()
	body.name = "TerrainCollision"
	_collision_shape = CollisionShape3D.new()
	body.add_child(_collision_shape)
	# No owner is set on purpose, so this never gets serialised into the .tscn.
	add_child(body)


func _build_collision() -> void:
	if Engine.is_editor_hint() or not generate_collision:
		return
	_ensure_collision_body()

	# 1 m grid spacing, independent of the render mesh resolution.
	var samples := int(size) + 1
	var half := size * 0.5
	var data := PackedFloat32Array()
	data.resize(samples * samples)
	for zi in samples:
		for xi in samples:
			data[zi * samples + xi] = get_height(xi - half, zi - half)

	var shape := HeightMapShape3D.new()
	shape.map_width = samples
	shape.map_depth = samples
	shape.map_data = data
	_collision_shape.shape = shape


func queue_rebuild() -> void:
	_dirty = true
	if Engine.is_editor_hint():
		update_configuration_warnings()


func _get_configuration_warnings() -> PackedStringArray:
	if _dirty:
		return ["Pending changes. Press Rebuild to apply them."]
	return []

func _validate_property(property: Dictionary) -> void:
	# Still visible in the inspector, but never written to the scene file.
	if property.name == "mesh":
		property.usage &= ~PROPERTY_USAGE_STORAGE


func _ready() -> void:
	update_mesh()