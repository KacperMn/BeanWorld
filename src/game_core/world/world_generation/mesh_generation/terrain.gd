@tool
extends MeshInstance3D
## Renders (and collides with) the terrain described by a TerrainGenerator.
## All terrain logic lives in the generator; this node only turns it into a mesh.

var _dirty := false
var _collision_shape: CollisionShape3D

@export_tool_button("Rebuild") var rebuild_button := update_mesh
@export_tool_button("Roll new seed") var roll_button := roll_new_seed

## The terrain description. Save it as a .tres to reuse it elsewhere (gameplay, previews).
@export var generator: TerrainGenerator:
	set(new_generator):
		if generator and generator.changed.is_connected(queue_rebuild):
			generator.changed.disconnect(queue_rebuild)
		generator = new_generator
		if generator and not generator.changed.is_connected(queue_rebuild):
			generator.changed.connect(queue_rebuild)
		queue_rebuild()

## Mesh subdivisions per side. Quad size = generator.size / resolution.
@export_range(4, 2048, 4) var resolution := 128:
	set(new_resolution):
		resolution = new_resolution
		queue_rebuild()

## Builds a heightfield collider at runtime (never in the editor, never saved into the scene).
@export var generate_collision := true

## Heightfield sample spacing in metres. Smaller = more accurate but slower to build.
@export_range(1.0, 8.0, 0.5) var collision_spacing := 2.0


## Picks a new random world seed and rebuilds immediately.
func roll_new_seed() -> void:
	if generator == null:
		return
	generator.roll_new_seed()
	update_mesh()


func update_mesh() -> void:
	if generator == null:
		mesh = null
		_dirty = false
		return

	# Prepare first: it assigns noise seeds, which emits `changed`, so clear the dirty flag after.
	generator.prepare()
	_dirty = false

	var size := generator.size

	# Shader gradient runs from y = 0 (waterline) to the tallest possible point.
	if material_override:
		material_override.set_shader_parameter("height", generator.get_peak_height())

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

	var epsilon := size / resolution
	for i: int in vertex_array.size():
		var vertex := vertex_array[i]
		var normal := generator.get_normal(vertex.x, vertex.z, epsilon)
		var tangent := Vector3.RIGHT.slide(normal).normalized()
		vertex.y = generator.get_height(vertex.x, vertex.z)
		vertex_array[i] = vertex
		normal_array[i] = normal
		tangent_array[4 * i] = tangent.x
		tangent_array[4 * i + 1] = tangent.y
		tangent_array[4 * i + 2] = tangent.z
		# Biome weights go to vertex colour, so the shader can blend per-biome materials.
		# Alpha carries land-ness (0 = sea floor, 1 = land) for beach/sand blending.
		var c := generator.get_biome_weights(vertex.x, vertex.z)
		c.a = generator.get_land_profile(vertex.x, vertex.z)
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
	if Engine.is_editor_hint() or not generate_collision or generator == null:
		return
	_ensure_collision_body()

	# Grid independent of the render mesh; the shape node is scaled up by the spacing.
	var samples := int(generator.size / collision_spacing) + 1
	var half := (samples - 1) * 0.5
	var data := PackedFloat32Array()
	data.resize(samples * samples)
	for zi in samples:
		for xi in samples:
			data[zi * samples + xi] = generator.get_height(
				(xi - half) * collision_spacing, (zi - half) * collision_spacing)

	var shape := HeightMapShape3D.new()
	shape.map_width = samples
	shape.map_depth = samples
	shape.map_data = data
	_collision_shape.shape = shape
	_collision_shape.scale = Vector3(collision_spacing, 1.0, collision_spacing)


# --- Editor plumbing ------------------------------------------------------------

func queue_rebuild() -> void:
	_dirty = true
	if Engine.is_editor_hint():
		update_configuration_warnings()


func _get_configuration_warnings() -> PackedStringArray:
	var warnings := PackedStringArray()
	if generator == null:
		warnings.append("Assign a TerrainGenerator.")
	if _dirty:
		warnings.append("Pending changes. Press Rebuild to apply them.")
	return warnings


func _validate_property(property: Dictionary) -> void:
	# Still visible in the inspector, but never written to the scene file.
	if property.name == "mesh":
		property.usage &= ~PROPERTY_USAGE_STORAGE


func _ready() -> void:
	if generator == null:
		generator = TerrainGenerator.new()
	update_mesh()