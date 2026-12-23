@tool
class_name ContentLayer
extends ScatterLayer
## Base for a source of generated contents run by WorldContents (TreeLayer). On top of the
## cell life cycle of ScatterLayer, every content layer:
## - Publishes footprints (collect_footprints()), which the terrain and its decorators react
##   to, and says which effects they can have (get_footprint_effects()).
## - Gives every item a stable id "<id_prefix>/...", the same every run, so items can be
##   removed (remove()) and, later, saved.
## - Keeps clear of placed footprints that block contents (on_footprints_changed()).
## - Puts gameplay entities over its items near the focus (ContentEntities), through the
##   entity hooks below.
## Removals are world state, not settings: they survive rebuilds of the same world and are
## dropped with clear_changes() (a new seed).

var _contents: WorldContents
var _entities: ContentEntities


func _init(contents: WorldContents) -> void:
	super(contents)
	_contents = contents
	_entities = ContentEntities.new(contents)


## Prefix of every id this layer gives out ("trees" -> "trees/3/7/12").
func get_id_prefix() -> String:
	return ""


## The ContentFootprint.Effect flags this layer's footprints can have. Queries for other
## effects skip it, so they never wait for it.
func get_footprint_effects() -> int:
	return 0


## Appends to `found` this layer's footprints with any of `effects` overlapping `area`.
## Returns false while some there are not settled yet (cells still scattering).
func collect_footprints(_area: Rect2, _effects: int, _found: Array[ContentFootprint]) -> bool:
	return true


## Removes the item with id `local_id` (the part after "<prefix>/"). Returns false if no such
## item exists here.
func remove(_local_id: String) -> bool:
	return false


## Placed footprints changed in `area` (see WorldContents.add_footprint()): items blocked by
## them (ContentFootprint.Effect.BLOCK_CONTENTS) disappear, unblocked ones come back.
func on_footprints_changed(_area: Rect2, _effects: int) -> void:
	pass


## Forgets every removal (the world changed: a new seed).
func clear_changes() -> void:
	pass


## True once the items around `center` are scattered and drawn and their entities made.
func is_loaded(_center: Vector2) -> bool:
	return not _entities.has_pending()


# --- Entities (see ContentEntities) ------------------------------------------------------

## The scene put over items near the focus at runtime, or null for none.
func get_entity_scene() -> PackedScene:
	return null


## Items within this distance of the focus get an entity.
func get_entity_radius() -> float:
	return 0.0


## Appends to `found` an entry [distance, id, item] for every item within `radius` of
## `center` (`item` is whatever configure_entity() needs).
func collect_entity_items(_center: Vector2, _radius: float, _found: Array[Array]) -> void:
	pass


## False once `item` (from collect_entity_items()) no longer exists (unloaded or removed).
func is_entity_item_valid(_item: Variant) -> bool:
	return false


## Places `entity` (fresh or pooled, not yet in the tree) on item `id`.
func configure_entity(_entity: Node3D, _id: String, _item: Variant) -> void:
	pass
