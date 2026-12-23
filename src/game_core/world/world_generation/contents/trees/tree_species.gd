@tool
class_name TreeSpecies
extends Resource
## One kind of tree: a few model variants sharing textures, size and the heights they grow at.
## Which biomes it grows in, and how often, is up to each Biome (Biome.tree_species); its leaf
## colours come from the biome's palette too. Models are used as imported, whatever their
## export transform: TreeModel.measure() finds each one's trunk foot, height and crown, and
## TreeLayer places it by that.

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

## Bark texture, used on every surface that isn't foliage.
@export var trunk_texture: Texture2D:
	set(v):
		trunk_texture = v
		emit_changed()

@export_group("Size")
## Each tree is scaled by a random value between these, relative to its model's own size.
@export_range(0.1, 4.0, 0.05) var min_scale: float = 0.85:
	set(v):
		min_scale = v
		emit_changed()

@export_range(0.1, 4.0, 0.05) var max_scale: float = 1.15:
	set(v):
		max_scale = v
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
