@tool
class_name TreeModel
extends RefCounted
## One tree model, measured (see measure()): the imported mesh plus where its trunk foot,
## top and crown are, so TreeLayer can place and draw it whatever its export transform.
## Read-only once made; cached per scene and shared by every species using it.

var mesh: Mesh ## The imported mesh, without its generated LODs (see _without_lods()).
var is_leaf_surface: Array[bool] = [] ## Per surface: drawn as foliage.
## Mesh space -> tree space: metres, Y up, trunk foot at the origin.
var mesh_to_tree: Transform3D
var height: float = 1.0 ## Top of the tree above its foot, tree space.
var crown_radius: float = 1.0 ## Farthest reach from the trunk axis, tree space.
var trunk_radius: float = 0.3 ## Near the ground, tree space.
## Middle of the foliage, tree space. Leaf normals bend away from it (tree.gdshader).
var crown_center: Vector3 = Vector3.ZERO
## Side of the square the tree fills in its impostor frame (foot at the bottom middle).
var frame_size: float = 1.0
## Cheap stand-in that casts the tree's shadow, in the same mesh space: the bark as is and
## the foliage as a few opaque blobs. Alpha-tested leaf cards are costly to draw into every
## shadow cascade; the blobs are not. See VideoSettings.tree_shadow_proxies.
var shadow_mesh: ArrayMesh


static var _cache: Dictionary = {} ## PackedScene instance id -> TreeModel.


## The model's mesh and measurements, or null if the scene has no mesh. Cached per scene.
## Main thread only.
static func measure(scene: PackedScene) -> TreeModel:
	if scene == null:
		return null
	var cached: TreeModel = _cache.get(scene.get_instance_id())
	if cached:
		return cached
	var root: Node = scene.instantiate()
	var found: Array = _find_mesh(root, Transform3D.IDENTITY, root)
	root.free()
	if found.is_empty():
		push_warning("TreeSpecies: no mesh in %s" % scene.resource_path)
		return null
	var mesh: Mesh = _without_lods(found[0])
	var scene_transform: Transform3D = found[1] # Mesh space -> the scene's space.

	var model: TreeModel = TreeModel.new()
	model.mesh = mesh
	var has_bark: bool = false
	for surface: int in mesh.get_surface_count():
		var is_leaf: bool = _is_leaf(mesh, surface)
		model.is_leaf_surface.append(is_leaf)
		has_bark = has_bark or not is_leaf
	# Surfaces that count as bark for finding the foot and trunk: all of them if none is bark.
	var counts_as_bark: Array[bool] = []
	for surface: int in mesh.get_surface_count():
		counts_as_bark.append(not model.is_leaf_surface[surface] or not has_bark)

	# Lowest bark point and the top, in the scene's space.
	var foot_y: float = INF
	var top_y: float = -INF
	var surface_points: Array[PackedVector3Array] = []
	for surface: int in mesh.get_surface_count():
		var mesh_vertices: PackedVector3Array = mesh.surface_get_arrays(surface)[Mesh.ARRAY_VERTEX]
		var scene_vertices: PackedVector3Array = PackedVector3Array()
		scene_vertices.resize(mesh_vertices.size())
		for i: int in mesh_vertices.size():
			var point: Vector3 = scene_transform * mesh_vertices[i]
			scene_vertices[i] = point
			top_y = maxf(top_y, point.y)
			if counts_as_bark[surface]:
				foot_y = minf(foot_y, point.y)
		surface_points.append(scene_vertices)
	var tree_height: float = maxf(top_y - foot_y, 0.01)

	# Trunk axis: the middle of the bark's lowest points.
	var trunk_axis: Vector2 = Vector2.ZERO
	var base_point_count: int = 0
	for surface: int in surface_points.size():
		if not counts_as_bark[surface]:
			continue
		for point: Vector3 in surface_points[surface]:
			if point.y < foot_y + tree_height * 0.03:
				trunk_axis += Vector2(point.x, point.z)
				base_point_count += 1
	trunk_axis /= maxi(base_point_count, 1)

	var crown_radius: float = 0.0
	var trunk_radius: float = 0.0
	var trunk_top_y: float = foot_y + minf(1.5, tree_height * 0.1) # Trunk radius is measured below this.
	for surface: int in surface_points.size():
		for point: Vector3 in surface_points[surface]:
			var from_axis: float = Vector2(point.x, point.z).distance_to(trunk_axis)
			crown_radius = maxf(crown_radius, from_axis)
			if counts_as_bark[surface] and point.y < trunk_top_y:
				trunk_radius = maxf(trunk_radius, from_axis)

	var foot: Vector3 = Vector3(trunk_axis.x, foot_y, trunk_axis.y)
	model.mesh_to_tree = Transform3D(Basis.IDENTITY, -foot) * scene_transform
	model.height = tree_height
	model.crown_radius = maxf(crown_radius, 0.1)
	model.trunk_radius = clampf(trunk_radius, 0.1, 2.0)
	model.frame_size = maxf(2.0 * model.crown_radius, model.height) * 1.04
	var leaf_sum: Vector3 = Vector3.ZERO
	var leaf_count: int = 0
	for surface: int in surface_points.size():
		if model.is_leaf_surface[surface]:
			for point: Vector3 in surface_points[surface]:
				leaf_sum += point - foot
				leaf_count += 1
	model.crown_center = leaf_sum / leaf_count if leaf_count > 0 else Vector3(0.0, tree_height * 0.6, 0.0)
	model.shadow_mesh = _build_shadow_proxy(model, surface_points, foot)
	_cache[scene.get_instance_id()] = model
	return model


