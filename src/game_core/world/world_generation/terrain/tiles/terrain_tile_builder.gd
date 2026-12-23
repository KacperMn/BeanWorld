@tool
class_name TerrainTileBuilder
extends RefCounted
## Builds one terrain tile (see TerrainTile) on a worker thread: its mesh arrays, plus the
## height grid and biome weights kept for collision and grass. Flattening footprints
## (ContentFootprint.Effect.FLATTEN) level the heights they cover.
## Vertex colour: r, g = weights of biomes 1 and 2 (see BiomeMap).
## UV2.y: height used for the colour bands (the rim's height on skirt vertices).
## Each tile has a skirt (a strip hanging down from its rim) that hides the cracks where
## tiles of different levels meet.


## One tile to build. Inputs are set on the main thread, `result` by the worker.
class Job extends WorldWorkerJob:
	var snapshot: TerrainGeneratorSnapshot
	var tile: TerrainTile ## Main thread only; the worker reads only the numbers below.
	var coord: Vector2i
	var origin: Vector2
	var quads_per_side: int = 1
	var spacing: float = 1.0
	var flatten: Array[ContentFootprint] = [] ## Read only.
	var version: int = 0 ## TerrainTile.content_version when the job started.
	var result: Result

	func run() -> void:
		result = TerrainTileBuilder.build(snapshot.generator, coord, origin, quads_per_side, spacing, flatten)

	func release() -> void:
		snapshot.busy = false


## A built tile.
class Result extends RefCounted:
	var arrays: Array ## For ArrayMesh.add_surface_from_arrays().
	var heights: PackedFloat32Array ## Vertex heights, row-major (z * side + x), no skirt.
	var colors: PackedColorArray ## Vertex biome weights in the same layout.


## `coord` is the tile's position in the grid of its level, `origin` the world position of
## that grid's corner (shared by all levels). Vertex positions come from a world-aligned grid,
## so tiles of the same level match exactly along shared edges, and a level's vertices are
## every second vertex of the level below. `flatten` levels the heights under it.
static func build(generator: TerrainGenerator, coord: Vector2i, origin: Vector2,
		quads_per_side: int, spacing: float, flatten: Array[ContentFootprint] = []) -> Result:
	var side: int = quads_per_side + 1 # Vertices per side.
	var extent: float = quads_per_side * spacing
	var padded_side: int = side + 2
	var grid: Array = _sample_grid(generator, coord * quads_per_side, origin, side, spacing, flatten)
	var padded_heights: PackedFloat32Array = grid[0]
	var grid_colors: PackedColorArray = grid[1]

	var vertex_count: int = side * side + 4 * side # Surface, then four skirt strips.
	var vertices: PackedVector3Array = PackedVector3Array()
	var normals: PackedVector3Array = PackedVector3Array()
	var uv2s: PackedVector2Array = PackedVector2Array()
	var heights: PackedFloat32Array = PackedFloat32Array()
	vertices.resize(vertex_count)
	normals.resize(vertex_count)
	uv2s.resize(vertex_count)
	heights.resize(side * side)
	var colors: PackedColorArray = grid_colors.duplicate()
	colors.resize(vertex_count)

	for row: int in side:
		for column: int in side:
			var vertex: int = row * side + column
			var padded: int = (row + 1) * padded_side + column + 1
			var height: float = padded_heights[padded]
			var local: Vector2 = Vector2(column, row) * spacing - Vector2(extent, extent) * 0.5
			heights[vertex] = height
			vertices[vertex] = Vector3(local.x, height, local.y)
			# Central differences with the neighbouring samples (the border covers the rim).
			normals[vertex] = Vector3(
				- (padded_heights[padded + 1] - padded_heights[padded - 1]) / (2.0 * spacing),
				1.0,
				- (padded_heights[padded + padded_side] - padded_heights[padded - padded_side]) / (2.0 * spacing),
			).normalized()
			uv2s[vertex] = Vector2(0.0, height)

	var indices: PackedInt32Array = _build_indices(quads_per_side)
	_add_skirt(quads_per_side, vertices, normals, colors, uv2s, indices)

	var arrays: Array = []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = vertices
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_COLOR] = colors
	arrays[Mesh.ARRAY_TEX_UV2] = uv2s
	arrays[Mesh.ARRAY_INDEX] = indices

	var result: Result = Result.new()
	result.arrays = arrays
	result.heights = heights
	result.colors = grid_colors
	return result


