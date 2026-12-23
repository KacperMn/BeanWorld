@tool
class_name WorldDefinition
extends Resource
## Everything that makes a generated world what it is, and nothing about how a client draws it
## (that is VideoSettings). The same definition always generates the same world. Three levels:
## - Terrain: the ground's shape and biomes (TerrainGenerator).
## - Decorators: what covers the ground as part of the terrain (grass). They follow the terrain
##   and keep clear of contents' footprints.
## - Contents: things standing in the world (trees now; things placed in play later). Generated
##   from the terrain, but separate from it, and able to affect it through footprints (see
##   WorldContents and ContentFootprint).
## Each level's resources emit their own `changed`; GameWorld rebuilds only what depends on
## the one that changed. This resource's own `changed` fires when the seed or size changes or a
## level's resource is swapped.

@export_tool_button("Roll new seed") var roll_button: Callable = roll_new_seed

@export_group("World")
## Single source of all randomness. Every noise's own seed field is overridden by it.
@export var world_seed: int = 0:
	set(v):
		world_seed = v
		emit_changed()

## Side length of the square world in metres.
@export_range(256.0, 4096.0, 16.0, "suffix:m") var size: float = 1024.0:
	set(v):
		size = v
		emit_changed()

@export_group("Terrain")
## The ground: island shape, plates, mountains and biomes (their relief, colours and which
## vegetation grows in them). Created automatically if left empty.
@export var terrain: TerrainGenerator:
	set(v):
		terrain = v
		emit_changed()

@export_group("Decorators")
## Grass over the ground. Leave empty for none.
@export var grass: GrassScatter:
	set(v):
		grass = v
		emit_changed()

@export_group("Contents")
## Trees: where they grow, how they look and their gameplay entity. Leave empty for none.
@export var trees: TreeScatter:
	set(v):
		trees = v
		emit_changed()


func roll_new_seed() -> void:
	world_seed = randi()


## Prepares the terrain for sampling (see TerrainGenerator.prepare()). Call after any change
## to the terrain, seed or size.
func prepare() -> void:
	if terrain == null:
		terrain = TerrainGenerator.new()
	terrain.prepare(world_seed, size)
