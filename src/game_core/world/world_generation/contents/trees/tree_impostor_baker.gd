@tool
class_name TreeImpostorBaker
extends RefCounted
## Renders every tree model into the billboard atlases (see tree_impostor.gdshader): `frames`
## views around each model side by side, one model per row, seen level from the side by an
## orthographic camera. Each model fills a square of its frame_size, foot at the bottom
## middle. Two passes (tree_bake.gdshader): albedo with coverage, then normal and leaf mask.
## Runs in a hidden SubViewport of its own world for a couple of frames: bake() is a coroutine.

const BAKE_SHADER: Shader = preload("tree_bake.gdshader")

## Largest texture side the atlas may use.
const MAX_ATLAS_SIZE: int = 16384

var albedo_atlas: ImageTexture ## rgb = albedo, a = coverage.
var normal_atlas: ImageTexture ## rg = view-space normal xy, b = leaf mask, a = coverage.
var frames: int = 0 ## Views per model (columns).
var rows: int = 0 ## Models.


## Bakes `models` (with `textures`: per model, [leaf texture, bark texture]) under `parent`.
## Returns false if nothing could be rendered (no models, or no renderer, e.g. headless).
func bake(parent: Node, models: Array[TreeModel], textures: Array, view_count: int,
		resolution: int, alpha_cut: float, spherize: float = 0.85) -> bool:
	rows = models.size()
	frames = view_count
	if rows == 0 or parent == null or not parent.is_inside_tree():
		return false
	@warning_ignore("integer_division")
	resolution = mini(resolution, mini(MAX_ATLAS_SIZE / frames, MAX_ATLAS_SIZE / rows))

	var viewport: SubViewport = SubViewport.new()
	viewport.name = "TreeImpostorBake"
	viewport.size = Vector2i(frames * resolution, rows * resolution)
	viewport.transparent_bg = true
	viewport.own_world_3d = true
	viewport.msaa_3d = Viewport.MSAA_DISABLED
	viewport.mesh_lod_threshold = 0.0 # Always the full models, however small they look.
	viewport.render_target_update_mode = SubViewport.UPDATE_DISABLED
	var world: World3D = World3D.new()
	var environment: Environment = Environment.new()
	environment.background_mode = Environment.BG_CLEAR_COLOR
	environment.tonemap_mode = Environment.TONE_MAPPER_LINEAR
	world.environment = environment
	viewport.world_3d = world

	var camera: Camera3D = Camera3D.new()
	camera.projection = Camera3D.PROJECTION_ORTHOGONAL
	camera.keep_aspect = Camera3D.KEEP_HEIGHT
	camera.size = rows
	camera.near = 0.05
	camera.far = 100.0
	camera.position = Vector3(frames * 0.5, rows * 0.5, 50.0)
	camera.current = true
	viewport.add_child(camera)

	var materials: Array[ShaderMaterial] = []
	for row: int in rows:
		var model: TreeModel = models[row]
		var surface_materials: Array[ShaderMaterial] = []
		for surface: int in model.mesh.get_surface_count():
			var is_leaf: bool = model.is_leaf_surface[surface]
			var material: ShaderMaterial = ShaderMaterial.new()
			material.shader = BAKE_SHADER
			material.set_shader_parameter(&"is_leaf", is_leaf)
			material.set_shader_parameter(&"albedo_texture", textures[row][0] if is_leaf else textures[row][1])
			material.set_shader_parameter(&"alpha_cut", alpha_cut)
			material.set_shader_parameter(&"spherize", spherize)
			material.set_shader_parameter(&"crown_center_local", model.mesh_to_tree.affine_inverse() * model.crown_center)
			surface_materials.append(material)
			materials.append(material)
		# View `view` looks at the model from angle view * TAU / frames about its trunk (0 = from
		# +Z, turning towards +X): the copy is turned the other way in front of the camera.
		for view: int in frames:
			var instance: MeshInstance3D = MeshInstance3D.new()
			instance.mesh = model.mesh
			for surface: int in surface_materials.size():
				instance.set_surface_override_material(surface, surface_materials[surface])
			instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			var turn: Basis = Basis(Vector3.UP, -TAU * view / frames).scaled(Vector3.ONE / model.frame_size)
			instance.transform = Transform3D(turn, Vector3(view + 0.5, rows - 1 - row, 0.0)) * model.mesh_to_tree
			viewport.add_child(instance)
	parent.add_child(viewport)

	var images: Array[Image] = []
	for pass_mode: int in 2:
		for material: ShaderMaterial in materials:
			material.set_shader_parameter(&"pass_mode", pass_mode)
		viewport.render_target_update_mode = SubViewport.UPDATE_ONCE
		await RenderingServer.frame_post_draw
		await RenderingServer.frame_post_draw
		if not is_instance_valid(viewport) or not viewport.is_inside_tree():
			return false
		var image: Image = viewport.get_texture().get_image()
		if image == null or image.is_empty():
			viewport.queue_free()
			return false
		images.append(image)
	viewport.queue_free()

	albedo_atlas = _to_texture(images[0])
	normal_atlas = _to_texture(images[1])
	return true


static func _to_texture(image: Image) -> ImageTexture:
	if image.get_format() != Image.FORMAT_RGBA8:
		image.convert(Image.FORMAT_RGBA8)
	image.generate_mipmaps()
	return ImageTexture.create_from_image(image)
