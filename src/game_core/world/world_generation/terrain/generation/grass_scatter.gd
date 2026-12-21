@tool
class_name GrassScatter
extends Resource
## Where grass grows and how it is drawn. terrain.gd scatters it in square cells near the
## focus, on full-detail chunks only, using the chunk's own height grid, so blades sit exactly
## on the rendered surface. scatter() is a pure function of its inputs and runs on worker
## threads.

## Blade mesh. Its origin should be at the blade's foot. A 0.4 m quad is made if left empty.
@export var mesh: Mesh:
	set(v):
		mesh = v
		emit_changed()

## Material for the blades. Use grass/terrain_grass.gdshader (terrain_grass_material.tres) to
## colour blades like the ground: terrain.gd copies the terrain material's colour settings onto
## a private copy of it and feeds each blade its biome weights and plate hue.
@export var material: Material:
	set(v):
		material = v
		emit_changed()

## Blades per square metre on flat plains, before biome and patch thinning.
@export_range(0.0, 40.0, 0.1) var density := 3.0:
	set(v):
		density = v
		emit_changed()

## Grass is shown within this distance of the focus, in metres.
@export_range(8.0, 256.0, 1.0) var radius := 48.0:
	set(v):
		radius = v
		emit_changed()

## Side length of one grass cell (one MultiMesh) in metres. Rounded so cells tile a chunk.
## Smaller cells cull tighter (off-screen and distance) at the cost of more draw calls.
@export_range(8.0, 128.0, 8.0) var cell_size := 16.0:
	set(v):
		cell_size = v
		emit_changed()

@export_group("Blades")
## Typical blade height in metres, whatever the mesh's own size.
@export_range(0.05, 4.0, 0.01, "suffix:m") var blade_size := 0.9:
	set(v):
		blade_size = v
		emit_changed()

## Random size spread: each blade is blade_size times a value between these.
@export_range(0.1, 4.0, 0.05) var min_scale := 0.8:
	set(v):
		min_scale = v
		emit_changed()

@export_range(0.1, 4.0, 0.05) var max_scale := 1.25:
	set(v):
		max_scale = v
		emit_changed()

@export_group("Distance")
## Full density within this distance of the focus, in metres. Further out blades are thinned
## down to far_density at the grass radius, and the ones left are drawn wider to make up for it.
@export_range(0.0, 256.0, 1.0, "suffix:m") var full_density_radius := 16.0:
	set(v):
		full_density_radius = v
		emit_changed()

## Share of blades still drawn at the grass radius.
@export_range(0.05, 1.0, 0.01) var far_density := 0.3:
	set(v):
		far_density = v
		emit_changed()

## How much wider blades get at the grass radius (0.6 = 60% wider).
@export_range(0.0, 2.0, 0.01) var far_widen := 0.6:
	set(v):
		far_widen = v
		emit_changed()

@export_group("Placement")
## Grass starts growing this high above the water (y = 0). Matches the shader's sand band.
@export_range(0.0, 20.0, 0.1) var min_height := 3.0:
	set(v):
		min_height = v
		emit_changed()

## Steepest ground with full grass, in degrees.
@export_range(0.0, 90.0, 1.0) var full_slope := 30.0:
	set(v):
		full_slope = v
		emit_changed()

## Steepest ground with any grass, in degrees. The shader shows rock from about 45°.
@export_range(0.0, 90.0, 1.0) var max_slope := 40.0:
	set(v):
		max_slope = v
		emit_changed()

## 0 = even cover, 1 = grass only in patches.
@export_range(0.0, 1.0, 0.01) var patchiness := 0.5:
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
@export_range(0.0, 2.0, 0.01) var forest_density := 1.0:
	set(v):
		forest_density = v
		emit_changed()

## Density multiplier in the frostlands (vertex colour g).
@export_range(0.0, 2.0, 0.01) var frost_density := 0.2:
	set(v):
		frost_density = v
		emit_changed()


## Seeds the patch noise. Call on the main thread before handing a copy to workers.
func prepare(world_seed: int) -> void:
	if patch_noise == null:
		patch_noise = TerrainUtils.make_noise(24.0, 2, 0.5)
	TerrainUtils.seed_noise(patch_noise, TerrainUtils.sub_seed(world_seed, TerrainUtils.Stream.GRASS))
	var mesh_height := get_blade_mesh().get_aabb().size.y
	_mesh_scale = blade_size / maxf(mesh_height, 0.01)


## Tallest possible blade in metres.
func get_max_blade_height() -> float:
	return blade_size * max_scale


## Where thinning starts; kept inside the radius.
func get_full_density_radius() -> float:
	return minf(full_density_radius, radius - 1.0)


