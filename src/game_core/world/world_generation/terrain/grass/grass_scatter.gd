@tool
class_name GrassScatter
extends ScatterSettings
## The world's grass: where it grows and what it looks like (a decorator, see WorldDefinition).
## How far and how densely a client draws it is in VideoSettings. TerrainGrass scatters it in
## square cells near the focus, on full-detail tiles only, using the tile's own height grid, so blades sit exactly
## on the rendered surface. scatter() is a pure function of its inputs and runs on worker
## threads, on a private copy prepared by prepare(). Slope limits and patches (clusters) come
## from ScatterSettings, the coverage in each biome from Biome.grass_coverage.
## Grass grows where the terrain's sand band ends (the terrain material's sea_level,
## sand_height and sand_softness), so it never stands on the beach.

## Side length of one grass cell (one MultiMesh) in metres, rounded so cells evenly fill a
## full-detail tile. Smaller cells cull tighter (off-screen and distance) at the cost of more
## draw calls.
const CELL_SIZE: float = 16.0

# Each blade's buffer entry (ScatterSettings.FLOATS_PER_INSTANCE) has the custom data:
# r, g = biome weights (as the terrain's vertex colour, see BiomeMap), b = unused,
# a = rank: (index + 0.5) / count.
# Blades are stored in random order, so the first n of them are an even random thinning.

## Blade meshes from finest to coarsest, one per distance band: within
## VideoSettings.grass_full_density_radius,
## then each doubling of the distance (16, 32, 64 m... by default). The last one serves every
## band beyond, so one mesh = the same mesh everywhere. Keep them as tall as each other, with
## the origin at the blade's foot. Left empty: quads trimmed to the material's blade texture,
## with 3, 2, 1 and 0 horizontal splits (more splits bend more smoothly in the wind).
@export var blade_meshes: Array[Mesh] = []:
	set(v):
		blade_meshes = v
		emit_changed()

## Material for the blades: grass/terrain_grass.gdshader (terrain_grass_material.tres).
## TerrainGrass draws with a private copy that gets the terrain's colour settings, so blades
## are coloured like the ground, and the client's distance settings (VideoSettings).
@export var material: Material:
	set(v):
		material = v
		emit_changed()

## Candidate blades per square metre, before coverage, slope and patch thinning.
@export_range(0.0, 40.0, 0.1) var density: float = 3.0:
	set(v):
		density = v
		emit_changed()

@export_group("Blades")
## Each blade's height is picked at random between these, in metres, whatever the mesh's size.
@export_range(0.05, 4.0, 0.01, "suffix:m") var min_blade_height: float = 0.7:
	set(v):
		min_blade_height = v
		emit_changed()

@export_range(0.05, 4.0, 0.01, "suffix:m") var max_blade_height: float = 1.1:
	set(v):
		max_blade_height = v
		emit_changed()

@export_group("Placement")
## Grass keeps this far from contents' footprints (tree trunks, buildings), in metres.
@export_range(0.0, 8.0, 0.05, "suffix:m") var content_gap: float = 0.4:
	set(v):
		content_gap = v
		emit_changed()


## The ground one cell is scattered on: a full-detail tile's vertex grids (side x side,
## row-major). Copied from the tile on the main thread, so workers never touch the tile.
class Ground extends RefCounted:
	var heights: PackedFloat32Array
	var colors: PackedColorArray ## Biome weights.
	var corner: Vector2 ## World position of vertex (0, 0), in the terrain's space.
	var side: int = 0
	var spacing: float = 1.0

	func _init(tile: TerrainTile) -> void:
		heights = tile.heights
		colors = tile.colors
		corner = tile.corner
		side = tile.quads_per_side + 1
		spacing = tile.size / tile.quads_per_side


# Set by prepare(), read by the workers.
var _mesh_height: float = GrassBladeMeshes.QUAD_SIZE ## Height of the blade mesh before scaling.
var _default_meshes: Array[Mesh] = []


## Takes each biome's grass coverage, seeds the patch noise and takes the height band where grass fades in (the terrain's sand
## band, fading out over the same heights). Call on the main thread, on the private copy
## handed to the workers (duplicate_for_workers()), after fit_default_meshes().
func prepare(world_seed: int, biome_map: BiomeMap, grow_start: float, grow_full: float) -> void:
	_prepare_scatter(world_seed, biome_map, WorldUtils.Stream.GRASS, 24.0, grow_start, grow_full)
	# Default meshes may be trimmed to the visible part of the blade texture, so they're
	# measured by the quad they were cut from.
	var finest: Mesh = get_blade_mesh(0)
	_mesh_height = finest.get_aabb().size.y if blade_meshes.has(finest) else GrassBladeMeshes.QUAD_SIZE
	_mesh_height = maxf(_mesh_height, 0.01)


func _get_biome_coverage(biome: Biome) -> float:
	return biome.grass_coverage


## Cells per full-detail tile side (see CELL_SIZE).
static func cells_per_tile(tile_size: float) -> int:
	return maxi(1, roundi(tile_size / CELL_SIZE))


