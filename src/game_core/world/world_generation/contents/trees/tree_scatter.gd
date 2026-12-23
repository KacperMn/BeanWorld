@tool
class_name TreeScatter
extends ScatterSettings
## The world's trees (contents, see WorldDefinition): where they grow, what they look like and
## their gameplay entity. How far and how detailed a client draws them is in VideoSettings.
## TreeLayer scatters them over the whole island in square cells, straight from the terrain
## generator, so trees exist out to the horizon at any ground detail. scatter() is a pure function of its inputs and runs on worker threads, on a
## private copy prepared by prepare().
##
## Candidate spots sit on a jittered grid (spacing), so trunks never crowd. Coverage per biome
## (Biome.tree_coverage), groves (clusters), height and slope decide which spots get a tree
## (see ScatterSettings); the biome's species weights (Biome.tree_species) decide which tree.
## Each spot keeps its index, so a tree's id (cell x, cell z, spot) is the same every run.
## Removed trees and trees under blocking footprints are left out afterwards on the main thread
## (filter_cell()), which also levels feet standing on flattened ground.

## Side of one scatter cell in metres. Fixed, because every tree's id depends on it. Near the
## focus each cell is a few MultiMeshes.
const CELL_SIZE: float = 64.0

# Custom data of each tree's MultiMesh buffer entry (ScatterSettings.FLOATS_PER_INSTANCE):
# Models: rgb = leaf colour (linear), a = biome index + random 0..1.
# Billboards: rgb the same, a = model index * 4 + biome index (atlas row, bark tint).

## A tree's record in CellData.trees: FLOATS_PER_TREE floats, at these offsets.
const TREE_X: int = 0 ## Foot position, terrain space.
const TREE_Y: int = 1
const TREE_Z: int = 2
const TREE_MODEL: int = 3 ## Model index (see get_models()).
const TREE_SCALE: int = 4
const TREE_ANGLE: int = 5 ## Turn about the vertical axis, radians.
const TREE_SPOT: int = 6 ## Spot index within the cell: part of the tree's id.
const TREE_BIOME: int = 7 ## Biome index (see BiomeMap) the leaf colour was picked from.
const TREE_LEAF_R: int = 8 ## Leaf colour, linear.
const TREE_LEAF_G: int = 9
const TREE_LEAF_B: int = 10
const FLOATS_PER_TREE: int = 11

## Per-tree leaf brightness spread around the picked palette colour (0.12 = +-12%).
const LEAF_VARIATION: float = 0.12

## Metres between the samples that measure the ground's slope under a tree.
const SLOPE_STEP: float = 2.0

## Material for the tree models: contents/trees/tree.gdshader (tree_material.tres). TreeLayer gives
## every model surface its own copy with the species' textures and the terrain's colours. Its
## crown, bark, alpha_cut and leaf_backlight settings are used by the billboards too.
@export var material: ShaderMaterial:
	set(v):
		material = v
		emit_changed()

## Material for the far billboards: contents/trees/tree_impostor.gdshader (tree_impostor_material.tres).
## Everything on it is set by TreeLayer.
@export var impostor_material: ShaderMaterial:
	set(v):
		impostor_material = v
		emit_changed()

@export_group("Spots")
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

@export_group("Placement")
## Trees start growing this high above the water (y = 0), so beaches stay open.
@export_range(0.0, 40.0, 0.1, "suffix:m") var min_height: float = 3.0:
	set(v):
		min_height = v
		emit_changed()

## Trees are sunk this far into the ground, so their foot never floats where the ground mesh
## is coarser than the terrain.
@export_range(0.0, 2.0, 0.01, "suffix:m") var sink_depth: float = 0.3:
	set(v):
		sink_depth = v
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


## One cell's trees, made by scatter().
class CellData extends RefCounted:
	var model_buffers: Dictionary = {} ## Model index -> MultiMesh buffer, positions in terrain space.
	var billboard_buffer: PackedFloat32Array = PackedFloat32Array() ## Every model.
	var trees: PackedFloat32Array = PackedFloat32Array() ## FLOATS_PER_TREE floats per tree (TREE_*).
	var count: int = 0
	var min_y: float = INF ## Lowest foot.
	var max_y: float = -INF ## Highest foot.
	var max_crown_radius: float = 0.0 ## Farthest crown reach from a foot, metres.
	var max_tree_height: float = 0.0 ## Tallest tree, metres.