## First MeshInstance3D below `node` and its transform relative to `root`: [mesh, transform].
static func _find_mesh(node: Node, to_root: Transform3D, root: Node) -> Array:
	if node is Node3D and node != root:
		to_root = to_root * (node as Node3D).transform
	if node is MeshInstance3D and (node as MeshInstance3D).mesh:
		return [(node as MeshInstance3D).mesh, to_root]
	for child: Node in node.get_children():
		var found: Array = _find_mesh(child, to_root, root)
		if not found.is_empty():
			return found
	return []


static func _is_leaf(mesh: Mesh, surface: int) -> bool:
	var surface_name: String = ""
	if mesh is ArrayMesh:
		surface_name = (mesh as ArrayMesh).surface_get_name(surface)
	var material: Material = mesh.surface_get_material(surface)
	if material:
		surface_name += " " + material.resource_name
	return surface_name.to_lower().contains("lea")


## Leaf points kept for fitting the shadow blobs at most, and k-means rounds.
const PROXY_POINTS: int = 600
const PROXY_ROUNDS: int = 8


## `surface_points` are the surfaces' vertices in the scene's space, `foot` the trunk foot there.
## A copy of the mesh without the detail levels (LODs) Godot generates on import. Its mesh
## simplifier deletes whole leaf cards, so at mid distance trees lost most of their crown, and
## trees drawn together (one cell, one MultiMesh) lost it together. Trees don't need them:
## beyond tree_detail_distance they are billboards anyway. Surface names and materials are kept.
static func _without_lods(mesh: Mesh) -> ArrayMesh:
	var copy: ArrayMesh = ArrayMesh.new()
	for surface: int in mesh.get_surface_count():
		copy.add_surface_from_arrays(mesh.surface_get_primitive_type(surface), mesh.surface_get_arrays(surface))
		copy.surface_set_material(surface, mesh.surface_get_material(surface))
		if mesh is ArrayMesh:
			copy.surface_set_name(surface, (mesh as ArrayMesh).surface_get_name(surface))
	copy.resource_name = mesh.resource_name
	return copy


