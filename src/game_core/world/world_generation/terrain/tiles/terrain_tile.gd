@tool
class_name TerrainTile
extends RefCounted
## One node of the terrain quadtree: a square of 2^level × 2^level full-detail tiles, meshed
## with the same number of quads at every level, so each level up halves the detail. Holds the
## mesh shown for it and the data kept from that mesh for collision and grass. Main thread only.

var level: int = 0 ## 0 = full detail. Each level up doubles the size and the quad spacing.
var coord: Vector2i ## Position in the grid of tiles of this level.
var corner: Vector2 ## Minimum corner, in the terrain's space.
var size: float = 0.0 ## Side length in metres.
var center: Vector2 ## In the terrain's space.

var parent: TerrainTile
var children: Array[TerrainTile] = [] ## Four, or none.
var split: bool = false ## Detail wanted here is finer than this level: the children should show.
var shown: bool = false ## Its mesh is the one drawn for its area.
var busy: bool = false ## A job is building its mesh.
var dead: bool = false ## Removed from the tree; results for it are dropped.
var in_range: bool = false ## Within the render distance: loaded. Out of it, it has no mesh.
var sort_key: float = 0.0 ## Build order (lower first), set by TerrainQuadtree.
## Bumped when footprints over the tile change; its mesh is current while built_version matches.
var content_version: int = 0
var built_version: int = 0

var instance: MeshInstance3D ## Created with the mesh; null until then.
var quads_per_side: int = 0 ## Of the mesh.
var heights: PackedFloat32Array ## Height grid of the mesh ((quads_per_side + 1)², for collision).
var colors: PackedColorArray ## Vertex biome weights, level 0 only, for grass.
var body: StaticBody3D ## Collider, while shown and in collision range.


func has_mesh() -> bool:
	return instance != null


## No mesh yet, or one built before the footprints over it last changed.
func needs_mesh() -> bool:
	return instance == null or built_version != content_version


## Distance from `point` to the nearest point of the tile (0 inside).
func distance_to(point: Vector2) -> float:
	return WorldUtils.distance_to_square(point, corner, size)


## An ancestor's mesh is drawn over this tile's area.
func has_shown_ancestor() -> bool:
	var tile: TerrainTile = parent
	while tile:
		if tile.shown:
			return true
		tile = tile.parent
	return false


## Some mesh in this subtree is drawn.
func has_shown_descendant() -> bool:
	for child: TerrainTile in children:
		if child.shown or child.has_shown_descendant():
			return true
	return false