# Set by prepare(), read by the workers.
var _models: Array[TreeModel] = []
var _species: Array[TreeSpecies] = [] ## Every species any biome grows, in order of first appearance.
var _model_species: PackedInt32Array = PackedInt32Array() ## Per model: index in _species.
var _species_first_model: PackedInt32Array = PackedInt32Array() ## Per species: index of its first model.
var _species_model_count: PackedInt32Array = PackedInt32Array() ## Per species: number of models.
## Per species, per biome index: its weight there (species * BiomeMap.MAX_BIOMES + biome).
var _species_biome_weights: PackedFloat64Array = PackedFloat64Array()
var _species_scale_range: PackedVector2Array = PackedVector2Array() ## Per species: min, max scale.
var _species_height_range: PackedVector2Array = PackedVector2Array() ## Per species: min, max height.
var _leaf_tables: Array = [] ## Per biome index: [linear colours, cumulative weights] (BiomePalette).
var _scatter_seed: int = 0


## Takes the biomes' tree coverage, species and leaf colours from `biome_map`, seeds the grove
## noise and measures every model. Call on the main thread, on the private copy handed to the
## workers (duplicate_for_workers()).
func prepare(world_seed: int, biome_map: BiomeMap) -> void:
	# Groves are about 180 m across by default; trees fade in over the metre above min_height.
	_prepare_scatter(world_seed, biome_map, WorldUtils.Stream.TREE_GROVES, 180.0, min_height, min_height + 1.0)
	_scatter_seed = WorldUtils.sub_seed(world_seed, WorldUtils.Stream.TREES)

	# Leaf colours per biome index; indices without a biome repeat the first (never picked).
	var biomes: Array[Biome] = biome_map.get_biome_list() if biome_map else ([Biome.new()] as Array[Biome])
	_leaf_tables.clear()
	for index: int in BiomeMap.MAX_BIOMES:
		_leaf_tables.append(biomes[index if index < biomes.size() else 0].get_palette().get_leaf_table())

	# Every species any biome grows, in order of first appearance.
	_species.clear()
	for biome: Biome in biomes:
		for kind: TreeSpecies in biome.tree_species:
			if kind and not _species.has(kind):
				_species.append(kind)

	_models.clear()
	_model_species.clear()
	_species_first_model.clear()
	_species_model_count.clear()
	_species_biome_weights.clear()
	_species_scale_range.clear()
	_species_height_range.clear()
	for species_index: int in _species.size():
		var kind: TreeSpecies = _species[species_index]
		_species_first_model.append(_models.size())
		for scene: PackedScene in kind.models:
			var model: TreeModel = TreeModel.measure(scene)
			if model:
				_models.append(model)
				_model_species.append(species_index)
		for index: int in BiomeMap.MAX_BIOMES:
			_species_biome_weights.append(biomes[index].get_species_weight(kind) if index < biomes.size() else 0.0)
		_species_scale_range.append(Vector2(kind.min_scale, kind.max_scale))
		_species_height_range.append(Vector2(kind.min_height, kind.max_height))
		_species_model_count.append(_models.size() - _species_first_model[species_index])


func _get_biome_coverage(biome: Biome) -> float:
	return biome.tree_coverage


## Groves have firm edges: the middle third of the noise is the border between grove and open
## land.
func _cluster_shape(noise_value: float) -> float:
	return smoothstep(0.35, 0.65, noise_value)


## Every measured model, in the order of the model indices (prepared copies only).
func get_models() -> Array[TreeModel]:
	return _models


## The species a model belongs to (prepared copies only).
func get_model_species(model: int) -> TreeSpecies:
	return _species[_model_species[model]]


## Spots per cell side.
func spots_per_side() -> int:
	return maxi(1, roundi(CELL_SIZE / spacing))


## Widest trunk radius any tree can have, metres (prepared copies only).
func get_max_trunk_radius() -> float:
	var widest: float = 0.0
	for model: int in _models.size():
		var scale_range: Vector2 = _species_scale_range[_model_species[model]]
		widest = maxf(widest, _models[model].trunk_radius * maxf(scale_range.x, scale_range.y))
	return widest


## Radius of the trunk of a tree from CellData.trees, metres.
func get_trunk_radius(model: int, scale: float) -> float:
	return _models[model].trunk_radius * scale


