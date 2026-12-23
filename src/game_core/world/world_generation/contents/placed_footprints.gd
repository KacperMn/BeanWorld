@tool
class_name PlacedFootprints
extends RefCounted
## Footprints of contents placed during play (not generated), indexed by chunk so area queries
## stay cheap however many there are. Always settled: they exist as soon as they are added.
## Main thread only.

## Side of an index chunk, metres.
const CHUNK_SIZE: float = 64.0

var _by_id: Dictionary[String, ContentFootprint] = {}
var _chunks: Dictionary[Vector2i, Array] = {} ## Chunk -> footprints whose bounds touch it.


## Adds `footprint`, replacing one with the same id.
func add(footprint: ContentFootprint) -> void:
	remove(footprint.id)
	_by_id[footprint.id] = footprint
	for chunk: Vector2i in _chunks_of(footprint.get_bounds()):
		if not _chunks.has(chunk):
			_chunks[chunk] = []
		_chunks[chunk].append(footprint)


## Removes and returns the footprint with `id`, or null if there is none.
func remove(id: String) -> ContentFootprint:
	var footprint: ContentFootprint = _by_id.get(id)
	if footprint == null:
		return null
	_by_id.erase(id)
	for chunk: Vector2i in _chunks_of(footprint.get_bounds()):
		var list: Array = _chunks.get(chunk, [])
		list.erase(footprint)
		if list.is_empty():
			_chunks.erase(chunk)
	return footprint


func clear() -> void:
	_by_id.clear()
	_chunks.clear()


func is_empty() -> bool:
	return _by_id.is_empty()


## Appends to `found` the footprints with any of `effects` whose bounds overlap `area`.
func collect(area: Rect2, effects: int, found: Array[ContentFootprint]) -> void:
	if _by_id.is_empty():
		return
	var seen: Dictionary[ContentFootprint, bool] = {}
	for chunk: Vector2i in _chunks_of(area):
		for footprint: ContentFootprint in _chunks.get(chunk, []):
			if seen.has(footprint) or footprint.effects & effects == 0:
				continue
			seen[footprint] = true
			if footprint.get_bounds().intersects(area, true):
				found.append(footprint)


func _chunks_of(area: Rect2) -> Array[Vector2i]:
	var first: Vector2i = Vector2i((area.position / CHUNK_SIZE).floor())
	var last: Vector2i = Vector2i((area.end / CHUNK_SIZE).floor())
	var chunks: Array[Vector2i] = []
	for z: int in range(first.y, last.y + 1):
		for x: int in range(first.x, last.x + 1):
			chunks.append(Vector2i(x, z))
	return chunks