## One cell's blades, as a MultiMesh buffer (see FLOATS_PER_INSTANCE; positions relative to
## `cell_origin`). `density_scale` is the client's share of `density` drawn
## (VideoSettings.grass_density_scale). No blade grows within content_gap of `footprints`
## (ContentFootprint, read only). Returns [buffer, count, min y, max y].
func scatter(cell_origin: Vector2, size: float, ground: Ground, rng_seed: int, density_scale: float,
		footprints: Array[ContentFootprint]) -> Array:
	var rng: RandomNumberGenerator = RandomNumberGenerator.new()
	rng.seed = rng_seed
	var candidate_count: int = roundi(density * density_scale * size * size)
	var buffer: PackedFloat32Array = PackedFloat32Array()
	buffer.resize(candidate_count * FLOATS_PER_INSTANCE)
	var count: int = 0
	var min_y: float = INF
	var max_y: float = -INF

	var side: int = ground.side
	var spacing: float = ground.spacing
	var heights: PackedFloat32Array = ground.heights

	for _candidate: int in candidate_count:
		var x: float = cell_origin.x + rng.randf() * size
		var z: float = cell_origin.y + rng.randf() * size
		var keep_roll: float = rng.randf()
		var angle: float = rng.randf() * TAU
		var scale: float = rng.randf_range(min_blade_height, max_blade_height) / _mesh_height

		if not footprints.is_empty() and ContentFootprint.any_contains(footprints, Vector2(x, z), content_gap):
			continue

		# Locate the mesh triangle under the point (each quad is split from top-right to
		# bottom-left, see TerrainTileBuilder._build_indices) and interpolate on it, so the
		# foot sits on the rendered surface.
		var grid_x: float = (x - ground.corner.x) / spacing
		var grid_z: float = (z - ground.corner.y) / spacing
		var quad_x: int = clampi(floori(grid_x), 0, side - 2)
		var quad_z: int = clampi(floori(grid_z), 0, side - 2)
		var in_quad_x: float = clampf(grid_x - quad_x, 0.0, 1.0)
		var in_quad_z: float = clampf(grid_z - quad_z, 0.0, 1.0)
		var top_left: int = quad_z * side + quad_x
		var height_top_left: float = heights[top_left]
		var height_top_right: float = heights[top_left + 1]
		var height_bottom_left: float = heights[top_left + side]
		var height_bottom_right: float = heights[top_left + side + 1]
		var foot_y: float
		var rise_x: float # Height change across one quad, along x and z.
		var rise_z: float
		if in_quad_x + in_quad_z <= 1.0:
			rise_x = height_top_right - height_top_left
			rise_z = height_bottom_left - height_top_left
			foot_y = height_top_left + rise_x * in_quad_x + rise_z * in_quad_z
		else:
			rise_x = height_bottom_right - height_bottom_left
			rise_z = height_bottom_right - height_top_right
			foot_y = height_bottom_right - rise_x * (1.0 - in_quad_x) - rise_z * (1.0 - in_quad_z)

		# Chance to grow: slope and height first (cheap), then biome coverage and patches.
		var normal_y: float = 1.0 / sqrt(1.0 + (rise_x * rise_x + rise_z * rise_z) / (spacing * spacing))
		var grow_chance: float = get_slope_factor(normal_y) * get_height_factor(foot_y)
		if grow_chance <= keep_roll:
			continue
		# Biome weights of the nearest vertex.
		var weights: Color = ground.colors[top_left + roundi(in_quad_z) * side + roundi(in_quad_x)]
		grow_chance *= get_coverage(weights) * get_cluster_factor(x, z)
		if grow_chance <= keep_roll:
			continue

		# Rotation about Y and uniform scale; the origin is relative to the cell. The rank (a)
		# is filled in below, once the count is known.
		var blade_transform: Transform3D = Transform3D(Basis(Vector3.UP, angle).scaled(Vector3.ONE * scale),
				Vector3(x - cell_origin.x, foot_y, z - cell_origin.y))
		write_instance(buffer, count * FLOATS_PER_INSTANCE, blade_transform, Color(weights.r, weights.g, 0.0, 0.0))
		count += 1
		min_y = minf(min_y, foot_y)
		max_y = maxf(max_y, foot_y)

	buffer.resize(count * FLOATS_PER_INSTANCE)
	for blade: int in count:
		buffer[blade * FLOATS_PER_INSTANCE + 15] = (blade + 0.5) / count
	return [buffer, count, min_y, max_y]


## The blade mesh for distance band `band` (see band_at()): from blade_meshes, else a default
## quad standing on its origin. Keep meshes low-poly: every vertex runs the grass vertex
## shader for every blade. Main thread only (default meshes are made lazily).
func get_blade_mesh(band: int) -> Mesh:
	for coarser: int in range(mini(band, blade_meshes.size() - 1), -1, -1):
		if blade_meshes[coarser]:
			return blade_meshes[coarser]
	if _default_meshes.is_empty():
		_default_meshes = GrassBladeMeshes.make_plain()
	return _default_meshes[clampi(band, 0, _default_meshes.size() - 1)]


## Trims the default blade meshes to the blade texture (see GrassBladeMeshes.make_fitted()).
## Main thread only. Falls back to plain quads if the texture can't be read.
func fit_default_meshes(shape: Texture2D, tiles: int, threshold: float) -> void:
	_default_meshes = GrassBladeMeshes.make_fitted(shape, tiles, threshold)