## The trees of the cell with corner `origin` (terrain space) and grid position `key`.
## Samples `generator` (a private prepared copy); pure, so it runs on any thread.
func scatter(generator: TerrainGenerator, key: Vector2i, origin: Vector2) -> CellData:
	var data: CellData = CellData.new()
	if _models.is_empty():
		return data
	var rng: RandomNumberGenerator = RandomNumberGenerator.new()
	rng.seed = hash([_scatter_seed, key.x, key.y])
	var per_side: int = spots_per_side()
	var spot_spacing: float = CELL_SIZE / per_side
	var highest_coverage: float = get_max_coverage()
	var species_count: int = _species_first_model.size()
	var species_chances: PackedFloat32Array = PackedFloat32Array()
	species_chances.resize(species_count)

	for spot_z: int in per_side:
		for spot_x: int in per_side:
			# Every spot draws the same numbers whatever happens to it, so one spot's fate
			# never shifts another's.
			var jitter_x_roll: float = rng.randf()
			var jitter_z_roll: float = rng.randf()
			var keep_roll: float = rng.randf()
			var angle: float = rng.randf() * TAU
			var scale_roll: float = rng.randf()
			var species_roll: float = rng.randf()
			var model_roll: float = rng.randf()
			var biome_roll: float = rng.randf()
			var leaf_roll: float = rng.randf()
			var leaf_shade_roll: float = rng.randf()

			var x: float = origin.x + (spot_x + 0.5 + (jitter_x_roll - 0.5) * jitter) * spot_spacing
			var z: float = origin.y + (spot_z + 0.5 + (jitter_z_roll - 0.5) * jitter) * spot_spacing
			var grove: float = get_cluster_factor(x, z)
			# Cheap rejection before the costly terrain sample.
			if keep_roll >= highest_coverage * grove:
				continue

			var terrain_sample: Color = generator.sample(x, z)
			var ground_y: float = terrain_sample.a
			# Weight of each biome index here (see BiomeMap).
			var base_weight: float = maxf(0.0, 1.0 - terrain_sample.r - terrain_sample.g)
			var grow_chance: float = get_coverage(terrain_sample) * grove * get_height_factor(ground_y)
			if keep_roll >= grow_chance:
				continue
			var slope_x: float = (generator.get_height(x + SLOPE_STEP, z) - ground_y) / SLOPE_STEP
			var slope_z: float = (generator.get_height(x, z + SLOPE_STEP) - ground_y) / SLOPE_STEP
			var normal_y: float = 1.0 / sqrt(1.0 + slope_x * slope_x + slope_z * slope_z)
			grow_chance *= get_slope_factor(normal_y)
			if keep_roll >= grow_chance:
				continue

			# Which species: weights blended by biome, within each one's height range.
			var total_chance: float = 0.0
			for species_index: int in species_count:
				var chance: float = 0.0
				var height_range: Vector2 = _species_height_range[species_index]
				if _species_model_count[species_index] > 0 and ground_y >= height_range.x \
						and ground_y <= height_range.y:
					var weights_at: int = species_index * BiomeMap.MAX_BIOMES
					chance = base_weight * _species_biome_weights[weights_at] \
							+ terrain_sample.r * _species_biome_weights[weights_at + 1] \
							+ terrain_sample.g * _species_biome_weights[weights_at + 2]
				species_chances[species_index] = chance
				total_chance += chance
			if total_chance <= 0.0:
				continue
			var remaining: float = species_roll * total_chance
			var chosen: int = -1
			for species_index: int in species_count:
				if species_chances[species_index] <= 0.0:
					continue
				chosen = species_index
				remaining -= species_chances[species_index]
				if remaining < 0.0:
					break
			var model: int = _species_first_model[chosen] \
					+ mini(floori(model_roll * _species_model_count[chosen]), _species_model_count[chosen] - 1)
			var scale_range: Vector2 = _species_scale_range[chosen]
			var scale: float = lerpf(scale_range.x, scale_range.y, scale_roll)
			var foot_y: float = ground_y - sink_depth
			# Leaf colour: a biome drawn by its weight here (so borders mix), then one of its
			# palette's colours by weight.
			var biome_weights_here: Vector3 = Vector3(base_weight, terrain_sample.r, terrain_sample.g)
			var biome_remaining: float = biome_roll * (biome_weights_here.x + biome_weights_here.y + biome_weights_here.z)
			var biome: int = 0
			while biome < 2 and biome_remaining >= biome_weights_here[biome]:
				biome_remaining -= biome_weights_here[biome]
				biome += 1
			var leaf: Color = _pick_leaf(biome, leaf_roll) * (1.0 + (leaf_shade_roll * 2.0 - 1.0) * LEAF_VARIATION)

			# In TREE_* order.
			_add_tree(data, [x, foot_y, z, model, scale, angle, spot_z * per_side + spot_x,
					biome, leaf.r, leaf.g, leaf.b])

	_build_buffers(data)
	return data


