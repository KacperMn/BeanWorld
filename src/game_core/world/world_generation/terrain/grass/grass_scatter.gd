@tool
class_name GrassScatter
extends Resource
## Where grass grows and how it is drawn. TerrainGrass scatters it in square cells near the
## focus, on full-detail tiles only, using the tile's own height grid, so blades sit exactly
## on the rendered surface. scatter() is a pure function of its inputs and runs on worker
## threads.

## Blade mesh. Its origin should be at the blade's foot. Left empty, 0.4 m quads are made, with
## fewer horizontal splits further out (see lod_meshes).
@export var mesh: Mesh:
	set(v):
		mesh = v
		emit_changed()

## Blade meshes from finest to coarsest, one per distance band: within full_density_radius,
## then each doubling of the distance (16, 32, 64 m... by default). The last one serves every
## band beyond. Keep them as tall as each other. Left empty: `mesh` everywhere, or without a
## mesh, quads with 3, 2, 1 and 0 horizontal splits (more splits bend more smoothly in the wind).
@export var lod_meshes: Array[Mesh] = []:
	set(v):
		lod_meshes = v
		emit_changed()

## Material for the blades. Use grass/terrain_grass.gdshader (terrain_grass_material.tres) to
## colour blades like the ground: TerrainGrass copies the terrain material's colour settings onto
## a private copy of it and feeds each blade its biome weights and plate hue.
@export var material: Material:
	set(v):
		material = v
		emit_changed()

## Blades per square metre on flat plains, before biome and patch thinning.
@export_range(0.0, 40.0, 0.1) var density: float = 3.0:
	set(v):
		density = v
		emit_changed()

## Grass is shown within this distance of the focus, in metres.
@export_range(8.0, 256.0, 1.0) var radius: float = 48.0:
	set(v):
		radius = v
		emit_changed()

## Side length of one grass cell (one MultiMesh) in metres. Rounded so cells evenly fill a
## full-detail tile.
## Smaller cells cull tighter (off-screen and distance) at the cost of more draw calls.
@export_range(8.0, 128.0, 8.0) var cell_size: float = 16.0:
	set(v):
		cell_size = v
		emit_changed()

@export_group("Blades")
## Typical blade height in metres, whatever the mesh's own size.
@export_range(0.05, 4.0, 0.01, "suffix:m") var blade_size: float = 0.9:
	set(v):
		blade_size = v
		emit_changed()

## Random size spread: each blade is blade_size times a value between these.
@export_range(0.1, 4.0, 0.05) var min_scale: float = 0.8:
	set(v):
		min_scale = v
		emit_changed()

@export_range(0.1, 4.0, 0.05) var max_scale: float = 1.25:
	set(v):
		max_scale = v
		emit_changed()

@export_group("Distance")
## Full density and the finest blade mesh within this distance of the focus, in metres. Each
## doubling of the distance beyond it is a coarser band: fewer blades (density_falloff) and a
## simpler mesh (lod_meshes). The blades left are drawn wider to make up for the gaps.
@export_range(1.0, 256.0, 1.0, "suffix:m") var full_density_radius: float = 16.0:
	set(v):
		full_density_radius = v
		emit_changed()

## Share of blades kept each time the distance doubles: 0.5 = half at 32 m, a quarter at 64 m
## (with full_density_radius 16). Smooth in between, so the bands don't show as rings.
@export_range(0.1, 1.0, 0.01) var density_falloff: float = 0.5:
	set(v):
		density_falloff = v
		emit_changed()

## Never fewer than this share of blades, however far.
@export_range(0.0, 1.0, 0.01) var far_density: float = 0.05:
	set(v):
		far_density = v
		emit_changed()

## How much wider the most thinned-out blades get (0.6 = 60% wider).
@export_range(0.0, 2.0, 0.01) var far_widen: float = 0.6:
	set(v):
		far_widen = v
		emit_changed()

@export_group("Placement")
## Grass starts growing this high above the water (y = 0). Matches the shader's sand band.
@export_range(0.0, 20.0, 0.1) var min_height: float = 3.0:
	set(v):
		min_height = v
		emit_changed()

## Steepest ground with full grass, in degrees.
@export_range(0.0, 90.0, 1.0) var full_slope: float = 30.0:
	set(v):
		full_slope = v
		emit_changed()

## Steepest ground with any grass, in degrees. The shader shows rock from about 45°.
@export_range(0.0, 90.0, 1.0) var max_slope: float = 40.0:
	set(v):
		max_slope = v
		emit_changed()

