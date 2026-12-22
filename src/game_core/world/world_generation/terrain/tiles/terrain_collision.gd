@tool
class_name TerrainCollision
extends RefCounted
## Heightfield colliders for the tiles near the focus. Every drawn tile within range has a
## collider matching its mesh, at whatever level it has, so there is never visible ground
## without collision under the player. Main thread only.

## Colliders created per update (every 0.25 s), nearest first, so arriving somewhere new
## doesn't spike a frame. Tiles drawn within range get theirs at once (see refresh()).
const MAX_NEW_BODIES: int = 4

var _terrain: Terrain


func _init(terrain: Terrain) -> void:
	_terrain = terrain


## Colliders are built at runtime only, never in the editor.
func is_enabled() -> bool:
	return _terrain.generate_collision and not Engine.is_editor_hint()


## Within collision range of `center` (always false when collision is off).
func in_reach(tile: TerrainTile, center: Vector2) -> bool:
	if not is_enabled():
		return false
	return tile.distance_to(center) <= _terrain.collision_radius


## Adds missing colliders in range (a few per call) and drops those out of range.
func update(tiles: Array[TerrainTile], center: Vector2) -> void:
	var missing: Array[TerrainTile] = []
	for tile: TerrainTile in tiles:
		var near: bool = tile.shown and in_reach(tile, center)
		if near and tile.body == null and not tile.heights.is_empty():
			missing.append(tile)
		elif not near and tile.body:
			drop(tile)
	missing.sort_custom(func(a: TerrainTile, b: TerrainTile) -> bool:
		return a.distance_to(center) < b.distance_to(center))
	for i: int in mini(missing.size(), MAX_NEW_BODIES):
		_add(missing[i])


## True while a drawn tile within reach of `center` still has no collider.
func pending(tiles: Array[TerrainTile], center: Vector2) -> bool:
	if not is_enabled():
		return false
	for tile: TerrainTile in tiles:
		if tile.shown and tile.body == null and not tile.heights.is_empty() and in_reach(tile, center):
			return true
	return false


## Call when a tile starts being drawn: its collider comes right away, so the ground is solid
## as soon as it's visible.
func refresh(tile: TerrainTile, center: Vector2) -> void:
	drop(tile)
	if in_reach(tile, center):
		_add(tile)


func drop(tile: TerrainTile) -> void:
	if tile.body:
		tile.body.queue_free()
		tile.body = null


func _add(tile: TerrainTile) -> void:
	tile.body = _make_body(tile.heights, tile.quads, tile.size / tile.quads)
	tile.instance.add_child(tile.body)


## The height grid is the visual mesh's own, so collision matches it exactly.
func _make_body(heights: PackedFloat32Array, quads: int, spacing: float) -> StaticBody3D:
	var shape: HeightMapShape3D = HeightMapShape3D.new()
	shape.map_width = quads + 1
	shape.map_depth = quads + 1
	shape.map_data = heights

	var collider: CollisionShape3D = CollisionShape3D.new()
	collider.shape = shape
	collider.scale = Vector3(spacing, 1.0, spacing)

	var body: StaticBody3D = StaticBody3D.new()
	body.name = "Collision"
	body.collision_layer = _terrain.collision_layer
	body.collision_mask = 0
	body.add_child(collider)
	return body