## The trees of `scattered` without the spots in `excluded`, with feet levelled by the
## flattening footprints in `flatten` (ContentFootprint). Main thread or worker.
func filter_cell(scattered: CellData, excluded: Dictionary[int, bool], flatten: Array[ContentFootprint]) -> CellData:
	var data: CellData = CellData.new()
	var trees: PackedFloat32Array = scattered.trees
	for tree: int in scattered.count:
		var record: int = tree * FLOATS_PER_TREE
		if excluded.has(int(trees[record + TREE_SPOT])):
			continue
		var values: PackedFloat32Array = trees.slice(record, record + FLOATS_PER_TREE)
		if not flatten.is_empty():
			var foot: Vector2 = Vector2(values[TREE_X], values[TREE_Z])
			var ground_y: float = values[TREE_Y] + sink_depth
			values[TREE_Y] = ContentFootprint.flatten_all(flatten, foot, ground_y) - sink_depth
		_add_tree(data, values)
	_build_buffers(data)
	return data


## Appends one tree record (TREE_* order) and widens the cell's bounds.
func _add_tree(data: CellData, values: Variant) -> void:
	data.trees.append_array(values)
	data.count += 1
	var record: int = data.trees.size() - FLOATS_PER_TREE
	var foot_y: float = data.trees[record + TREE_Y]
	var model: int = int(data.trees[record + TREE_MODEL])
	var scale: float = data.trees[record + TREE_SCALE]
	data.min_y = minf(data.min_y, foot_y)
	data.max_y = maxf(data.max_y, foot_y)
	data.max_crown_radius = maxf(data.max_crown_radius, _models[model].crown_radius * scale)
	data.max_tree_height = maxf(data.max_tree_height, _models[model].height * scale)


## Fills the model and billboard buffers from the tree records.
func _build_buffers(data: CellData) -> void:
	var trees: PackedFloat32Array = data.trees
	var used_models: Dictionary[int, int] = {} ## Model index -> trees using it.
	for tree: int in data.count:
		var used_model: int = int(trees[tree * FLOATS_PER_TREE + TREE_MODEL])
		used_models[used_model] = used_models.get(used_model, 0) + 1
	for model: int in used_models:
		var buffer: PackedFloat32Array = PackedFloat32Array()
		buffer.resize(used_models[model] * FLOATS_PER_INSTANCE)
		var written: int = 0
		var mesh_to_tree: Transform3D = _models[model].mesh_to_tree
		for tree: int in data.count:
			var record: int = tree * FLOATS_PER_TREE
			if int(trees[record + TREE_MODEL]) != model:
				continue
			# Custom a: biome index plus a per-tree random fraction (golden ratio of the spot).
			var biome_and_random: float = trees[record + TREE_BIOME] \
					+ fmod(trees[record + TREE_SPOT] * 0.618034, 1.0) * 0.999
			write_instance(buffer, written * FLOATS_PER_INSTANCE, _placement(trees, record, 1.0) * mesh_to_tree,
					_leaf_color(trees, record, biome_and_random))
			written += 1
		data.model_buffers[model] = buffer

	var billboards: PackedFloat32Array = PackedFloat32Array()
	billboards.resize(data.count * FLOATS_PER_INSTANCE)
	for tree: int in data.count:
		var record: int = tree * FLOATS_PER_TREE
		var model: int = int(trees[record + TREE_MODEL])
		var row_and_biome: float = model * 4 + trees[record + TREE_BIOME]
		write_instance(billboards, tree * FLOATS_PER_INSTANCE, _placement(trees, record, _models[model].frame_size),
				_leaf_color(trees, record, row_and_biome))
	data.billboard_buffer = billboards


## A linear leaf colour of biome `biome`'s palette, for `roll` (0..1).
func _pick_leaf(biome: int, roll: float) -> Color:
	var table: Array = _leaf_tables[biome]
	var colors: PackedColorArray = table[0]
	var cumulative: PackedFloat32Array = table[1]
	for i: int in cumulative.size():
		if roll < cumulative[i]:
			return colors[i]
	return colors[colors.size() - 1]


## Foot, turn and size of the tree record at offset `record`, scaled by `size`.
static func _placement(trees: PackedFloat32Array, record: int, size: float) -> Transform3D:
	var basis: Basis = Basis(Vector3.UP, trees[record + TREE_ANGLE]) \
			.scaled(Vector3.ONE * trees[record + TREE_SCALE] * size)
	return Transform3D(basis, Vector3(trees[record + TREE_X], trees[record + TREE_Y], trees[record + TREE_Z]))


## The leaf colour of the tree record at offset `record`, with `alpha` as custom data a.
static func _leaf_color(trees: PackedFloat32Array, record: int, alpha: float) -> Color:
	return Color(trees[record + TREE_LEAF_R], trees[record + TREE_LEAF_G], trees[record + TREE_LEAF_B], alpha)