## 0 = even cover, 1 = grass only in patches.
@export_range(0.0, 1.0, 0.01) var patchiness: float = 0.5:
	set(v):
		patchiness = v
		emit_changed()

## Patch size. Created automatically if left empty; seeded from the world seed.
@export var patch_noise: FastNoiseLite:
	set(v):
		patch_noise = TerrainUtils.rewatch(patch_noise, v, emit_changed)
		emit_changed()

@export_group("Biomes")
## Density multiplier in the magic forest (vertex colour r).
@export_range(0.0, 2.0, 0.01) var forest_density: float = 1.0:
	set(v):
		forest_density = v
		emit_changed()

## Density multiplier in the frostlands (vertex colour g).
@export_range(0.0, 2.0, 0.01) var frost_density: float = 0.2:
	set(v):
		frost_density = v
		emit_changed()


## Seeds the patch noise. Call on the main thread before handing a copy to workers.
func prepare(world_seed: int) -> void:
	if patch_noise == null:
		patch_noise = TerrainUtils.make_noise(24.0, 2, 0.5)
	TerrainUtils.seed_noise(patch_noise, TerrainUtils.sub_seed(world_seed, TerrainUtils.Stream.GRASS))
	# Default meshes may be trimmed to the visible part of the blade texture, so they're
	# measured by the quad they were cut from.
	var mesh_height: float = DEFAULT_SIZE
	if mesh or not lod_meshes.is_empty():
		mesh_height = get_blade_mesh(0).get_aabb().size.y
	_mesh_scale = blade_size / maxf(mesh_height, 0.01)


## Tallest possible blade in metres.
func get_max_blade_height() -> float:
	return blade_size * max_scale


## Where thinning starts; kept inside the radius.
func get_full_density_radius() -> float:
	return minf(full_density_radius, radius - 1.0)


## Exponent of the density curve: density = (dist / full_density_radius) ^ this, which
## multiplies the density by density_falloff each time the distance doubles.
func get_density_exponent() -> float:
	return log(density_falloff) / log(2.0)


## Share of blades drawn at `dist` from the focus. Mirrors the grass shader, which keeps a
## blade while its rank (custom data a) is below this; TerrainGrass draws only that many.
func density_at(dist: float) -> float:
	if dist >= radius:
		return 0.0
	var full: float = get_full_density_radius()
	if dist <= full:
		return 1.0
	return maxf(far_density, pow(dist / full, get_density_exponent()))


## Distance band at `dist`: 0 within full_density_radius, then one more per doubling.
func band_at(dist: float) -> int:
	var full: float = get_full_density_radius()
	if dist <= full:
		return 0
	return 1 + floori(log(dist / full) / log(2.0))


## Cells are rounded so a whole number of them fits in one full-detail tile.
func cells_per_tile(tile_size: float) -> int:
	return maxi(1, roundi(tile_size / cell_size))


## Floats per blade in the buffer: a 3D transform (12), then custom data (4):
## r = forest weight, g = frost weight, b = plate hue, a = rank: (index + 0.5) / count.
## Blades are stored in random order, so the first n of them are an even random thinning.
const STRIDE: int = 16


