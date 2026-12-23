@tool
class_name Terrain
extends Node3D
## The terrain and its decorators around the focus, run by the GameWorld parent. Helpers:
## - TerrainQuadtree: the ground as a quadtree of tiles, small full-detail tiles near the
##   focus and ever bigger, coarser tiles further out; worker jobs build their meshes.
## - TerrainCollision: heightfield colliders on the tiles near the focus.
## - TerrainGrass: grass (a decorator) on full-detail tiles near the focus.
## What the terrain and grass are comes from the WorldDefinition; how far and how detailed
## they are drawn from VideoSettings. Contents affect the terrain only through footprints
## (WorldContents): grass keeps clear of them, ground under flattening footprints is levelled,
## and both are rebuilt where footprints change.
## Every worker job is waited for, also when the node leaves the tree.

## Worker jobs building terrain tiles at the same time. GDScript sampling stops scaling at
## about 4 threads, and more jobs only slow the game's own scripts down.
const MAX_JOBS: int = 3

## Shader material shared by all tiles (shading/terrain_material.tres). Its ground patch and
## grain settings are copied onto the grass and tree materials.
@export var material: ShaderMaterial:
	set(v):
		material = v
		_quadtree.set_material(v)
		_grass.mark_stale()
		var world: GameWorld = get_parent() as GameWorld
		if world:
			world.on_terrain_material_changed()

@export_group("Tiles")
## Side length of a full-detail tile in metres; also one chunk of VideoSettings.render_distance.
## Each coarser level doubles it. Collision is built from tiles, so this is engine set-up, not a
## per-player setting.
@export_range(32.0, 512.0, 16.0, "suffix:m") var tile_size: float = 128.0:
	set(v):
		tile_size = v
		_request_rebuild()

## Distance between vertices at full detail, in metres. Each coarser level doubles it.
## Rounded so a tile has a power-of-two number of quads per side (the same at every level).
@export_range(0.5, 8.0, 0.5, "suffix:m") var quad_size: float = 2.0:
	set(v):
		quad_size = v
		_request_rebuild()

@export_group("Collision")
## Tiles within this distance of the focus (to their nearest point) get a heightfield
## collider, at runtime only. Keep it below the first VideoSettings.lod_distances entry, so
## colliders are full detail. 0 = no collision.
@export_range(0.0, 2048.0, 16.0, "suffix:m") var collision_radius: float = 256.0

## Physics layers of the terrain colliders. Takes effect for colliders built afterwards.
@export_flags_3d_physics var collision_layer: int = 2

## Where contents publish their footprints (set by GameWorld). Null = no contents.
var contents: WorldContents:
	set(v):
		if contents and contents.footprints_changed.is_connected(_on_footprints_changed):
			contents.footprints_changed.disconnect(_on_footprints_changed)
		contents = v
		if contents:
			contents.footprints_changed.connect(_on_footprints_changed)

# Created before the exported properties are assigned, so their setters can use them.
var _collision: TerrainCollision = TerrainCollision.new(self)
var _quadtree: TerrainQuadtree = TerrainQuadtree.new(self, _collision)
var _grass: TerrainGrass = TerrainGrass.new(self, _quadtree)
var _definition: WorldDefinition
var _video: VideoSettings
var _render_radius: float = INF


func _exit_tree() -> void:
	wait_for_jobs()


# --- Run by GameWorld -----------------------------------------------------------

## Drops everything and lays out the terrain of a prepared `definition` around `center`.
func rebuild(definition: WorldDefinition, video: VideoSettings, center: Vector2) -> void:
	_definition = definition
	_video = video
	_grass.clear()
	_grass.mark_stale()
	if definition == null or definition.terrain == null:
		_quadtree.clear()
		return
	_quadtree.rebuild(definition.terrain, center)


## Every tick: tile detail, colliders and grass cells. Returns true if tile detail changed.
func update(center: Vector2) -> bool:
	var detail_changed: bool = _quadtree.needs_refresh(center)
	if detail_changed:
		_quadtree.refresh_detail(center)
	_collision.update(_quadtree.tiles, center)
	_grass.update(center, _video)
	return detail_changed


