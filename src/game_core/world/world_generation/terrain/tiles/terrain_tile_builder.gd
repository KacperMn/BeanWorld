@tool
class_name TerrainTileBuilder
extends RefCounted
## Samples terrain tiles (see TerrainTile): mesh arrays plus the height grid used for
## collision. Runs on worker threads, one job per snapshot at a time (see TerrainQuadtree).
## A job builds one or more tiles.
## Vertex colour: rgb = biome weights, a = land-ness (0 = sea floor, 1 = land).
## UV2: x = plate hue (0..1), y = height used for colour bands (the rim's height on skirts).
## Each tile has a skirt (a strip hanging down from its rim) that hides the cracks where
## tiles of different levels meet.


## A private, already prepared generator copy. Only one job uses it at a time.
class Snapshot extends RefCounted:
	var generator: TerrainGenerator
	var busy: bool = false ## Main thread only.

	func _init(source: TerrainGenerator) -> void:
		generator = source.duplicate_prepared()


## One tile to build, and its result. The worker reads only the numbers.
class Item extends RefCounted:
	var tile: TerrainTile ## Main thread only.
	var coord: Vector2i
	var lod: int = 0
	var quads: int = 1
	var spacing: float = 1.0
	var result: Data ## Set by the worker.


## Tiles to build on one worker. Inputs are set on the main thread, results by the worker.
class Job extends RefCounted:
	var task: int = -1
	var build_id: int = 0
	var snapshot: Snapshot
	var origin: Vector2
	var items: Array[Item] = []


class Data extends RefCounted:
	var arrays: Array
	var heights: PackedFloat32Array ## Vertex heights, row-major (z * side + x), no skirt.
	var colors: PackedColorArray ## Vertex colours in the same layout (biome weights, land-ness).
	var plate_hues: PackedFloat32Array ## Plate hue (0..1) per vertex, same layout.


## Samples a tile with `quads` quads per side takes, border included: a rough cost measure.
static func sample_count(quads: int) -> int:
	return (quads + 3) * (quads + 3)


## Worker-thread entry point.
static func run(job: Job) -> void:
	for item: Item in job.items:
		item.result = build(job.snapshot.generator, item.coord, job.origin, item.quads, item.spacing)


## `coord` is the tile's position in the grid of its level, `origin` the world position of
## that grid's corner (shared by all levels). Vertex positions come from a world-aligned grid,
## so tiles of the same level match exactly along shared edges, and a level's vertices are
## every second vertex of the level below.
static func build(generator: TerrainGenerator, coord: Vector2i, origin: Vector2,
		quads: int, spacing: float) -> Data:
	var side: int = quads + 1
	var extent: float = quads * spacing
	var center: Vector2 = origin + (Vector2(coord) + Vector2(0.5, 0.5)) * extent
	var first: Vector2i = coord * quads

	var grid: Array = _sample_grid(generator, first, origin, side, spacing)
	var padded: PackedFloat32Array = grid[0]
	var colors: PackedColorArray = grid[1]
	var plate_hues: PackedFloat32Array = grid[2]

	var count: int = side * side + 4 * side
	var vertices: PackedVector3Array = PackedVector3Array()
	var normals: PackedVector3Array = PackedVector3Array()
	var tangents: PackedFloat32Array = PackedFloat32Array()
	var uvs: PackedVector2Array = PackedVector2Array()
	var uv2s: PackedVector2Array = PackedVector2Array()
	var heights: PackedFloat32Array = PackedFloat32Array()
	vertices.resize(count)
	normals.resize(count)
	tangents.resize(count * 4)
	uvs.resize(count)
	uv2s.resize(count)
	heights.resize(side * side)
	var grid_colors: PackedColorArray = colors.duplicate()
	colors.resize(count)

	var stride: int = side + 2
	for j: int in side:
		for i: int in side:
			var idx: int = j * side + i
			var p: int = (j + 1) * stride + i + 1
			var h: float = padded[p]
			var local: Vector2 = Vector2(i, j) * spacing - Vector2(extent, extent) * 0.5

			var normal: Vector3 = Vector3(
				- (padded[p + 1] - padded[p - 1]) / (2.0 * spacing),
				1.0,
				- (padded[p + stride] - padded[p - stride]) / (2.0 * spacing),
			).normalized()
			var tangent: Vector3 = Vector3.RIGHT.slide(normal).normalized()

			heights[idx] = h
			vertices[idx] = Vector3(local.x, h, local.y)
			normals[idx] = normal
			tangents[4 * idx] = tangent.x
			tangents[4 * idx + 1] = tangent.y
			tangents[4 * idx + 2] = tangent.z
			tangents[4 * idx + 3] = 1.0
			uvs[idx] = (center + local) / generator.size + Vector2(0.5, 0.5)
			uv2s[idx] = Vector2(plate_hues[idx], h)

	var indices: PackedInt32Array = _build_indices(quads)
	_add_skirt(quads, vertices, normals, tangents, uvs, colors, uv2s, indices)

	var arrays: Array = []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = vertices
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_TANGENT] = tangents
	arrays[Mesh.ARRAY_COLOR] = colors
	arrays[Mesh.ARRAY_TEX_UV] = uvs
	arrays[Mesh.ARRAY_TEX_UV2] = uv2s
	arrays[Mesh.ARRAY_INDEX] = indices

	var data: Data = Data.new()
	data.arrays = arrays
	data.heights = heights
	data.colors = grid_colors
	data.plate_hues = plate_hues
	return data


