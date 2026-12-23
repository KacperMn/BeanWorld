@tool
class_name Biome
extends Resource
## One biome: how its land is shaped, how it looks and what grows on it. BiomeMap gives every
## tectonic plate a biome (its base_biome, or one of the biomes that claim a plate); everything
## at a point blends between the biomes around it by the terrain's biome weights.
## Two kinds of change, so editing colours doesn't rebuild the whole terrain:
## - `changed` (relief, strength): reshapes the land, so Terrain rebuilds.
## - appearance_changed (palette, vegetation): only recolours and scatters grass and trees again.

## Emitted when the palette or vegetation changes (see above).
signal appearance_changed

enum ReliefShape {
	ROLLING, ## Round hills.
	RIDGED, ## Sharp crests.
}

## Colours of the ground, rock, sand, leaves and bark, and the sky and light over the biome.
@export var palette: BiomePalette:
	set(v):
		palette = WorldUtils.rewatch(palette, v, _emit_appearance_changed)
		_emit_appearance_changed()

@export_group("Relief")
## Height of the biome's own relief (BiomeMap.relief_noise) on top of the island's base relief.
## 0 keeps it as flat as the rest of the island. Biomes only ever add height.
@export_range(0.0, 64.0, 0.5, "suffix:m") var relief_height: float = 0.0:
	set(v):
		relief_height = v
		emit_changed()

@export var relief_shape: ReliefShape = ReliefShape.ROLLING:
	set(v):
		relief_shape = v
		emit_changed()

@export_group("Plate")
## How strongly the biome shows across a plate it claims (1 = fully). Not used for
## BiomeMap.base_biome, which fills the unclaimed plates.
@export_range(0.0, 1.0, 0.05) var strength: float = 1.0:
	set(v):
		strength = v
		emit_changed()

@export_group("Vegetation")
## Share of grass candidates (GrassScatter.density) that grow a blade here, before slope,
## height and patches thin them out. Above 1 keeps more where those thin the cover out.
@export_range(0.0, 2.0, 0.01) var grass_coverage: float = 1.0:
	set(v):
		grass_coverage = v
		_emit_appearance_changed()

## Share of tree spots (TreeScatter.spacing) that grow a tree here, before groves, height and
## slope.
@export_range(0.0, 2.0, 0.01) var tree_coverage: float = 0.1:
	set(v):
		tree_coverage = v
		_emit_appearance_changed()

## The trees growing here, each with how often it is picked against the others. Where biomes
## blend, so do their weights, so borders mix both biomes' trees.
@export var tree_species: Dictionary[TreeSpecies, float] = {}:
	set(v):
		for species: TreeSpecies in tree_species:
			WorldUtils.unwatch(species, _emit_appearance_changed)
		tree_species = v
		for species: TreeSpecies in tree_species:
			WorldUtils.watch(species, _emit_appearance_changed)
		_emit_appearance_changed()

var _default_palette: BiomePalette


## The palette, or a default one if none is set; never null.
func get_palette() -> BiomePalette:
	if palette:
		return palette
	if _default_palette == null:
		_default_palette = BiomePalette.new()
	return _default_palette


## Weight of `species` here (0 if it doesn't grow here).
func get_species_weight(species: TreeSpecies) -> float:
	return maxf(tree_species.get(species, 0.0), 0.0)


## Relief in metres of a biome with `shape` and `height`, from a raw sample of
## BiomeMap.relief_noise. Static, so workers use it on prepared numbers, not on the resource.
static func relief_at(shape: ReliefShape, height: float, noise_value: float) -> float:
	if shape == ReliefShape.RIDGED:
		# Sharp crests where the noise crosses 0.
		return pow(1.0 - absf(noise_value), 2.0) * height
	return WorldUtils.noise_to_unit(noise_value) * height


func _emit_appearance_changed() -> void:
	appearance_changed.emit()