## One cell's blades, as a MultiMesh buffer (see STRIDE; positions relative to `cell_origin`).
## `heights`, `colors` and `plate_hues` are a tile's vertex grids (side x side, row-major),
## `tile_corner` the world position of vertex (0, 0). `clearings` holds circles kept free of
## grass (x, z, radius; see TerrainTrees.clearings()). Returns [buffer, count, min y, max y].
func scatter(cell_origin: Vector2, size: float, heights: PackedFloat32Array,
		colors: PackedColorArray, plate_hues: PackedFloat32Array, tile_corner: Vector2,
		side: int, spacing: float, rng_seed: int,
		clearings: PackedFloat32Array = PackedFloat32Array()) -> Array:
	var rng: RandomNumberGenerator = RandomNumberGenerator.new()
	rng.seed = rng_seed
	var candidates: int = roundi(density * size * size)
	var buffer: PackedFloat32Array = PackedFloat32Array()
	buffer.resize(candidates * STRIDE)
	var count: int = 0
	var min_y: float = INF
	var max_y: float = -INF

	var full_cos: float = cos(deg_to_rad(full_slope))
	var max_cos: float = cos(deg_to_rad(maxf(max_slope, full_slope + 0.01)))
	var last: int = side - 1

	for n: int in candidates:
		var x: float = cell_origin.x + rng.randf() * size
		var z: float = cell_origin.y + rng.randf() * size
		var keep: float = rng.randf()
		var angle: float = rng.randf() * TAU
		var scale: float = rng.randf_range(min_scale, max_scale) * _mesh_scale

		# Tree trunks.
		var cleared: bool = false
		for c: int in range(0, clearings.size(), 3):
			var cx: float = x - clearings[c]
			var cz: float = z - clearings[c + 1]
			if cx * cx + cz * cz < clearings[c + 2] * clearings[c + 2]:
				cleared = true
				break
		if cleared:
			continue

		# Locate the mesh triangle under the point (each quad is split along b-c, see
		# TerrainTileBuilder._build_indices) and interpolate on it, so the foot sits on the
		# rendered surface.
		var gx: float = (x - tile_corner.x) / spacing
		var gz: float = (z - tile_corner.y) / spacing
		var i: int = clampi(floori(gx), 0, last - 1)
		var j: int = clampi(floori(gz), 0, last - 1)
		var fx: float = clampf(gx - i, 0.0, 1.0)
		var fz: float = clampf(gz - j, 0.0, 1.0)
		var a: int = j * side + i
		var ha: float = heights[a]
		var hb: float = heights[a + 1]
		var hc: float = heights[a + side]
		var hd: float = heights[a + side + 1]
		var h: float
		var dx: float
		var dz: float
		if fx + fz <= 1.0:
			dx = hb - ha
			dz = hc - ha
			h = ha + dx * fx + dz * fz
		else:
			dx = hd - hc
			dz = hd - hb
			h = hd - dx * (1.0 - fx) - dz * (1.0 - fz)

		var up: float = 1.0 / sqrt(1.0 + (dx * dx + dz * dz) / (spacing * spacing))
		var p: float = smoothstep(max_cos, full_cos, up)
		p *= smoothstep(min_height, min_height + 1.0, h)
		if p <= keep:
			continue
		var nearest: int = a + roundi(fz) * side + roundi(fx)
		var c: Color = colors[nearest]
		var plains: float = maxf(0.0, 1.0 - c.r - c.g)
		p *= plains + c.r * forest_density + c.g * frost_density
		if patchiness > 0.0:
			p *= lerpf(1.0, TerrainUtils.unit(patch_noise.get_noise_2d(x, z)), patchiness)
		if p <= keep:
			continue

		var cs: float = cos(angle) * scale
		var sn: float = sin(angle) * scale
		var k: int = count * STRIDE
		buffer[k] = cs
		buffer[k + 1] = 0.0
		buffer[k + 2] = sn
		buffer[k + 3] = x - cell_origin.x
		buffer[k + 4] = 0.0
		buffer[k + 5] = scale
		buffer[k + 6] = 0.0
		buffer[k + 7] = h
		buffer[k + 8] = -sn
		buffer[k + 9] = 0.0
		buffer[k + 10] = cs
		buffer[k + 11] = z - cell_origin.y
		buffer[k + 12] = c.r
		buffer[k + 13] = c.g
		buffer[k + 14] = plate_hues[nearest]
		count += 1
		min_y = minf(min_y, h)
		max_y = maxf(max_y, h)

	buffer.resize(count * STRIDE)
	for n: int in count:
		buffer[n * STRIDE + 15] = (n + 0.5) / count
	return [buffer, count, min_y, max_y]


## The blade mesh for distance band `band` (see band_at()): from lod_meshes, else `mesh`, else
## a default 0.4 m quad standing on its origin. Keep meshes low-poly: every vertex runs the
## grass vertex shader for every blade. Main thread only (default meshes are made lazily).
func get_blade_mesh(band: int) -> Mesh:
	for i: int in range(mini(band, lod_meshes.size() - 1), -1, -1):
		if lod_meshes[i]:
			return lod_meshes[i]
	if mesh:
		return mesh
	if _default_meshes.is_empty():
		for splits: int in DEFAULT_SPLITS:
			_default_meshes.append(_default_mesh(splits))
	return _default_meshes[clampi(band, 0, _default_meshes.size() - 1)]


## Horizontal splits of the default blade meshes, per band. Splits shape the outline and the
## wind bend, both hard to see far away: 10 vertices up close down to 4.
const DEFAULT_SPLITS: Array[int] = [3, 2, 1, 0]

## Side of the default blade quad in metres, before scaling to blade_size.
const DEFAULT_SIZE: float = 0.4

## Pixel rows per atlas tile used to find the blade outline.
const OUTLINE_RES: int = 64

var _default_meshes: Array[Mesh] = []
var _mesh_scale: float = 1.0 ## Mesh scale that makes it blade_size tall, set by prepare().


