@tool
class_name TreeSpecies
extends Resource
## One kind of tree for TreeScatter: a few model variants sharing textures, size and where
## they grow. Colours come from the biome palettes (WorldPalette), not the species. Models are used as imported, whatever their export transform: measure() finds
## each one's trunk foot, height and crown, and TerrainTrees places it by that.

## Imported model scenes (e.g. the stylized_trees FBX files), one variant each. The first
## MeshInstance3D in a scene is used. Surfaces named like "leaf" or "leaves" are drawn as
## alpha-cut foliage, the rest as bark.
@export var models: Array[PackedScene] = []:
	set(v):
		models = v
		emit_changed()

## Leaf mask (white leaves on transparent). Each tree's leaf colour is picked from its biome's
## palette.
@export var leaf_texture: Texture2D:
	set(v):
		leaf_texture = v
		emit_changed()

@export var trunk_texture: Texture2D:
	set(v):
		trunk_texture = v
		emit_changed()

@export_group("Look")
## Size relative to the models' own size.
@export_range(0.05, 4.0, 0.01) var size: float = 1.0:
	set(v):
		size = v
		emit_changed()

## Random size spread: each tree is `size` times a value between these.
@export_range(0.1, 4.0, 0.05) var min_scale: float = 0.85:
	set(v):
		min_scale = v
		emit_changed()

@export_range(0.1, 4.0, 0.05) var max_scale: float = 1.15:
	set(v):
		max_scale = v
		emit_changed()

@export_group("Biomes")
## How likely this species is chosen where a tree grows, against the other species. Blended
## by the biome weights, so borders mix both biomes' trees. 0 = never in that biome.
@export_range(0.0, 4.0, 0.01) var plains_weight: float = 1.0:
	set(v):
		plains_weight = v
		emit_changed()

@export_range(0.0, 4.0, 0.01) var forest_weight: float = 0.0:
	set(v):
		forest_weight = v
		emit_changed()

@export_range(0.0, 4.0, 0.01) var frost_weight: float = 0.0:
	set(v):
		frost_weight = v
		emit_changed()

@export_group("Placement")
## Grows only between these heights above the water (y = 0), in metres.
@export_range(0.0, 400.0, 0.5, "suffix:m") var min_height: float = 0.0:
	set(v):
		min_height = v
		emit_changed()

@export_range(0.0, 400.0, 0.5, "suffix:m") var max_height: float = 400.0:
	set(v):
		max_height = v
		emit_changed()


## One model, measured (see measure()). Read-only once made; shared by every species using it.
class Model extends RefCounted:
	var mesh: Mesh ## The imported mesh, untouched.
	var leaf: Array[bool] = [] ## Per surface: drawn as foliage.
	## Mesh space -> tree space: metres, Y up, trunk foot at the origin.
	var fix: Transform3D
	var height: float = 1.0 ## Top of the tree above its foot, tree space.
	var crown: float = 1.0 ## Farthest reach from the trunk axis, tree space.
	var trunk: float = 0.3 ## Trunk radius near the ground, tree space.
	## Middle of the foliage, tree space. Leaf normals bend away from it (tree.gdshader).
	var crown_center: Vector3 = Vector3.ZERO
	## Side of the square the tree fills in its impostor frame (foot at the bottom middle).
	var frame_size: float = 1.0
	## Cheap stand-in that casts the tree's shadow, in the same mesh space: the bark as is and
	## the foliage as a few opaque blobs. Alpha-tested leaf cards are costly to draw into every
	## shadow cascade; the blobs are not. See TreeScatter.shadow_proxies.
	var shadow_mesh: ArrayMesh


static var _cache: Dictionary = {} ## PackedScene instance id -> Model.


## The model's mesh and measurements, or null if the scene has no mesh. Cached per scene.
## Main thread only.
static func measure(scene: PackedScene) -> Model:
	if scene == null:
		return null
	var cached: Model = _cache.get(scene.get_instance_id())
	if cached:
		return cached
	var root: Node = scene.instantiate()
	var found: Array = _find_mesh(root, Transform3D.IDENTITY, root)
	root.free()
	if found.is_empty():
		push_warning("TreeSpecies: no mesh in %s" % scene.resource_path)
		return null
	var mesh: Mesh = found[0]
	var xf: Transform3D = found[1]

	var variant: Model = Model.new()
	variant.mesh = mesh
	var any_trunk: bool = false
	for s: int in mesh.get_surface_count():
		var leaf: bool = _is_leaf(mesh, s)
		variant.leaf.append(leaf)
		any_trunk = any_trunk or not leaf

	# Lowest bark point and the top, in the scene's space.
	var lo: float = INF
	var top: float = -INF
	var points: Array[PackedVector3Array] = []
	for s: int in mesh.get_surface_count():
		var verts: PackedVector3Array = mesh.surface_get_arrays(s)[Mesh.ARRAY_VERTEX]
		var moved: PackedVector3Array = PackedVector3Array()
		moved.resize(verts.size())
		for i: int in verts.size():
			var p: Vector3 = xf * verts[i]
			moved[i] = p
			top = maxf(top, p.y)
			if not variant.leaf[s] or not any_trunk:
				lo = minf(lo, p.y)
		points.append(moved)
	var tall: float = maxf(top - lo, 0.01)

	# Trunk axis: the middle of the bark's lowest points.
	var base: Vector2 = Vector2.ZERO
	var n: int = 0
	for s: int in points.size():
		if variant.leaf[s] and any_trunk:
			continue
		for p: Vector3 in points[s]:
			if p.y < lo + tall * 0.03:
				base += Vector2(p.x, p.z)
				n += 1
	base /= maxi(n, 1)

	var crown: float = 0.0
	var trunk: float = 0.0
	var trunk_top: float = lo + minf(1.5, tall * 0.1)
	for s: int in points.size():
		for p: Vector3 in points[s]:
			var r: float = Vector2(p.x, p.z).distance_to(base)
			crown = maxf(crown, r)
			if (not variant.leaf[s] or not any_trunk) and p.y < trunk_top:
				trunk = maxf(trunk, r)

	variant.fix = Transform3D(Basis.IDENTITY, -Vector3(base.x, lo, base.y)) * xf
	variant.height = tall
	variant.crown = maxf(crown, 0.1)
	variant.trunk = clampf(trunk, 0.1, 2.0)
	variant.frame_size = maxf(2.0 * variant.crown, variant.height) * 1.04
	var foot: Vector3 = Vector3(base.x, lo, base.y)
	var leaf_sum: Vector3 = Vector3.ZERO
	var leaf_count: int = 0
	for s: int in points.size():
		if variant.leaf[s]:
			for p: Vector3 in points[s]:
				leaf_sum += p - foot
				leaf_count += 1
	variant.crown_center = leaf_sum / leaf_count if leaf_count > 0 else Vector3(0.0, tall * 0.6, 0.0)
	variant.shadow_mesh = _shadow_proxy(variant, points, Vector3(base.x, lo, base.y))
	_cache[scene.get_instance_id()] = variant
	return variant


