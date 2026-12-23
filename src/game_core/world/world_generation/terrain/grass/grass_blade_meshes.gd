@tool
class_name GrassBladeMeshes
extends RefCounted
## Builds the default grass blade meshes (used when GrassScatter.blade_meshes is empty): one per
## distance band, finest first, each standing on its origin. Either plain quads, or quads
## trimmed to the visible part of the blade texture: every pixel of a blade quad is shaded even
## where it's transparent, and grass is bound by how many pixels it covers, so cutting the
## empty part away makes blades cheaper. Main thread only.

## Horizontal splits of the default blade meshes, per band. Splits shape the outline and the
## wind bend, both hard to see far away: 10 vertices up close down to 4.
const SPLITS_PER_BAND: Array[int] = [3, 2, 1, 0]

## Side of the blade quad in metres, before scaling to the blade heights.
const QUAD_SIZE: float = 0.4

## Pixel rows per atlas tile used to find the blade outline.
const OUTLINE_RES: int = 64


## Plain quads with SPLITS_PER_BAND horizontal splits.
static func make_plain() -> Array[Mesh]:
	var meshes: Array[Mesh] = []
	for splits: int in SPLITS_PER_BAND:
		meshes.append(_plain_quad(splits))
	return meshes


## Quads trimmed to the part of `shape` the grass shader keeps (red above `threshold`), split
## into `tiles` x `tiles` atlas tiles. Empty if the texture can't be read or shows nothing.
static func make_fitted(shape: Texture2D, tiles: int, threshold: float) -> Array[Mesh]:
	var meshes: Array[Mesh] = []
	var outline: PackedVector2Array = _outline(shape, maxi(tiles, 1), threshold)
	if outline.is_empty():
		return meshes
	for splits: int in SPLITS_PER_BAND:
		meshes.append(_fitted_mesh(outline, splits + 1))
	return meshes


## Per pixel row of a tile (top first): the leftmost and rightmost kept pixel across all
## tiles, in 0..1 tile coordinates (x > y for an empty row). Empty if nothing is kept.
static func _outline(shape: Texture2D, tiles: int, threshold: float) -> PackedVector2Array:
	if shape == null:
		return PackedVector2Array()
	var image: Image = shape.get_image()
	if image == null:
		return PackedVector2Array()
	if image.is_compressed() and image.decompress() != OK:
		return PackedVector2Array()
	image.resize(OUTLINE_RES * tiles, OUTLINE_RES * tiles, Image.INTERPOLATE_BILINEAR)
	var rows: PackedVector2Array = PackedVector2Array()
	rows.resize(OUTLINE_RES)
	var found_any: bool = false
	for y: int in OUTLINE_RES:
		var left: float = 1.0
		var right: float = 0.0
		for tile: int in tiles * tiles:
			@warning_ignore("integer_division")
			var pixel_y: int = (tile / tiles) * OUTLINE_RES + y
			var tile_left: int = (tile % tiles) * OUTLINE_RES
			for x: int in OUTLINE_RES:
				if image.get_pixel(tile_left + x, pixel_y).r > threshold:
					left = minf(left, float(x) / OUTLINE_RES)
					right = maxf(right, float(x + 1) / OUTLINE_RES)
					found_any = true
		rows[y] = Vector2(left, right)
	return rows if found_any else PackedVector2Array()


## A blade mesh hugging `outline` with `bands` horizontal bands, laid out like QuadMesh (rows
## from the foot up, right vertex first, UV y = 0 at the top), so the shader treats it the same.
## Each row is as wide as the outline in the bands on both sides of it, plus a pixel for
## filtering, so the straight edges between rows never cut into the blade.
static func _fitted_mesh(outline: PackedVector2Array, bands: int) -> ArrayMesh:
	var first_row: int = 0
	while outline[first_row].x > outline[first_row].y:
		first_row += 1
	var top: float = maxf(0.0, float(first_row - 1)) / OUTLINE_RES
	var bottom: float = 1.0

	# Width of each band (from the foot up).
	var band_left: PackedFloat32Array = PackedFloat32Array()
	var band_right: PackedFloat32Array = PackedFloat32Array()
	for band: int in bands:
		var v_low: float = lerpf(bottom, top, float(band) / bands)
		var v_high: float = lerpf(bottom, top, float(band + 1) / bands)
		var left: float = 1.0
		var right: float = 0.0
		for y: int in range(floori(v_high * OUTLINE_RES), mini(ceili(v_low * OUTLINE_RES), OUTLINE_RES)):
			if outline[y].x <= outline[y].y:
				left = minf(left, outline[y].x)
				right = maxf(right, outline[y].y)
		if left > right:
			left = 0.5
			right = 0.5
		band_left.append(left)
		band_right.append(right)

	var margin: float = 1.0 / OUTLINE_RES
	var vertices: PackedVector3Array = PackedVector3Array()
	var uvs: PackedVector2Array = PackedVector2Array()
	var normals: PackedVector3Array = PackedVector3Array()
	var tangents: PackedFloat32Array = PackedFloat32Array()
	for row: int in bands + 1:
		var v: float = lerpf(bottom, top, float(row) / bands)
		var left: float = 1.0
		var right: float = 0.0
		for band: int in [row - 1, row]:
			if band >= 0 and band < bands:
				left = minf(left, band_left[band])
				right = maxf(right, band_right[band])
		left = maxf(left - margin, 0.0)
		right = minf(right + margin, 1.0)
		for u: float in [right, left]:
			vertices.append(Vector3((u - 0.5) * QUAD_SIZE, (1.0 - v) * QUAD_SIZE, 0.0))
			uvs.append(Vector2(u, v))
			normals.append(Vector3.BACK)
			tangents.append_array([1.0, 0.0, 0.0, 1.0])

	var indices: PackedInt32Array = PackedInt32Array()
	for band: int in bands:
		var first_vertex: int = 2 * band
		indices.append_array([first_vertex, first_vertex + 1, first_vertex + 2,
				first_vertex + 1, first_vertex + 3, first_vertex + 2])

	var arrays: Array = []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = vertices
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_TANGENT] = tangents
	arrays[Mesh.ARRAY_TEX_UV] = uvs
	arrays[Mesh.ARRAY_INDEX] = indices
	var mesh: ArrayMesh = ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	return mesh


static func _plain_quad(splits: int) -> QuadMesh:
	var quad: QuadMesh = QuadMesh.new()
	quad.size = Vector2(QUAD_SIZE, QUAD_SIZE)
	quad.subdivide_width = 0
	quad.subdivide_depth = splits
	quad.center_offset = Vector3(0.0, QUAD_SIZE * 0.5, 0.0)
	return quad