## Trims the default blade meshes to the part of `shape` the grass shader keeps (red above
## `threshold`), split into `tiles` x `tiles` atlas tiles. Every pixel of a blade quad is
## shaded even where it's transparent, and grass is bound by how many pixels it covers, so
## cutting the empty part away makes blades cheaper. Main thread only. Falls back to plain
## quads if the texture can't be read.
func fit_default_meshes(shape: Texture2D, tiles: int, threshold: float) -> void:
	_default_meshes.clear()
	var outline: PackedVector2Array = _outline(shape, maxi(tiles, 1), threshold)
	if outline.is_empty():
		return
	for splits: int in DEFAULT_SPLITS:
		_default_meshes.append(_fitted_mesh(outline, splits + 1))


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
	var any: bool = false
	for y: int in OUTLINE_RES:
		var lo: float = 1.0
		var hi: float = 0.0
		for tile: int in tiles * tiles:
			@warning_ignore("integer_division")
			var oy: int = (tile / tiles) * OUTLINE_RES + y
			var ox: int = (tile % tiles) * OUTLINE_RES
			for x: int in OUTLINE_RES:
				if image.get_pixel(ox + x, oy).r > threshold:
					lo = minf(lo, float(x) / OUTLINE_RES)
					hi = maxf(hi, float(x + 1) / OUTLINE_RES)
					any = true
		rows[y] = Vector2(lo, hi)
	return rows if any else PackedVector2Array()


## A blade mesh hugging `outline` with `bands` horizontal bands, laid out like QuadMesh (rows
## from the foot up, right vertex first, UV y = 0 at the top), so the shader treats it the same.
## Each row is as wide as the outline in the bands on both sides of it, plus a pixel for
## filtering, so the straight edges between rows never cut into the blade.
static func _fitted_mesh(outline: PackedVector2Array, bands: int) -> ArrayMesh:
	var first: int = 0
	while outline[first].x > outline[first].y:
		first += 1
	var last: int = OUTLINE_RES - 1
	while outline[last].x > outline[last].y:
		last -= 1
	var top: float = maxf(0.0, float(first - 1)) / OUTLINE_RES
	var bottom: float = 1.0

	# Width of each band (from the foot up).
	var band_lo: PackedFloat32Array = PackedFloat32Array()
	var band_hi: PackedFloat32Array = PackedFloat32Array()
	for b: int in bands:
		var v_low: float = lerpf(bottom, top, float(b) / bands)
		var v_high: float = lerpf(bottom, top, float(b + 1) / bands)
		var lo: float = 1.0
		var hi: float = 0.0
		for y: int in range(floori(v_high * OUTLINE_RES), mini(ceili(v_low * OUTLINE_RES), OUTLINE_RES)):
			if outline[y].x <= outline[y].y:
				lo = minf(lo, outline[y].x)
				hi = maxf(hi, outline[y].y)
		if lo > hi:
			lo = 0.5
			hi = 0.5
		band_lo.append(lo)
		band_hi.append(hi)

	var margin: float = 1.0 / OUTLINE_RES
	var vertices: PackedVector3Array = PackedVector3Array()
	var uvs: PackedVector2Array = PackedVector2Array()
	var normals: PackedVector3Array = PackedVector3Array()
	var tangents: PackedFloat32Array = PackedFloat32Array()
	for row: int in bands + 1:
		var v: float = lerpf(bottom, top, float(row) / bands)
		var lo: float = 1.0
		var hi: float = 0.0
		for b: int in [row - 1, row]:
			if b >= 0 and b < bands:
				lo = minf(lo, band_lo[b])
				hi = maxf(hi, band_hi[b])
		lo = maxf(lo - margin, 0.0)
		hi = minf(hi + margin, 1.0)
		for u: float in [hi, lo]:
			vertices.append(Vector3((u - 0.5) * DEFAULT_SIZE, (1.0 - v) * DEFAULT_SIZE, 0.0))
			uvs.append(Vector2(u, v))
			normals.append(Vector3.BACK)
			tangents.append_array([1.0, 0.0, 0.0, 1.0])

	var indices: PackedInt32Array = PackedInt32Array()
	for b: int in bands:
		var a: int = 2 * b
		indices.append_array([a, a + 1, a + 2, a + 1, a + 3, a + 2])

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


static func _default_mesh(splits: int) -> QuadMesh:
	var quad: QuadMesh = QuadMesh.new()
	quad.size = Vector2(DEFAULT_SIZE, DEFAULT_SIZE)
	quad.subdivide_width = 0
	quad.subdivide_depth = splits
	quad.center_offset = Vector3(0.0, DEFAULT_SIZE * 0.5, 0.0)
	return quad
