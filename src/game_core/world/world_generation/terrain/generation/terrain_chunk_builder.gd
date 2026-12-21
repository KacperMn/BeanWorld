@tool
class_name TerrainChunkBuilder
extends RefCounted
## Samples one chunk of terrain at one level of detail: mesh arrays plus the height grid used
## for collision. Runs on worker threads, one job per snapshot at a time (see terrain.gd).
## Vertex colour: rgb = biome weights, a = land-ness (0 = sea floor, 1 = land).
## UV2: x = plate hue (0..1), y unused.
## Each chunk has a skirt (a strip hanging down from its rim) that hides the cracks where
## chunks of different detail meet.


## A private generator copy. Only one job uses it at a time; the first job prepares it,
## so the main thread doesn't pay for that.
class Snapshot extends RefCounted:
	var generator: TerrainGenerator
	var prepared := false
	var busy := false ## Main thread only.

	func _init(source: TerrainGenerator) -> void:
		generator = source.duplicate_deep(Resource.DEEP_DUPLICATE_ALL)


## One chunk to build. Inputs are set on the main thread, `result` by the worker.
class Job extends RefCounted:
	var task := -1
	var build_id := 0
	var snapshot: Snapshot
	var coord: Vector2i
	var lod := 0
	var origin: Vector2
	var quads := 1
	var spacing := 1.0
	var result: Data


class Data extends RefCounted:
	var arrays: Array
	var heights: PackedFloat32Array ## Vertex heights, row-major (z * side + x), no skirt.
	var colors: PackedColorArray ## Vertex colours in the same layout (biome weights, land-ness).
	var plate_hues: PackedFloat32Array ## Plate hue (0..1) per vertex, same layout.


## Worker-thread entry point.
static func run(job: Job) -> void:
	var snapshot := job.snapshot
	if not snapshot.prepared:
		snapshot.generator.prepare()
		snapshot.prepared = true
	job.result = build(snapshot.generator, job.coord, job.origin, job.quads, job.spacing)


## `origin` is the world position of the corner of chunk (0, 0). Vertex positions come from
## a world-aligned grid, so chunks of the same detail match exactly along shared edges.
static func build(generator: TerrainGenerator, coord: Vector2i, origin: Vector2,
		quads: int, spacing: float) -> Data:
	var side := quads + 1
	var extent := quads * spacing
	var center := origin + (Vector2(coord) + Vector2(0.5, 0.5)) * extent
	var first := coord * quads

	var grid := _sample_grid(generator, first, origin, side, spacing)
	var padded: PackedFloat32Array = grid[0]
	var colors: PackedColorArray = grid[1]
	var plate_hues: PackedFloat32Array = grid[2]

	var count := side * side + 4 * side
	var vertices := PackedVector3Array()
	var normals := PackedVector3Array()
	var tangents := PackedFloat32Array()
	var uvs := PackedVector2Array()
	var heights := PackedFloat32Array()
	vertices.resize(count)
	normals.resize(count)
	tangents.resize(count * 4)
	uvs.resize(count)
	heights.resize(side * side)
	var grid_colors := colors.duplicate()
	colors.resize(count)
	var uv2s := PackedVector2Array()
	uv2s.resize(count)

	var stride := side + 2
	for j in side:
		for i in side:
			var idx := j * side + i
			var p := (j + 1) * stride + i + 1
			var h := padded[p]
			var local := Vector2(i, j) * spacing - Vector2(extent, extent) * 0.5

			var normal := Vector3(
				- (padded[p + 1] - padded[p - 1]) / (2.0 * spacing),
				1.0,
				- (padded[p + stride] - padded[p - stride]) / (2.0 * spacing),
			).normalized()
			var tangent := Vector3.RIGHT.slide(normal).normalized()

			heights[idx] = h
			vertices[idx] = Vector3(local.x, h, local.y)
			normals[idx] = normal
			tangents[4 * idx] = tangent.x
			tangents[4 * idx + 1] = tangent.y
			tangents[4 * idx + 2] = tangent.z
			tangents[4 * idx + 3] = 1.0
			uvs[idx] = (center + local) / generator.size + Vector2(0.5, 0.5)
			uv2s[idx] = Vector2(plate_hues[idx], 0.0)

	var indices := _build_indices(quads)
	_add_skirt(quads, vertices, normals, tangents, uvs, colors, uv2s, indices)

	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = vertices
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_TANGENT] = tangents
	arrays[Mesh.ARRAY_COLOR] = colors
	arrays[Mesh.ARRAY_TEX_UV] = uvs
	arrays[Mesh.ARRAY_TEX_UV2] = uv2s
	arrays[Mesh.ARRAY_INDEX] = indices

	var data := Data.new()
	data.arrays = arrays
	data.heights = heights
	data.colors = grid_colors
	data.plate_hues = plate_hues
	return data


