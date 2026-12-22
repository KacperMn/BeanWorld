@tool
class_name TreeScatter
extends Resource
## Where trees grow and how they are drawn. TerrainTrees scatters them over the whole island in
## square cells, straight from the terrain generator, so trees exist out to the horizon at any
## ground detail. scatter() is a pure function of its inputs and runs on worker threads, on a
## private copy prepared by prepare().
##
## Candidate spots sit on a jittered grid (spacing), so trunks never crowd. Density per biome,
## groves, height and slope decide which spots get a tree, the species weights which tree.
## Each spot keeps its index, so a tree's id (cell x, cell z, spot) is the same every run.

## The kinds of trees. Each species brings one or more models.
@export var species: Array[TreeSpecies] = []:
	set(v):
		for s: TreeSpecies in species:
			TerrainUtils.unwatch(s, emit_changed)
		species = v
		for s: TreeSpecies in species:
			TerrainUtils.watch(s, emit_changed)
		emit_changed()

## Material for the tree models: trees/tree.gdshader (tree_material.tres). TerrainTrees gives
## every model surface its own copy with the species' textures and the terrain's colours.
@export var material: ShaderMaterial:
	set(v):
		material = v
		emit_changed()

## Material for the far billboards: trees/tree_impostor.gdshader (tree_impostor_material.tres).
@export var impostor_material: ShaderMaterial:
	set(v):
		impostor_material = v
		emit_changed()

## Side of one scatter cell in metres. Near the focus each cell is a few MultiMeshes.
@export_range(32.0, 256.0, 16.0, "suffix:m") var cell_size: float = 64.0:
	set(v):
		cell_size = v
		emit_changed()

@export_group("Density")
## Distance between candidate spots in metres, rounded so a whole number fits in a cell.
@export_range(2.0, 32.0, 0.5, "suffix:m") var spacing: float = 7.0:
	set(v):
		spacing = v
		emit_changed()

## Random offset of each spot, as a share of spacing. 0 = trees in rows.
@export_range(0.0, 1.0, 0.01) var jitter: float = 0.8:
	set(v):
		jitter = v
		emit_changed()

## Share of spots with a tree on the plains, before groves, height and slope.
@export_range(0.0, 1.0, 0.01) var plains_density: float = 0.1:
	set(v):
		plains_density = v
		emit_changed()

## Share of spots with a tree in the magic forest (biome weight r).
@export_range(0.0, 1.0, 0.01) var forest_density: float = 0.6:
	set(v):
		forest_density = v
		emit_changed()

## Share of spots with a tree in the frostlands (biome weight g).
@export_range(0.0, 1.0, 0.01) var frost_density: float = 0.4:
	set(v):
		frost_density = v
		emit_changed()

@export_group("Groves")
## 0 = trees spread evenly, 1 = trees only in groves with open land between.
@export_range(0.0, 1.0, 0.01) var grove_contrast: float = 0.7:
	set(v):
		grove_contrast = v
		emit_changed()

## Size of the groves (noise wavelength) in metres. Overrides the noise's own frequency.
@export_range(20.0, 2000.0, 10.0, "suffix:m") var grove_size: float = 180.0:
	set(v):
		grove_size = v
		emit_changed()

## Grove pattern. Created automatically if left empty; seeded from the world seed.
@export var grove_noise: FastNoiseLite:
	set(v):
		grove_noise = TerrainUtils.rewatch(grove_noise, v, emit_changed)
		emit_changed()

@export_group("Placement")
## Trees start growing this high above the water (y = 0), so beaches stay open.
@export_range(0.0, 40.0, 0.1, "suffix:m") var min_height: float = 3.0:
	set(v):
		min_height = v
		emit_changed()

## Steepest ground with full density, in degrees.
@export_range(0.0, 90.0, 1.0) var full_slope: float = 20.0:
	set(v):
		full_slope = v
		emit_changed()

## Steepest ground with any trees, in degrees.
@export_range(0.0, 90.0, 1.0) var max_slope: float = 32.0:
	set(v):
		max_slope = v
		emit_changed()

## Trees are sunk this far into the ground, so their foot never floats where the ground mesh
## is coarser than the terrain.
@export_range(0.0, 2.0, 0.01, "suffix:m") var sink: float = 0.3:
	set(v):
		sink = v
		emit_changed()

@export_group("Distance")
## Trees are drawn as models within this distance of the focus, as billboards beyond.
@export_range(16.0, 1024.0, 1.0, "suffix:m") var mesh_distance: float = 180.0:
	set(v):
		mesh_distance = v
		emit_changed()

## Width of the dithered crossfade from model to billboard, in metres.
@export_range(0.0, 128.0, 1.0, "suffix:m") var lod_fade: float = 30.0:
	set(v):
		lod_fade = v
		emit_changed()