static func _build_shadow_proxy(model: TreeModel, surface_points: Array[PackedVector3Array], foot: Vector3) -> ArrayMesh:
	var proxy: ArrayMesh = ArrayMesh.new()
	var to_mesh: Transform3D = model.mesh_to_tree.affine_inverse()
	var leaf_points: PackedVector3Array = PackedVector3Array() # Scene space.
	for surface: int in model.mesh.get_surface_count():
		if model.is_leaf_surface[surface]:
			leaf_points.append_array(surface_points[surface])
			continue
		# Bark as is, positions and indices only.
		var arrays: Array = model.mesh.surface_get_arrays(surface)
		var slim: Array = []
		slim.resize(Mesh.ARRAY_MAX)
		slim[Mesh.ARRAY_VERTEX] = arrays[Mesh.ARRAY_VERTEX]
		slim[Mesh.ARRAY_INDEX] = arrays[Mesh.ARRAY_INDEX]
		proxy.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, slim)
	if leaf_points.is_empty():
		return proxy
	var sample_step: int = maxi(1, ceili(float(leaf_points.size()) / PROXY_POINTS))
	var samples: PackedVector3Array = PackedVector3Array() # Tree space.
	for i: int in range(0, leaf_points.size(), sample_step):
		samples.append(leaf_points[i] - foot)

	# k-means, seeded from points spread over the height, so each blob takes a lump of crown.
	var blob_count: int = clampi(roundi(model.crown_radius / 2.5), 2, 6)
	var by_height: Array[Vector3] = []
	by_height.assign(samples)
	by_height.sort_custom(func(a: Vector3, b: Vector3) -> bool: return a.y < b.y)
	var centers: PackedVector3Array = PackedVector3Array()
	for blob: int in blob_count:
		centers.append(by_height[floori((blob + 0.5) * by_height.size() / blob_count)])
	var blob_of_sample: PackedInt32Array = PackedInt32Array()
	blob_of_sample.resize(samples.size())
	for _round: int in PROXY_ROUNDS:
		var sums: PackedVector3Array = PackedVector3Array()
		sums.resize(blob_count)
		var counts: PackedInt32Array = PackedInt32Array()
		counts.resize(blob_count)
		for i: int in samples.size():
			var nearest: int = 0
			for blob: int in range(1, blob_count):
				if samples[i].distance_squared_to(centers[blob]) < samples[i].distance_squared_to(centers[nearest]):
					nearest = blob
			blob_of_sample[i] = nearest
			sums[nearest] += samples[i]
			counts[nearest] += 1
		for blob: int in blob_count:
			if counts[blob] > 0:
				centers[blob] = sums[blob] / counts[blob]

	# One ellipsoid per blob, well inside its farthest points: cards have empty corners, and
	# the sunlit outer leaves should stay lit.
	var vertices: PackedVector3Array = PackedVector3Array()
	var indices: PackedInt32Array = PackedInt32Array()
	for blob: int in blob_count:
		var radii: Vector3 = Vector3.ZERO
		var has_samples: bool = false
		for i: int in samples.size():
			if blob_of_sample[i] == blob:
				radii = radii.max((samples[i] - centers[blob]).abs())
				has_samples = true
		if has_samples:
			_add_ellipsoid(vertices, indices, centers[blob], (radii * 0.65).max(Vector3.ONE * 0.3), to_mesh)
	var arrays: Array = []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = vertices
	arrays[Mesh.ARRAY_INDEX] = indices
	proxy.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	return proxy


## A low-poly ellipsoid (tree space `center`, `radii`), moved into mesh space by `to_mesh`.
static func _add_ellipsoid(vertices: PackedVector3Array, indices: PackedInt32Array, center: Vector3,
		radii: Vector3, to_mesh: Transform3D) -> void:
	const RINGS: int = 5
	const SEGMENTS: int = 8
	var first: int = vertices.size()
	for ring: int in RINGS + 1:
		var polar: float = PI * ring / RINGS
		for segment: int in SEGMENTS + 1:
			var azimuth: float = TAU * segment / SEGMENTS
			var on_sphere: Vector3 = Vector3(sin(polar) * cos(azimuth), cos(polar), sin(polar) * sin(azimuth))
			vertices.append(to_mesh * (center + on_sphere * radii))
	for ring: int in RINGS:
		for segment: int in SEGMENTS:
			var this_ring: int = first + ring * (SEGMENTS + 1) + segment
			var next_ring: int = this_ring + SEGMENTS + 1
			indices.append_array([this_ring, next_ring, this_ring + 1, this_ring + 1, next_ring, next_ring + 1])