## Every frame: finished and new tile and grass jobs. Returns true if tiles were built.
func process(center: Vector2) -> bool:
	var changed: bool = _quadtree.collect_finished_jobs(center)
	changed = _quadtree.start_jobs() or changed
	_grass.process(center)
	return changed


## True once the tiles within `radius` of `center`, the colliders and the grass around it are
## built. Tiles further out may still be building (they fill in at the horizon).
func is_loaded(center: Vector2, radius: float = INF) -> bool:
	if _definition == null:
		return true
	if _quadtree.needs_refresh(center) or _quadtree.pending_count(center, radius) > 0:
		return false
	if _collision.has_missing_colliders(_quadtree.tiles, center):
		return false
	return _grass.is_loaded(center)


func wait_for_jobs() -> void:
	_quadtree.wait_for_jobs()
	_grass.wait_for_jobs()


## Tiles still to build (queued or running).
func pending_count() -> int:
	return _quadtree.pending_count()


## True while ground the player can reach is still being built. Other world work waits for it,
## so worker threads go to the ground first.
func is_ground_pending(center: Vector2) -> bool:
	return _quadtree.ground_pending(center)


## How far the world is loaded around the focus, in metres (INF = everything).
func set_render_radius(radius: float) -> void:
	if radius == _render_radius:
		return
	_render_radius = radius
	_quadtree.invalidate_detail()


func get_render_radius() -> float:
	return _render_radius


## The video settings changed: tile levels and grass follow them.
func apply_video(video: VideoSettings) -> void:
	_video = video
	_grass.mark_stale()
	# A different number of levels changes the roots, so the tiles are laid out again.
	if _definition and _definition.terrain and video.lod_distances.size() != _quadtree.built_lod_count:
		_quadtree.rebuild(_definition.terrain, _quadtree.get_center())
	else:
		_quadtree.invalidate_detail()


## The world's grass settings changed.
func mark_grass_stale() -> void:
	_grass.mark_stale()


## How far from the focus the terrain needs settled footprints (see WorldContents).
func get_footprint_reach() -> float:
	var grass: GrassScatter = get_grass()
	if grass == null:
		return 0.0
	return _grass.get_footprint_reach() + grass.content_gap


## Camera clearance for the grass (see GameWorld "Camera clearance").
func set_clearance(enabled: bool, target: Vector3, radius: float, near: float) -> void:
	_grass.set_clearance(enabled, target, radius, near)


# --- For the helpers --------------------------------------------------------------------

func get_generator() -> TerrainGenerator:
	return _definition.terrain if _definition else null


func get_grass() -> GrassScatter:
	return _definition.grass if _definition else null


func get_lod_distances() -> PackedFloat32Array:
	return _video.lod_distances if _video else PackedFloat32Array()


## Footprints of contents with any of `effects` overlapping `area`, or null while some there
## are not settled yet (see WorldContents.get_footprints()). Empty without contents.
func get_footprints(area: Rect2, effects: int) -> Variant:
	if contents == null:
		return [] as Array[ContentFootprint]
	return contents.get_footprints(area, effects)


## A tile's mesh was rebuilt in place (footprints changed under it): its grass grows again.
func on_tile_rebuilt(tile: TerrainTile) -> void:
	if tile.level == 0:
		_grass.invalidate_area(Rect2(tile.corner, Vector2.ONE * tile.size))


# --- Footprints --------------------------------------------------------------------------

## Contents changed in `area`: decorators there grow again, levelled ground is rebuilt.
func _on_footprints_changed(area: Rect2, effects: int) -> void:
	if effects & ContentFootprint.Effect.FLATTEN:
		# Rebuilt tiles re-scatter their own grass (on_tile_rebuilt()).
		_quadtree.invalidate_area(area)
	if effects & ContentFootprint.Effect.CLEAR_DECORATORS:
		var grass: GrassScatter = get_grass()
		_grass.invalidate_area(area.grow(grass.content_gap if grass else 0.0))


func _request_rebuild() -> void:
	var world: GameWorld = get_parent() as GameWorld
	if world:
		world.queue_rebuild()


func _get_configuration_warnings() -> PackedStringArray:
	if get_parent() is not GameWorld:
		return PackedStringArray(["Terrain is run by a GameWorld parent."])
	return PackedStringArray()