## Models cast shadows within this distance (by cell).
@export_range(0.0, 1024.0, 1.0, "suffix:m") var shadow_distance: float = 100.0:
	set(v):
		shadow_distance = v
		emit_changed()

## Shadows come from cheap stand-ins (bark plus a few opaque blobs for the foliage, see
## TreeSpecies.Model.shadow_mesh) instead of the leaf cards. Alpha-tested leaves drawn into
## every shadow cascade are the costliest part of trees; off gives exact leaf shadows.
@export var shadow_proxies: bool = true:
	set(v):
		shadow_proxies = v
		emit_changed()

## Billboards are drawn out to this distance, fading over its last tenth.
@export_range(256.0, 16384.0, 16.0, "suffix:m") var max_distance: float = 6000.0:
	set(v):
		max_distance = v
		emit_changed()

@export_group("Impostors")
## Views baked around each model. More turn more smoothly, at more texture memory.
@export_range(4, 16, 1) var frames: int = 8:
	set(v):
		frames = v
		emit_changed()

## Pixel size of one baked view.
@export_range(32, 512, 16) var frame_resolution: int = 128:
	set(v):
		frame_resolution = v
		emit_changed()

@export_group("Gameplay")
## Put over every tree near the focus at runtime (never in the editor), for collision and
## health; the tree stays drawn by its MultiMesh. Its root needs TreeEntity's configure().
## Leave empty for none.
@export var entity_scene: PackedScene:
	set(v):
		entity_scene = v
		emit_changed()

## Trees within this distance of the focus get an entity.
@export_range(0.0, 256.0, 1.0, "suffix:m") var entity_radius: float = 40.0:
	set(v):
		entity_radius = v
		emit_changed()

## Grass keeps this far from trunks, in metres from the bark.
@export_range(0.0, 8.0, 0.05, "suffix:m") var grass_clearing: float = 0.4:
	set(v):
		grass_clearing = v
		emit_changed()


## Floats per tree in a MultiMesh buffer: a 3D transform (12), then custom data (4).
## Models: rgb = leaf colour (linear), a = biome index + random 0..1.
## Billboards: rgb the same, a = model index * 4 + biome index (atlas row, bark tint).
const STRIDE: int = 16

## Floats per tree in CellData.trees: x, y, z (foot, terrain space), model index, scale,
## angle, spot index, biome index (0 plains, 1 magic forest, 2 frostlands), leaf r, g, b.
const RECORD: int = 11

## Per-tree leaf brightness spread around the picked palette colour (0.12 = +-12%).
const LEAF_VARIATION: float = 0.12


## One cell's trees, made by scatter().
class CellData extends RefCounted:
	var meshes: Dictionary = {} ## Model index -> MultiMesh buffer, positions in terrain space.
	var impostors: PackedFloat32Array = PackedFloat32Array() ## Billboard buffer, every model.
	var trees: PackedFloat32Array = PackedFloat32Array() ## RECORD floats per tree.
	var count: int = 0
	var min_y: float = INF ## Lowest foot.
	var max_y: float = -INF ## Highest foot.
	var reach: float = 0.0 ## Farthest crown reach from a foot, metres.
	var top: float = 0.0 ## Tallest tree, metres.


# Set by prepare(), read by the workers.
var _models: Array[TreeSpecies.Model] = []
var _model_species: PackedInt32Array = PackedInt32Array() ## Per model: index in `species`.
var _species_first: PackedInt32Array = PackedInt32Array() ## Per species: its first model.
var _species_count: PackedInt32Array = PackedInt32Array() ## Per species: number of models.
var _species_weights: PackedVector3Array = PackedVector3Array() ## Plains, forest, frost.
var _species_scale: PackedVector3Array = PackedVector3Array() ## Size, min scale, max scale.
var _species_heights: PackedVector2Array = PackedVector2Array() ## Min, max height.
var _leaf_tables: Array = [] ## Per biome: [linear colours, cumulative weights] (WorldPalette).
var _seed: int = 0


