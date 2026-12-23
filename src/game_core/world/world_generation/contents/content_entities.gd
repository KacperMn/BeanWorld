@tool
class_name ContentEntities
extends RefCounted
## Gameplay entities (e.g. TreeEntity) over a content layer's items near the focus, for
## collision and health; the item itself stays drawn by the layer. Runtime only. Items have
## stable ids, so an entity can be matched to its item again after it was freed. Entities of
## items that leave the range or stop existing (removed, blocked) are freed; freed entities are
## pooled for reuse. Main thread only.

## Time per frame spent making entities (microseconds), so walking into a forest doesn't
## stall. At least one is made per frame.
const SPAWN_BUDGET_USEC: int = 2000
## Entities are freed this far beyond the entity radius, so they don't flicker at the edge.
const RELEASE_MARGIN: float = 8.0
## Freed entities kept for reuse.
const POOL_SIZE: int = 64

var _parent: Node3D
var _scene: PackedScene ## The layer's entity scene at the last update().
var _entities: Dictionary[String, Node3D] = {}
var _pool: Array[Node3D] = []
var _spawn_queue: Array[Array] = [] ## [distance, id, item], nearest first.


# The layer is passed into each call rather than kept: it owns this helper, and two RefCounted
# objects referencing each other would never be freed.
func _init(parent: Node3D) -> void:
	_parent = parent


## Every tick: frees entities whose item left the range or no longer exists, and queues the
## items in range that have none.
func update(center: Vector2, layer: ContentLayer) -> void:
	_spawn_queue.clear()
	var scene: PackedScene = layer.get_entity_scene()
	var radius: float = layer.get_entity_radius()
	if scene != _scene:
		clear()
		_scene = scene
	if Engine.is_editor_hint() or scene == null or radius <= 0.0:
		return
	var items: Array[Array] = []
	layer.collect_entity_items(center, radius + RELEASE_MARGIN, items)
	var keep: Dictionary[String, bool] = {}
	for entry: Array in items:
		var id: String = entry[1]
		keep[id] = true
		if entry[0] <= radius and not _entities.has(id):
			_spawn_queue.append(entry)
	for id: String in _entities.keys():
		if not keep.has(id):
			release(id)
	_spawn_queue.sort_custom(func(a: Array, b: Array) -> bool: return a[0] < b[0])


## Per frame: makes queued entities, nearest first, within SPAWN_BUDGET_USEC.
func spawn_queued(layer: ContentLayer) -> void:
	var start: int = Time.get_ticks_usec()
	var spawned: int = 0
	while not _spawn_queue.is_empty() and (spawned == 0 or Time.get_ticks_usec() - start < SPAWN_BUDGET_USEC):
		var queued: Array = _spawn_queue.pop_front()
		var id: String = queued[1]
		if _entities.has(id) or not layer.is_entity_item_valid(queued[2]):
			continue
		var entity: Node3D = _pool.pop_back() if not _pool.is_empty() else _scene.instantiate() as Node3D
		if entity == null:
			push_error("ContentEntities: the entity scene needs a Node3D root.")
			_spawn_queue.clear()
			return
		layer.configure_entity(entity, id, queued[2])
		_parent.add_child(entity)
		_entities[id] = entity
		spawned += 1


## True while entities near the focus are still queued.
func has_pending() -> bool:
	return not _spawn_queue.is_empty()


## Frees (pools) the entity of item `id`, if it has one.
func release(id: String) -> void:
	var entity: Node3D = _entities.get(id)
	if entity == null:
		return
	_entities.erase(id)
	if _pool.size() < POOL_SIZE:
		_parent.remove_child(entity)
		_pool.append(entity)
	else:
		entity.queue_free()


## Frees every entity, pooled ones included.
func clear() -> void:
	for entity: Node3D in _entities.values():
		entity.queue_free()
	_entities.clear()
	for entity: Node3D in _pool:
		entity.queue_free()
	_pool.clear()
	_spawn_queue.clear()
