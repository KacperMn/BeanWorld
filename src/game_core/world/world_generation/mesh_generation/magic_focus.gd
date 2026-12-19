@tool
class_name MagicFocus
extends Resource

## One focal point of magic. Its position is chosen by terrain.gd, not set here.
enum Biome { MAGIC_FOREST, FROSTLANDS }

@export var biome: Biome = Biome.MAGIC_FOREST:
	set(v):
		biome = v
		emit_changed()

## Distance at which the biome influence has fully faded out.
@export_range(8.0, 128.0, 1.0) var radius := 48.0:
	set(v):
		radius = v
		emit_changed()

## Fraction of the radius that is 100% biome. The rest is the blend zone.
@export_range(0.0, 0.95, 0.05) var core := 0.4:
	set(v):
		core = v
		emit_changed()

@export_range(0.0, 1.0, 0.05) var strength := 1.0:
	set(v):
		strength = v
		emit_changed()