## Seeds the grove noise, measures every model and takes the leaf colours of `palette` (a
## default one if null). Call on the main thread, on the private copy handed to the workers.
func prepare(world_seed: int, palette: WorldPalette = null) -> void:
	_leaf_tables = (palette if palette else WorldPalette.new()).get_leaf_tables()
	if grove_noise == null:
		grove_noise = TerrainUtils.make_noise(grove_size, 2, 0.5)
	TerrainUtils.seed_noise(grove_noise, TerrainUtils.sub_seed(world_seed, TerrainUtils.Stream.TREE_GROVES))
	TerrainUtils.set_wavelength(grove_noise, grove_size)
	_seed = TerrainUtils.sub_seed(world_seed, TerrainUtils.Stream.TREES)

	_models.clear()
	_model_species.clear()
	_species_first.clear()
	_species_count.clear()
	_species_weights.clear()
	_species_scale.clear()
	_species_heights.clear()
	for k: int in species.size():
		var s: TreeSpecies = species[k]
		_species_first.append(_models.size())
		if s:
			for scene: PackedScene in s.models:
				var model: TreeSpecies.Model = TreeSpecies.measure(scene)
				if model:
					_models.append(model)
					_model_species.append(k)
			_species_weights.append(Vector3(s.plains_weight, s.forest_weight, s.frost_weight))
			_species_scale.append(Vector3(s.size, s.min_scale, s.max_scale))
			_species_heights.append(Vector2(s.min_height, s.max_height))
		else:
			_species_weights.append(Vector3.ZERO)
			_species_scale.append(Vector3.ONE)
			_species_heights.append(Vector2.ZERO)
		_species_count.append(_models.size() - _species_first[k])


## Every measured model, in the order of the model indices (prepared copies only).
func get_models() -> Array[TreeSpecies.Model]:
	return _models


## The species a model belongs to (prepared copies only).
func get_model_species(model: int) -> TreeSpecies:
	return species[_model_species[model]]


## Spots per cell side.
func spots_per_side() -> int:
	return maxi(1, roundi(cell_size / spacing))


## Farthest a grass clearing reaches from a foot, metres (prepared copies only).
func get_max_clearing() -> float:
	var trunk: float = 0.0
	for model: int in _models.size():
		var scale: Vector3 = _species_scale[_model_species[model]]
		trunk = maxf(trunk, _models[model].trunk * scale.x * maxf(scale.y, scale.z))
	return trunk + grass_clearing


## Radius of the trunk of a tree from CellData.trees, metres.
func get_trunk_radius(model: int, scale: float) -> float:
	return _models[model].trunk * scale


## The trees of the cell with corner `origin` (terrain space) and grid position `key`.
## Samples `generator` (a private prepared copy); pure, so it runs on any thread.
func scatter(generator: TerrainGenerator, key: Vector2i, origin: Vector2) -> CellData:
	var data: CellData = CellData.new()
	if _models.is_empty():
		return data
	var rng: RandomNumberGenerator = RandomNumberGenerator.new()
	rng.seed = hash([_seed, key.x, key.y])
	var per_side: int = spots_per_side()
	var step: float = cell_size / per_side
	var full_cos: float = cos(deg_to_rad(full_slope))
	var max_cos: float = cos(deg_to_rad(maxf(max_slope, full_slope + 0.01)))
	var top_density: float = maxf(plains_density, maxf(forest_density, frost_density))
	var slope_step: float = 2.0
	var species_count: int = _species_first.size()
	var chances: PackedFloat32Array = PackedFloat32Array()
	chances.resize(species_count)

	for j: int in per_side:
		for i: int in per_side:
			# Every spot draws the same numbers whatever happens to it, so one spot's fate
			# never shifts another's.
			var jx: float = rng.randf()
			var jz: float = rng.randf()
			var keep: float = rng.randf()
			var angle: float = rng.randf() * TAU
			var grow: float = rng.randf()
			var pick: float = rng.randf()
			var pick_model: float = rng.randf()
			var pick_biome: float = rng.randf()
			var pick_leaf: float = rng.randf()
			var leaf_shade: float = rng.randf()

			var x: float = origin.x + (i + 0.5 + (jx - 0.5) * jitter) * step
			var z: float = origin.y + (j + 0.5 + (jz - 0.5) * jitter) * step
			var grove: float = 1.0
			if grove_contrast > 0.0:
				var g: float = smoothstep(0.35, 0.65, TerrainUtils.unit(grove_noise.get_noise_2d(x, z)))
				grove = lerpf(1.0, g, grove_contrast)
			# Cheap rejection before the costly terrain sample.
			if keep >= top_density * grove:
				continue

			var plate: Vector4 = generator.plates.sample(x, z)
			var weights: Color = generator.biomes.get_weights_from(plate)
			var inland: float = generator.island.get_inland(x, z)
			var mountain: float = generator.mountains.get_height_from(x, z, plate)
			var h: float = generator.get_height_from(x, z, weights, inland, mountain)
			var plains: float = maxf(0.0, 1.0 - weights.r - weights.g)
			var p: float = plains * plains_density + weights.r * forest_density + weights.g * frost_density
			p *= grove * smoothstep(min_height, min_height + 1.0, h)
			if keep >= p:
				continue
			var dx: float = (generator.get_height(x + slope_step, z) - h) / slope_step
			var dz: float = (generator.get_height(x, z + slope_step) - h) / slope_step
			var up: float = 1.0 / sqrt(1.0 + dx * dx + dz * dz)
			p *= smoothstep(max_cos, full_cos, up)
			if keep >= p:
				continue

			# Which species: weights blended by biome, within each one's height range.
			var total: float = 0.0
			for k: int in species_count:
				var chance: float = 0.0
				var heights: Vector2 = _species_heights[k]
				if _species_count[k] > 0 and h >= heights.x and h <= heights.y:
					var w: Vector3 = _species_weights[k]
					chance = plains * w.x + weights.r * w.y + weights.g * w.z
				chances[k] = chance
				total += chance
			if total <= 0.0:
				continue
			var target: float = pick * total
			var chosen: int = -1
			for k: int in species_count:
				if chances[k] <= 0.0:
					continue
				chosen = k
				target -= chances[k]
				if target < 0.0:
					break
			var model: int = _species_first[chosen] + mini(floori(pick_model * _species_count[chosen]),
					_species_count[chosen] - 1)
			var scale_range: Vector3 = _species_scale[chosen]
			var scale: float = scale_range.x * lerpf(scale_range.y, scale_range.z, grow)
			var foot_y: float = h - sink
			# Leaf colour: a biome drawn by its weight here (so borders mix), then one of its
			# palette's colours by weight.
			var biome_weights: Vector3 = Vector3(plains, weights.r, weights.g)
			var biome_target: float = pick_biome * (biome_weights.x + biome_weights.y + biome_weights.z)
			var biome: int = 0
			while biome < 2 and biome_target >= biome_weights[biome]:
				biome_target -= biome_weights[biome]
				biome += 1
			var leaf: Color = _pick_leaf(biome, pick_leaf) * (1.0 + (leaf_shade * 2.0 - 1.0) * LEAF_VARIATION)

			data.trees.append_array([x, foot_y, z, model, scale, angle, j * per_side + i,
					biome, leaf.r, leaf.g, leaf.b])
			data.count += 1
			data.min_y = minf(data.min_y, foot_y)
			data.max_y = maxf(data.max_y, foot_y)
			data.reach = maxf(data.reach, _models[model].crown * scale)
			data.top = maxf(data.top, _models[model].height * scale)

	_build_buffers(data)
	return data