## First MeshInstance3D below `node` and its transform relative to `root`: [mesh, transform].
static func _find_mesh(node: Node, xf: Transform3D, root: Node) -> Array:
	if node is Node3D and node != root:
		xf = xf * (node as Node3D).transform
	if node is MeshInstance3D and (node as MeshInstance3D).mesh:
		return [(node as MeshInstance3D).mesh, xf]
	for child: Node in node.get_children():
		var found: Array = _find_mesh(child, xf, root)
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


## `points` are the surfaces' vertices in the scene's space, `foot` the trunk foot there.
static func _shadow_proxy(model: Model, points: Array[PackedVector3Array], foot: Vector3) -> ArrayMesh:
	var proxy: ArrayMesh = ArrayMesh.new()
	var to_mesh: Transform3D = model.fix.affine_inverse()
	var leaves: PackedVector3Array = PackedVector3Array() # Tree space.
	for s: int in model.mesh.get_surface_count():
		if model.leaf[s]:
			leaves.append_array(points[s])
			continue
		# Bark as is, positions and indices only.
		var arrays: Array = model.mesh.surface_get_arrays(s)
		var slim: Array = []
		slim.resize(Mesh.ARRAY_MAX)
		slim[Mesh.ARRAY_VERTEX] = arrays[Mesh.ARRAY_VERTEX]
		slim[Mesh.ARRAY_INDEX] = arrays[Mesh.ARRAY_INDEX]
		proxy.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, slim)
	if leaves.is_empty():
		return proxy
	var step: int = maxi(1, ceili(float(leaves.size()) / PROXY_POINTS))
	var samples: PackedVector3Array = PackedVector3Array()
	for i: int in range(0, leaves.size(), step):
		samples.append(leaves[i] - foot)

	# k-means, seeded from points spread over the height, so each blob takes a lump of crown.
	var k: int = clampi(roundi(model.crown / 2.5), 2, 6)
	var order: Array[Vector3] = []
	order.assign(samples)
	order.sort_custom(func(a: Vector3, b: Vector3) -> bool: return a.y < b.y)
	var centers: PackedVector3Array = PackedVector3Array()
	for c: int in k:
		centers.append(order[floori((c + 0.5) * order.size() / k)])
	var cluster: PackedInt32Array = PackedInt32Array()
	cluster.resize(samples.size())
	for _pass: int in PROXY_ROUNDS:
		var sums: PackedVector3Array = PackedVector3Array()
		sums.resize(k)
		var counts: PackedInt32Array = PackedInt32Array()
		counts.resize(k)
		for i: int in samples.size():
			var best: int = 0
			for c: int in range(1, k):
				if samples[i].distance_squared_to(centers[c]) < samples[i].distance_squared_to(centers[best]):
					best = c
			cluster[i] = best
			sums[best] += samples[i]
			counts[best] += 1
		for c: int in k:
			if counts[c] > 0:
				centers[c] = sums[c] / counts[c]

	# One ellipsoid per blob, well inside its farthest points: cards have empty corners, and
	# the sunlit outer leaves should stay lit.
	var vertices: PackedVector3Array = PackedVector3Array()
	var indices: PackedInt32Array = PackedInt32Array()
	for c: int in k:
		var radii: Vector3 = Vector3.ZERO
		var any: bool = false
		for i: int in samples.size():
			if cluster[i] == c:
				radii = radii.max((samples[i] - centers[c]).abs())
				any = true
		if any:
			_add_ellipsoid(vertices, indices, centers[c], (radii * 0.65).max(Vector3.ONE * 0.3), to_mesh)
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
		var v: float = PI * ring / RINGS
		for seg: int in SEGMENTS + 1:
			var u: float = TAU * seg / SEGMENTS
			var unit: Vector3 = Vector3(sin(v) * cos(u), cos(v), sin(v) * sin(u))
			vertices.append(to_mesh * (center + unit * radii))
	for ring: int in RINGS:
		for seg: int in SEGMENTS:
			var a: int = first + ring * (SEGMENTS + 1) + seg
			var b: int = a + SEGMENTS + 1
			indices.append_array([a, b, a + 1, a + 1, b, b + 1])