## One pass over the chunk's vertices plus a one-sample border (needed for normals).
## Returns [heights (with border), vertex colours, plate hues (both without border)].
## Positions come from global vertex indices, so neighbouring chunks sample identical points.
static func _sample_grid(generator: TerrainGenerator, first: Vector2i, origin: Vector2,
		side: int, spacing: float) -> Array:
	var stride := side + 2
	var padded := PackedFloat32Array()
	var colors := PackedColorArray()
	var plate_hues := PackedFloat32Array()
	padded.resize(stride * stride)
	colors.resize(side * side)
	plate_hues.resize(side * side)

	for j in range(-1, side + 1):
		for i in range(-1, side + 1):
			var x := origin.x + (first.x + i) * spacing
			var z := origin.y + (first.y + j) * spacing
			var p := (j + 1) * stride + i + 1
			if i < 0 or i >= side or j < 0 or j >= side:
				padded[p] = generator.get_height(x, z)
				continue
			var plate := generator.plates.sample(x, z)
			var weights := generator.biomes.get_weights_from(plate)
			var inland := generator.island.get_inland(x, z)
			var mountain := generator.mountains.get_height_from(x, z, plate)
			padded[p] = generator.get_height_from(x, z, weights, inland, mountain)
			weights.a = generator.get_land_alpha(inland, mountain)
			colors[j * side + i] = weights
			plate_hues[j * side + i] = generator.plates.get_plate_hue(int(plate.z))
	return [padded, colors, plate_hues]


static func _build_indices(quads: int) -> PackedInt32Array:
	var side := quads + 1
	var indices := PackedInt32Array()
	indices.resize(quads * quads * 6)
	var k := 0
	for j in quads:
		for i in quads:
			var a := j * side + i
			var b := a + 1
			var c := a + side
			var d := c + 1
			indices[k] = a
			indices[k + 1] = b
			indices[k + 2] = c
			indices[k + 3] = b
			indices[k + 4] = d
			indices[k + 5] = c
			k += 6
	return indices


## Appends four strips hanging down from the chunk's rim. Whichever of two neighbours is
## higher at a crack covers it with its skirt, so the depth only has to exceed how much the
## surface can change between two of this chunk's vertices.
static func _add_skirt(quads: int, vertices: PackedVector3Array, normals: PackedVector3Array,
		tangents: PackedFloat32Array, uvs: PackedVector2Array, colors: PackedColorArray,
		uv2s: PackedVector2Array, indices: PackedInt32Array) -> void:
	var side := quads + 1
	# [first rim vertex, step along the rim, outward direction] for each edge.
	var edges := [
		[0, 1, Vector3.FORWARD],
		[quads * side, 1, Vector3.BACK],
		[0, side, Vector3.LEFT],
		[quads, side, Vector3.RIGHT],
	]
	var depth := 2.0
	for edge in edges:
		for k in quads:
			var a: int = edge[0] + k * edge[1]
			depth = maxf(depth, absf(vertices[a + edge[1]].y - vertices[a].y) + 2.0)

	var next := side * side
	for edge in edges:
		var start: int = edge[0]
		var step: int = edge[1]
		var outward: Vector3 = edge[2]
		for k in side:
			var rim := start + k * step
			var v := next + k
			vertices[v] = vertices[rim] - Vector3(0.0, depth, 0.0)
			normals[v] = normals[rim]
			for c in 4:
				tangents[4 * v + c] = tangents[4 * rim + c]
			uvs[v] = uvs[rim]
			colors[v] = colors[rim]
			uv2s[v] = uv2s[rim]
		for k in quads:
			var a := start + k * step
			var b := a + step
			var c := next + k
			var d := c + 1
			# Same winding rule as the surface: cross(q - p, r - p) points away from the
			# visible side, so flip triangles until it points inward.
			_add_triangle(indices, vertices, a, b, c, outward)
			_add_triangle(indices, vertices, b, d, c, outward)
		next += side


static func _add_triangle(indices: PackedInt32Array, vertices: PackedVector3Array,
		p: int, q: int, r: int, outward: Vector3) -> void:
	var n := (vertices[q] - vertices[p]).cross(vertices[r] - vertices[p])
	if n.dot(outward) > 0.0:
		var t := q
		q = r
		r = t
	indices.append(p)
	indices.append(q)
	indices.append(r)