## Fills the model and billboard buffers from the tree records.
func _build_buffers(data: CellData) -> void:
	var models: Dictionary = {}
	for n: int in data.count:
		models[int(data.trees[n * RECORD + 3])] = true
	for model: int in models:
		var buffer: PackedFloat32Array = PackedFloat32Array()
		var fix: Transform3D = _models[model].fix
		for n: int in data.count:
			var r: int = n * RECORD
			if int(data.trees[r + 3]) != model:
				continue
			var place: Transform3D = _placement(data.trees, r, 1.0)
			buffer.append_array(_row(place * fix, Color(data.trees[r + 8], data.trees[r + 9],
					data.trees[r + 10], data.trees[r + 7] + fmod(data.trees[r + 6] * 0.618034, 1.0) * 0.999)))
		data.meshes[model] = buffer

	var impostors: PackedFloat32Array = PackedFloat32Array()
	for n: int in data.count:
		var r: int = n * RECORD
		var model: int = int(data.trees[r + 3])
		impostors.append_array(_row(_placement(data.trees, r, _models[model].frame_size),
				Color(data.trees[r + 8], data.trees[r + 9], data.trees[r + 10], model * 4 + data.trees[r + 7])))
	data.impostors = impostors


## A linear leaf colour of biome `biome`'s palette, for `pick` (0..1).
func _pick_leaf(biome: int, pick: float) -> Color:
	var table: Array = _leaf_tables[biome]
	var colors: PackedColorArray = table[0]
	var cumulative: PackedFloat32Array = table[1]
	for i: int in cumulative.size():
		if pick < cumulative[i]:
			return colors[i]
	return colors[colors.size() - 1]


## Foot, turn and size of the tree at record offset `r`, times `size`.
static func _placement(trees: PackedFloat32Array, r: int, size: float) -> Transform3D:
	var basis: Basis = Basis(Vector3.UP, trees[r + 5]).scaled(Vector3.ONE * trees[r + 4] * size)
	return Transform3D(basis, Vector3(trees[r], trees[r + 1], trees[r + 2]))


## One MultiMesh buffer entry (see STRIDE).
static func _row(xf: Transform3D, custom: Color) -> PackedFloat32Array:
	var b: Basis = xf.basis
	var o: Vector3 = xf.origin
	return PackedFloat32Array([b.x.x, b.y.x, b.z.x, o.x, b.x.y, b.y.y, b.z.y, o.y,
			b.x.z, b.y.z, b.z.z, o.z, custom.r, custom.g, custom.b, custom.a])