## Share of blades drawn at `dist` from the focus. Mirrors the grass shader, which keeps a
## blade while its rank (custom data a) is below this; terrain.gd draws only that many.
func density_at(dist: float) -> float:
	if dist >= radius:
		return 0.0
	return lerpf(1.0, far_density, smoothstep(get_full_density_radius(), radius, dist))


## Cells are rounded so a whole number of them fits in one chunk.
func cells_per_chunk(chunk_size: float) -> int:
	return maxi(1, roundi(chunk_size / cell_size))


## Floats per blade in the buffer: a 3D transform (12), then custom data (4):
## r = forest weight, g = frost weight, b = plate hue, a = rank: (index + 0.5) / count.
## Blades are stored in random order, so the first n of them are an even random thinning.
const STRIDE := 16


## One cell's blades, as a MultiMesh buffer (see STRIDE; positions relative to `cell_origin`).
## `heights`, `colors` and `plate_hues` are a chunk's vertex grids (side x side, row-major),
## `chunk_corner` the world position of vertex (0, 0). Returns [buffer, count, min y, max y].
func scatter(cell_origin: Vector2, size: float, heights: PackedFloat32Array,
		colors: PackedColorArray, plate_hues: PackedFloat32Array, chunk_corner: Vector2,
		side: int, spacing: float, rng_seed: int) -> Array:
	var rng := RandomNumberGenerator.new()
	rng.seed = rng_seed
	var candidates := roundi(density * size * size)
	var buffer := PackedFloat32Array()
	buffer.resize(candidates * STRIDE)
	var count := 0
	var min_y := INF
	var max_y := -INF

	var full_cos := cos(deg_to_rad(full_slope))
	var max_cos := cos(deg_to_rad(maxf(max_slope, full_slope + 0.01)))
	var last := side - 1

	for n in candidates:
		var x := cell_origin.x + rng.randf() * size
		var z := cell_origin.y + rng.randf() * size
		var keep := rng.randf()
		var angle := rng.randf() * TAU
		var scale := rng.randf_range(min_scale, max_scale) * _mesh_scale

		# Locate the mesh triangle under the point (each quad is split along b-c, see
		# TerrainChunkBuilder._build_indices) and interpolate on it, so the foot sits on the
		# rendered surface.
		var gx := (x - chunk_corner.x) / spacing
		var gz := (z - chunk_corner.y) / spacing
		var i := clampi(floori(gx), 0, last - 1)
		var j := clampi(floori(gz), 0, last - 1)
		var fx := clampf(gx - i, 0.0, 1.0)
		var fz := clampf(gz - j, 0.0, 1.0)
		var a := j * side + i
		var ha := heights[a]
		var hb := heights[a + 1]
		var hc := heights[a + side]
		var hd := heights[a + side + 1]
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

		var up := 1.0 / sqrt(1.0 + (dx * dx + dz * dz) / (spacing * spacing))
		var p := smoothstep(max_cos, full_cos, up)
		p *= smoothstep(min_height, min_height + 1.0, h)
		if p <= keep:
			continue
		var nearest := a + roundi(fz) * side + roundi(fx)
		var c := colors[nearest]
		var plains := maxf(0.0, 1.0 - c.r - c.g)
		p *= plains + c.r * forest_density + c.g * frost_density
		if patchiness > 0.0:
			p *= lerpf(1.0, TerrainUtils.unit(patch_noise.get_noise_2d(x, z)), patchiness)
		if p <= keep:
			continue

		var cs := cos(angle) * scale
		var sn := sin(angle) * scale
		var k := count * STRIDE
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
	for n in count:
		buffer[n * STRIDE + 15] = (n + 0.5) / count
	return [buffer, count, min_y, max_y]


## The blade mesh to draw: `mesh`, or a default 0.4 m quad standing on its origin. Keep a
## custom mesh low-poly: every vertex runs the grass vertex shader for every blade.
func get_blade_mesh() -> Mesh:
	if mesh:
		return mesh
	if _fallback_mesh == null:
		_fallback_mesh = _default_mesh()
	return _fallback_mesh


var _fallback_mesh: Mesh
var _mesh_scale := 1.0 ## Mesh scale that makes it blade_size tall, set by prepare().


static func _default_mesh() -> QuadMesh:
	var quad := QuadMesh.new()
	quad.size = Vector2(0.4, 0.4)
	# One horizontal split is enough for the wind bend: 6 vertices, 4 triangles.
	quad.subdivide_width = 0
	quad.subdivide_depth = 1
	quad.center_offset = Vector3(0.0, 0.2, 0.0)
	return quad