## One pass over the tile's vertices plus a one-sample border (needed for normals).
## Returns [heights (with border, side + 2 per row), biome weights (without border)].
## Positions come from global vertex indices (`first_vertex` = the tile's first vertex), so
## neighbouring tiles sample identical points.
static func _sample_grid(generator: TerrainGenerator, first_vertex: Vector2i, origin: Vector2,
		side: int, spacing: float, flatten: Array[ContentFootprint]) -> Array:
	var padded_side: int = side + 2
	var padded_heights: PackedFloat32Array = PackedFloat32Array()
	var colors: PackedColorArray = PackedColorArray()
	padded_heights.resize(padded_side * padded_side)
	colors.resize(side * side)
	for row: int in range(-1, side + 1):
		for column: int in range(-1, side + 1):
			var x: float = origin.x + (first_vertex.x + column) * spacing
			var z: float = origin.y + (first_vertex.y + row) * spacing
			var terrain_sample: Color = generator.sample(x, z)
			var height: float = terrain_sample.a
			if not flatten.is_empty():
				height = ContentFootprint.flatten_all(flatten, Vector2(x, z), height)
			padded_heights[(row + 1) * padded_side + column + 1] = height
			if column >= 0 and column < side and row >= 0 and row < side:
				colors[row * side + column] = Color(terrain_sample.r, terrain_sample.g, 0.0, 1.0)
	return [padded_heights, colors]


## Two triangles per quad, split along the top-right to bottom-left diagonal.
static func _build_indices(quads_per_side: int) -> PackedInt32Array:
	var side: int = quads_per_side + 1
	var indices: PackedInt32Array = PackedInt32Array()
	indices.resize(quads_per_side * quads_per_side * 6)
	var write: int = 0
	for row: int in quads_per_side:
		for column: int in quads_per_side:
			var top_left: int = row * side + column
			var top_right: int = top_left + 1
			var bottom_left: int = top_left + side
			var bottom_right: int = bottom_left + 1
			indices[write] = top_left
			indices[write + 1] = top_right
			indices[write + 2] = bottom_left
			indices[write + 3] = top_right
			indices[write + 4] = bottom_right
			indices[write + 5] = bottom_left
			write += 6
	return indices


## Appends four strips hanging down from the tile's rim. Whichever of two neighbours is higher
## at a crack covers it with its skirt. A neighbour can be several levels coarser or finer, so
## the gap can be as large as the height range along the edge: each skirt hangs that far (plus
## a margin). Skirts sit under the neighbouring surface, so their depth never shows. Skirt
## vertices copy everything from their rim vertex but the position, so they are shaded like
## the edge above them.
static func _add_skirt(quads_per_side: int, vertices: PackedVector3Array, normals: PackedVector3Array,
		colors: PackedColorArray, uv2s: PackedVector2Array, indices: PackedInt32Array) -> void:
	var side: int = quads_per_side + 1
	# [first rim vertex, step along the rim, outward direction] for each edge.
	var edges: Array[Array] = [
		[0, 1, Vector3.FORWARD],
		[quads_per_side * side, 1, Vector3.BACK],
		[0, side, Vector3.LEFT],
		[quads_per_side, side, Vector3.RIGHT],
	]
	var skirt_depth: float = 2.0
	for edge: Array in edges:
		var lowest: float = INF
		var highest: float = -INF
		for along: int in side:
			var y: float = vertices[edge[0] + along * edge[1]].y
			lowest = minf(lowest, y)
			highest = maxf(highest, y)
		skirt_depth = maxf(skirt_depth, highest - lowest + 2.0)

	var skirt_start: int = side * side
	for edge: Array in edges:
		var rim_start: int = edge[0]
		var rim_step: int = edge[1]
		var outward: Vector3 = edge[2]
		for along: int in side:
			var rim_vertex: int = rim_start + along * rim_step
			var skirt_vertex: int = skirt_start + along
			vertices[skirt_vertex] = vertices[rim_vertex] - Vector3(0.0, skirt_depth, 0.0)
			normals[skirt_vertex] = normals[rim_vertex]
			colors[skirt_vertex] = colors[rim_vertex]
			uv2s[skirt_vertex] = uv2s[rim_vertex]
		for along: int in quads_per_side:
			var rim_a: int = rim_start + along * rim_step
			var rim_b: int = rim_a + rim_step
			var skirt_a: int = skirt_start + along
			var skirt_b: int = skirt_a + 1
			# Same winding rule as the surface: cross(b - a, c - a) points away from the
			# visible side, so flip triangles until it points inward.
			_add_triangle(indices, vertices, rim_a, rim_b, skirt_a, outward)
			_add_triangle(indices, vertices, rim_b, skirt_b, skirt_a, outward)
		skirt_start += side


static func _add_triangle(indices: PackedInt32Array, vertices: PackedVector3Array,
		a: int, b: int, c: int, outward: Vector3) -> void:
	var face_normal: Vector3 = (vertices[b] - vertices[a]).cross(vertices[c] - vertices[a])
	if face_normal.dot(outward) > 0.0:
		var swap: int = b
		b = c
		c = swap
	indices.append(a)
	indices.append(b)
	indices.append(c)
