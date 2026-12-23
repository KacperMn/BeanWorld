@tool
class_name WorldContents
extends Node3D
## Everything standing in the world, run by the GameWorld parent: generated contents (one
## ContentLayer per source: trees now) and, later, contents placed in play. Separate from the
## terrain: contents only read it (heights and biomes, through the TerrainGenerator), and the
## terrain only reads contents' footprints. That is the whole link between the two:
## - get_footprints(): what the contents occupy in an area, for the terrain and its decorators.
##   Null while generated contents there are still being scattered, so decorators can wait.
## - footprints_changed: emitted where footprints changed (an item removed or placed), so the
##   terrain rebuilds what they touch (grass grows back, levelled ground is rebuilt).
## Every item has a stable id "<source>/..." (see ContentLayer), so it can be removed
## (remove()). Footprints placed in play (add_footprint()) are stored in PlacedFootprints; the
## scenes and saving of placed contents come later.
## Removals and placed footprints are world state: they survive rebuilds of the same world and
## are dropped when the seed changes.

## Emitted when footprints with `effects` (ContentFootprint.Effect) changed within `area`.
signal footprints_changed(area: Rect2, effects: int)

## The terrain material, whose ground colour settings the tree materials copy, so trees are
## tinted like the ground they stand on (set by GameWorld).
var ground_material: ShaderMaterial
## Whether ground the player can reach is still being built; contents wait for it, so worker
## threads go to the ground first (set by GameWorld).
var ground_pending: Callable

var _trees: TreeLayer = TreeLayer.new(self)
## Every content layer, in update order.
var _layers: Array[ContentLayer] = [_trees]
var _placed: PlacedFootprints = PlacedFootprints.new()
var _definition: WorldDefinition
var _video: VideoSettings
var _world_seed: int = 0
var _render_radius: float = INF
var _footprint_radius: float = 0.0


func _exit_tree() -> void:
	wait_for_jobs()


# --- Run by GameWorld -----------------------------------------------------------

## Drops everything; the layers scatter a prepared `definition` again on the next update.
## A new seed also drops removals and placed footprints.
func rebuild(definition: WorldDefinition, video: VideoSettings) -> void:
	var seed_changed: bool = definition == null or definition.world_seed != _world_seed
	_definition = definition
	_video = video
	_world_seed = definition.world_seed if definition else 0
	if seed_changed:
		_placed.clear()
		for layer: ContentLayer in _layers:
			layer.clear_changes()
	mark_stale()


## Every tick: cells to load and unload, models, entities.
func update(center: Vector2) -> void:
	for layer: ContentLayer in _layers:
		layer.update(center, _video)


## Every frame: finished and new scatter jobs, entities.
func process(center: Vector2) -> void:
	for layer: ContentLayer in _layers:
		layer.process(center)


## True once the contents around `center` are scattered and drawn and their entities made.
func is_loaded(center: Vector2) -> bool:
	for layer: ContentLayer in _layers:
		if not layer.is_loaded(center):
			return false
	return true


func wait_for_jobs() -> void:
	for layer: ContentLayer in _layers:
		layer.wait_for_jobs()


## The world's contents settings or the video settings changed: everything is scattered again.
func mark_stale() -> void:
	for layer: ContentLayer in _layers:
		layer.mark_stale()


func set_video(video: VideoSettings) -> void:
	_video = video
	mark_stale()


## How far the world is loaded around the focus, in metres (INF = everything).
func set_render_radius(radius: float) -> void:
	_render_radius = radius
	_trees.invalidate_range()


func get_render_radius() -> float:
	return _render_radius


## How far from the focus footprints must be settled: the terrain's decorators wait for them
## that far (Terrain.get_footprint_reach()), so generated contents load at least that far.
func set_footprint_radius(radius: float) -> void:
	_footprint_radius = radius
	_trees.invalidate_range()


func get_footprint_radius() -> float:
	return _footprint_radius


# --- Footprints ----------------------------------------------------------------------

## Footprints with any of `effects` overlapping `area`: placed ones and every layer's. Null while
## a layer whose footprints can have those effects is still scattering there.
func get_footprints(area: Rect2, effects: int) -> Variant:
	var found: Array[ContentFootprint] = []
	_placed.collect(area, effects, found)
	for layer: ContentLayer in _layers:
		if layer.get_footprint_effects() & effects == 0:
			continue
		if not layer.collect_footprints(area, effects, found):
			return null
	return found


## Placed footprints only (always settled), with any of `effects`, overlapping `area`.
func get_placed_footprints(area: Rect2, effects: int) -> Array[ContentFootprint]:
	var found: Array[ContentFootprint] = []
	_placed.collect(area, effects, found)
	return found


## Places a footprint (e.g. a house being built), replacing one with the same id. The terrain
## and the generated contents under it follow: decorators clear, ground levels, blocked trees
## go.
func add_footprint(footprint: ContentFootprint) -> void:
	var previous: ContentFootprint = _placed.remove(footprint.id)
	if previous:
		_on_placed_changed(previous)
	_placed.add(footprint)
	_on_placed_changed(footprint)


## Removes the placed footprint with `id`; what it changed goes back. Returns false if there is
## none.
func remove_footprint(id: String) -> bool:
	var footprint: ContentFootprint = _placed.remove(id)
	if footprint == null:
		return false
	_on_placed_changed(footprint)
	return true


## For content layers: their footprints changed within `area`.
func notify_footprints_changed(area: Rect2, effects: int) -> void:
	footprints_changed.emit(area, effects)


func _on_placed_changed(footprint: ContentFootprint) -> void:
	var area: Rect2 = footprint.get_bounds()
	for layer: ContentLayer in _layers:
		layer.on_footprints_changed(area, footprint.effects)
	footprints_changed.emit(area, footprint.effects)


# --- Items ---------------------------------------------------------------------------

## Removes the content item with `id` (e.g. "trees/12/30/5", a felled tree): it disappears,
## its entity goes and decorators grow back where it stood. Returns false if no layer has it.
func remove(id: String) -> bool:
	var separator: int = id.find("/")
	if separator < 0:
		return false
	var prefix: String = id.substr(0, separator)
	for layer: ContentLayer in _layers:
		if layer.get_id_prefix() == prefix:
			return layer.remove(id.substr(separator + 1))
	return false


# --- For the layers ------------------------------------------------------------------

func get_definition() -> WorldDefinition:
	return _definition


func is_ground_pending(center: Vector2) -> bool:
	return ground_pending.is_valid() and ground_pending.call(center)


## Ground height at a point with placed flattening footprints applied, from `generator` (the
## main thread's prepared generator). For gameplay queries.
func get_ground_height(generator: TerrainGenerator, point: Vector2) -> float:
	var height: float = generator.get_height(point.x, point.y)
	var flatten: Array[ContentFootprint] = get_placed_footprints(Rect2(point, Vector2.ZERO),
			ContentFootprint.Effect.FLATTEN)
	return ContentFootprint.flatten_all(flatten, point, height)


func _get_configuration_warnings() -> PackedStringArray:
	if get_parent() is not GameWorld:
		return PackedStringArray(["WorldContents is run by a GameWorld parent."])
	return PackedStringArray()
