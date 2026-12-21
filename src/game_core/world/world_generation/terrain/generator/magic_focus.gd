@tool
class_name MagicFocus
extends Resource
## A biome and its landmark. The focus claims one tectonic plate for its biome and sits in
## the heart of that plate; BiomeMap picks the plate and the spot, not this resource.

## Also the vertex-colour channel the biome writes (r, g, b), so at most 3 biomes.
enum Biome { MAGIC_FOREST, FROSTLANDS }

@export var biome: Biome = Biome.MAGIC_FOREST:
	set(v):
		biome = v
		emit_changed()

## How strongly the biome shows across its plate (1 = fully).
@export_range(0.0, 1.0, 0.05) var strength: float = 1.0:
	set(v):
		strength = v
		emit_changed()