## One pass over the tile's vertices plus a one-sample border (needed for normals).
## Returns [heights (with border), vertex colours, plate hues (both without border)].
## Positions come from global vertex indices, so neighbouring tiles sample identical points.
## The plate sample is the costly part, so it's done once per point and shared by the biome
## weights, the mountains and the height (see TerrainGenerator for the order).
static func _sample_grid(generator: TerrainGenerator, first: Vector2i, origin: Vector2,
		side: int, spacing: float) -> Array:
	var stride: int = side + 2
	var padded: PackedFloat32Array = PackedFloat32Array()
	var colors: PackedColorArray = PackedColorArray()
	var plate_hues: PackedFloat32Array = PackedFloat32Array()
	padded.resize(stride * stride)
	colors.resize(side * side)
	plate_hues.resize(side * side)

	for j: int in range(-1, side + 1):
		for i: int in range(-1, side + 1):
			var x: float = origin.x + (first.x + i) * spacing
			var z: float = origin.y + (first.y + j) * spacing
			var p: int = (j + 1) * stride + i + 1
			if i < 0 or i >= side or j < 0 or j >= side:
				padded[p] = generator.get_height(x, z)
				continue
			var plate: Vector4 = generator.plates.sample(x, z)
			var weights: Color = generator.biomes.get_weights_from(plate)
			var inland: float = generator.island.get_inland(x, z)
			var mountain: float = generator.mountains.get_height_from(x, z, plate)
			padded[p] = generator.get_height_from(x, z, weights, inland, mountain)
			weights.a = generator.get_land_alpha(inland, mountain)
			colors[j * side + i] = weights
			plate_hues[j * side + i] = generator.plates.get_plate_hue(int(plate.z))
	return [padded, colors, plate_hues]


static func _build_indices(quads: int) -> PackedInt32Array:
	var side: int = quads + 1
	var indices: PackedInt32Array = PackedInt32Array()
	indices.resize(quads * quads * 6)
	var k: int = 0
	for j: int in quads:
		for i: int in quads:
			var a: int = j * side + i
			var b: int = a + 1
			var c: int = a + side
			var d: int = c + 1
			indices[k] = a
			indices[k + 1] = b
			indices[k + 2] = c
			indices[k + 3] = b
			indices[k + 4] = d
			indices[k + 5] = c
			k += 6
	return indices


## Appends four strips hanging down from the tile's rim. Whichever of two neighbours is higher
## at a crack covers it with its skirt. A neighbour can be several levels coarser or finer, so
## the gap can be as large as the height range along the edge: each skirt hangs that far (plus
## a margin). Skirts sit under the neighbouring surface, so their depth never shows. Skirt
## vertices copy everything from their rim vertex but the position, so they are shaded like
## the edge above them.
static func _add_skirt(quads: int, vertices: PackedVector3Array, normals: PackedVector3Array,
		tangents: PackedFloat32Array, uvs: PackedVector2Array, colors: PackedColorArray,
		uv2s: PackedVector2Array, indices: PackedInt32Array) -> void:
	var side: int = quads + 1
	# [first rim vertex, step along the rim, outward direction] for each edge.
	var edges: Array[Array] = [
		[0, 1, Vector3.FORWARD],
		[quads * side, 1, Vector3.BACK],
		[0, side, Vector3.LEFT],
		[quads, side, Vector3.RIGHT],
	]
	var depth: float = 2.0
	for edge: Array in edges:
		var lowest: float = INF
		var highest: float = -INF
		for k: int in side:
			var y: float = vertices[edge[0] + k * edge[1]].y
			lowest = minf(lowest, y)
			highest = maxf(highest, y)
		depth = maxf(depth, highest - lowest + 2.0)

	var next: int = side * side
	for edge: Array in edges:
		var start: int = edge[0]
		var step: int = edge[1]
		var outward: Vector3 = edge[2]
		for k: int in side:
			var rim: int = start + k * step
			var v: int = next + k
			vertices[v] = vertices[rim] - Vector3(0.0, depth, 0.0)
			normals[v] = normals[rim]
			for c: int in 4:
				tangents[4 * v + c] = tangents[4 * rim + c]
			uvs[v] = uvs[rim]
			colors[v] = colors[rim]
			uv2s[v] = uv2s[rim]
		for k: int in quads:
			var a: int = start + k * step
			var b: int = a + step
			var c: int = next + k
			var d: int = c + 1
			# Same winding rule as the surface: cross(q - p, r - p) points away from the
			# visible side, so flip triangles until it points inward.
			_add_triangle(indices, vertices, a, b, c, outward)
			_add_triangle(indices, vertices, b, d, c, outward)
		next += side


static func _add_triangle(indices: PackedInt32Array, vertices: PackedVector3Array,
		p: int, q: int, r: int, outward: Vector3) -> void:
	var n: Vector3 = (vertices[q] - vertices[p]).cross(vertices[r] - vertices[p])
	if n.dot(outward) > 0.0:
		var t: int = q
		q = r
		r = t
	indices.append(p)
	indices.append(q)
	indices.append(r)
