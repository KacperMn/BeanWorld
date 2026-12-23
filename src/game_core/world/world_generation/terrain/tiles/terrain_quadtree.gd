@tool
class_name TerrainQuadtree
extends RefCounted
## The terrain as a quadtree of tiles (TerrainTile). The world is covered by root tiles of the
## coarsest level; a tile splits into four when the focus is closer to it than its level's
## VideoSettings.lod_distances entry, down to full-detail tiles (level 0) near the focus. Every tile has the
## same number of quads, so far tiles are both coarser and much bigger: the whole world takes
## a few dozen meshes instead of one per full-detail tile.
##
## Nothing ever disappears before its replacement is ready: a split tile stays drawn until
## all four children have meshes, and merged children stay until their parent has one. Hidden
## parents keep their mesh, so merging back is instant.
##
## Render distance (VideoSettings.render_distance): tiles whose nearest point is beyond it are never
## built, and loaded tiles are unloaded (mesh, collider and children freed) once the focus
## moves a little further away. Coarse tiles at the edge are loaded whole; the shaders cut the
## world off cleanly at the radius (shading/render_distance.gdshaderinc).
##
## Build order: ground the player can reach first (it carries collision), then holes (areas
## nothing is drawn over yet), then the rest; nearest first within each group. One worker job
## builds one tile (TerrainTileBuilder).
##
## Flattening footprints (ContentFootprint.Effect.FLATTEN) level the ground they cover; each
## job gets the ones over its tile. When they change, the tiles under them are rebuilt in place
## (invalidate_area()), the old mesh staying drawn until the new one is in.
## Main thread only; every job is waited for.

## The focus must move this far, in metres, before tile detail is re-evaluated.
const REFRESH_DISTANCE: float = 16.0

## Every live tile, in no particular order.
var tiles: Array[TerrainTile] = []
## Quads per tile side, the same at every level. Fixed at each rebuild.
var quads_per_side: int = 0
## Coarsest level (the roots'). Fixed at each rebuild.
var max_level: int = 0
## VideoSettings.lod_distances entries at the last rebuild (levels before capping).
var built_lod_count: int = 0

var _terrain: Terrain
var _collision: TerrainCollision
var _roots: Array[TerrainTile] = []
var _build_queue: Array[TerrainTile] = [] ## Tiles that want a mesh, most urgent first.
var _jobs: Array[TerrainTileBuilder.Job] = []
var _snapshots: Array[TerrainGeneratorSnapshot] = []
var _generation: int = 0
var _refreshed_at: Vector2 = Vector2.INF ## Focus position of the last refresh_detail().
var _center: Vector2 = Vector2.ZERO ## Latest focus position.
var _origin: Vector2 = Vector2.ZERO ## Corner of the tile grids (shared by all levels).


func _init(terrain: Terrain, collision: TerrainCollision) -> void:
	_terrain = terrain
	_collision = collision


# --- Tree -------------------------------------------------------------------------

## Drops every tile and lays out new roots for a prepared `generator`. Running jobs of the
## previous build finish on their own snapshots; their results are dropped.
func rebuild(generator: TerrainGenerator, center: Vector2) -> void:
	clear()
	_generation += 1
	_snapshots = TerrainGeneratorSnapshot.make_pool(generator, Terrain.MAX_JOBS)

	var tile_size: float = _terrain.tile_size
	quads_per_side = tile_quads(tile_size, _terrain.quad_size)
	var full_detail_tiles_per_side: int = ceili(generator.size / tile_size)
	built_lod_count = _terrain.get_lod_distances().size()
	max_level = built_lod_count
	while max_level > 0 and (1 << max_level) > full_detail_tiles_per_side:
		max_level -= 1
	var root_size: float = tile_size * (1 << max_level)
	var roots_per_side: int = ceili(generator.size / root_size)
	_origin = Vector2.ONE * (-roots_per_side * root_size * 0.5)
	for root_z: int in roots_per_side:
		for root_x: int in roots_per_side:
			_roots.append(_make_tile(null, max_level, Vector2i(root_x, root_z)))
	refresh_detail(center)


func clear() -> void:
	for tile: TerrainTile in tiles:
		tile.dead = true
		if tile.instance:
			tile.instance.queue_free()
			tile.instance = null
			tile.body = null
	tiles.clear()
	_roots.clear()
	_build_queue.clear()


## Quads per tile side: the power of two closest to tile_size / quad_size, so a level's
## vertices are exactly every second vertex of the level below.
static func tile_quads(tile_size: float, quad_size: float) -> int:
	var wanted_quads: float = maxf(tile_size / quad_size, 1.0)
	return 1 << roundi(log(wanted_quads) / log(2.0))


func _make_tile(parent: TerrainTile, level: int, coord: Vector2i) -> TerrainTile:
	var tile: TerrainTile = TerrainTile.new()
	tile.parent = parent
	tile.level = level
	tile.coord = coord
	tile.size = _terrain.tile_size * (1 << level)
	tile.corner = _origin + Vector2(coord) * tile.size
	tile.center = tile.corner + Vector2.ONE * tile.size * 0.5
	tiles.append(tile)
	return tile


## Latest focus position.
func get_center() -> Vector2:
	return _center


## Tiles still to build (queued or running), all of them or only those whose nearest point is
## within `radius` of `center`.
func pending_count(center: Vector2 = Vector2.ZERO, radius: float = INF) -> int:
	var count: int = 0
	for tile: TerrainTile in _build_queue:
		if _wants_build(tile) and tile.distance_to(center) <= radius:
			count += 1
	for job: TerrainTileBuilder.Job in _jobs:
		if job.generation == _generation and job.tile.distance_to(center) <= radius:
			count += 1
	return count


func set_material(material: Material) -> void:
	for tile: TerrainTile in tiles:
		if tile.instance:
			tile.instance.material_override = material


# --- Detail -------------------------------------------------------------------------

## The focus moved far enough since the last refresh_detail() to look again.
func needs_refresh(center: Vector2) -> bool:
	return center.distance_to(_refreshed_at) >= REFRESH_DISTANCE


## Forces the next needs_refresh() (e.g. after the level distances changed).
func invalidate_detail() -> void:
	_refreshed_at = Vector2.INF


## The ground in `area` changed (flattening footprints): tiles over it are rebuilt. Drawn and
## wanted tiles keep their mesh until the new one is in; hidden ones just drop theirs.
func invalidate_area(area: Rect2) -> void:
	for tile: TerrainTile in tiles:
		if tile.dead or not area.intersects(Rect2(tile.corner, Vector2.ONE * tile.size), true):
			continue
		tile.content_version += 1
		if tile.has_mesh() and not tile.shown and tile.split:
			tile.instance.queue_free()
			tile.instance = null
			tile.body = null
	invalidate_detail()


## Decides which tiles split, queues the tiles that want a mesh, and updates what is drawn.
func refresh_detail(center: Vector2) -> void:
	_refreshed_at = center
	_center = center
	_build_queue.clear()
	for root: TerrainTile in _roots:
		_refresh_tile(root, center)
	_sort_build_queue()
	_update_drawn_tiles()


func _refresh_tile(tile: TerrainTile, center: Vector2) -> void:
	tile.in_range = _wants_loaded(tile, center)
	if not tile.in_range:
		_unload(tile)
		return
	tile.split = _wants_split(tile, center)
	if not tile.split:
		# Children left from an earlier split stay until this tile's mesh replaces them.
		if tile.needs_mesh() and not tile.busy:
			_build_queue.append(tile)
		return
	if tile.children.is_empty():
		for child_z: int in 2:
			for child_x: int in 2:
				tile.children.append(_make_tile(tile, tile.level - 1, tile.coord * 2 + Vector2i(child_x, child_z)))
	for child: TerrainTile in tile.children:
		_refresh_tile(child, center)


## Split while the focus is nearer than where this level starts. Near that distance the
## current state is kept, so tiles don't flip back and forth while the focus hovers there.
func _wants_split(tile: TerrainTile, center: Vector2) -> bool:
	if tile.level == 0:
		return false
	var boundary: float = _terrain.get_lod_distances()[tile.level - 1]
	if tile.split:
		boundary += _terrain.tile_size * 0.25
	return tile.distance_to(center) < boundary


## Within the render distance. Loaded tiles stay until half a full-detail tile beyond it, so
## they don't load and unload over and over while the focus hovers at the edge.
func _wants_loaded(tile: TerrainTile, center: Vector2) -> bool:
	var radius: float = _terrain.get_render_radius()
	if tile.in_range:
		radius += _terrain.tile_size * 0.5
	return tile.distance_to(center) <= radius


## Frees everything an out-of-range tile holds; the tile itself stays as a node of the tree.
func _unload(tile: TerrainTile) -> void:
	tile.split = false
	if not tile.children.is_empty():
		_free_children(tile)
	_set_shown(tile, false)
	if tile.instance:
		tile.instance.queue_free()
		tile.instance = null
		tile.body = null
	tile.heights = PackedFloat32Array()
	tile.colors = PackedColorArray()


func _wants_build(tile: TerrainTile) -> bool:
	return not tile.dead and tile.in_range and not tile.split and tile.needs_mesh() and not tile.busy


func _sort_build_queue() -> void:
	var center: Vector2 = _refreshed_at
	# Rank first, distance within a rank: distances stay far below the rank step.
	for tile: TerrainTile in _build_queue:
		var dist: float = tile.distance_to(center)
		tile.sort_key = _build_rank(tile, center) * 1.0e9 + dist * dist
	_build_queue.sort_custom(func(a: TerrainTile, b: TerrainTile) -> bool: return a.sort_key < b.sort_key)


func _build_rank(tile: TerrainTile, center: Vector2) -> int:
	if _collision.in_collision_range(tile, center):
		return 0
	if not tile.has_shown_ancestor() and not tile.has_shown_descendant():
		return 1
	return 2


## True while ground the player can reach is still being built. Grass waits for it, so
## worker threads go to the ground first.
func ground_pending(center: Vector2) -> bool:
	for job: TerrainTileBuilder.Job in _jobs:
		if job.generation == _generation and not job.tile.dead and _collision.in_collision_range(job.tile, center):
			return true
	for tile: TerrainTile in _build_queue:
		if _wants_build(tile) and _collision.in_collision_range(tile, center):
			return true
	return false


# --- What is drawn -----------------------------------------------------------------

func _update_drawn_tiles() -> void:
	for root: TerrainTile in _roots:
		_update_drawn_subtree(root)


## Draws the best meshes available for `tile`'s area: the wanted tiles where they are built,
## else the nearest tile above or below that has a mesh. Returns true if the area is fully
## covered. Areas beyond the render distance count as covered: nothing is drawn there.
func _update_drawn_subtree(tile: TerrainTile) -> bool:
	if not tile.in_range:
		_set_shown(tile, false)
		return true
	if tile.split:
		var covered: bool = true
		for child: TerrainTile in tile.children:
			covered = _update_drawn_subtree(child) and covered
		if covered:
			_set_shown(tile, false)
			return true
		if tile.has_mesh():
			# Children not all built yet: keep this tile drawn instead.
			for child: TerrainTile in tile.children:
				_hide_subtree(child)
			_set_shown(tile, true)
			return true
		_set_shown(tile, false)
		return false

	if tile.has_mesh():
		_set_shown(tile, true)
		if not tile.children.is_empty():
			_free_children(tile)
		return true
	_set_shown(tile, false)
	# Not built yet: children left from an earlier split stand in meanwhile.
	if tile.children.is_empty():
		return false
	var covered: bool = true
	for child: TerrainTile in tile.children:
		covered = _update_drawn_subtree(child) and covered
	return covered


func _set_shown(tile: TerrainTile, shown: bool) -> void:
	if tile.shown == shown:
		return
	tile.shown = shown
	if tile.instance:
		tile.instance.visible = shown
	# The collider follows what is drawn, so visible ground is always solid.
	if shown:
		_collision.refresh_collider(tile, _center)
	else:
		_collision.remove_collider(tile)


func _hide_subtree(tile: TerrainTile) -> void:
	_set_shown(tile, false)
	for child: TerrainTile in tile.children:
		_hide_subtree(child)


func _free_children(tile: TerrainTile) -> void:
	for child: TerrainTile in tile.children:
		_free_subtree(child)
	tile.children.clear()


func _free_subtree(tile: TerrainTile) -> void:
	for child: TerrainTile in tile.children:
		_free_subtree(child)
	tile.children.clear()
	_collision.remove_collider(tile)
	if tile.instance:
		tile.instance.queue_free()
		tile.instance = null
	tile.shown = false
	tile.dead = true
	tiles.erase(tile)


# --- Jobs ---------------------------------------------------------------------------

## Starts a job for each of the most urgent tiles while a snapshot is free. Returns true if
## any job started.
func start_jobs() -> bool:
	var started: bool = false
	while not _build_queue.is_empty():
		var snapshot: TerrainGeneratorSnapshot = TerrainGeneratorSnapshot.find_idle(_snapshots)
		if snapshot == null:
			break
		var tile: TerrainTile = _build_queue.pop_front()
		if not _wants_build(tile):
			continue
		var job: TerrainTileBuilder.Job = TerrainTileBuilder.Job.new()
		job.generation = _generation
		job.snapshot = snapshot
		job.tile = tile
		job.coord = tile.coord
		job.origin = _origin
		job.quads_per_side = quads_per_side
		job.spacing = tile.size / quads_per_side
		job.version = tile.content_version
		job.flatten = _flattening_over(tile, job.spacing)
		tile.busy = true
		snapshot.busy = true
		# Reachable ground runs at high priority, ahead of grass, trees and other tiles.
		var urgent: bool = _collision.in_collision_range(tile, _refreshed_at)
		job.start(urgent, "Terrain tile")
		_jobs.append(job)
		started = true
	return started


## Waits for (frees) finished jobs and applies their tiles. Returns true if any finished.
func collect_finished_jobs(center: Vector2) -> bool:
	_center = center
	var applied: bool = false
	var finished: bool = false
	for i: int in range(_jobs.size() - 1, -1, -1):
		var job: TerrainTileBuilder.Job = _jobs[i]
		if not job.is_finished():
			continue
		job.wait()
		job.release()
		_jobs.remove_at(i)
		finished = true
		if job.generation != _generation:
			continue
		job.tile.busy = false
		# Tiles that left the render distance meanwhile are dropped. A tile invalidated while
		# building still takes this mesh; it is queued again for the newer one.
		if not job.tile.dead and job.tile.in_range:
			_apply(job)
			applied = true
	if applied:
		_update_drawn_tiles()
	return finished


## Blocks until every running job is done. Their tiles are queued again on the next refresh.
func wait_for_jobs() -> void:
	for job: TerrainTileBuilder.Job in _jobs:
		job.wait()
		job.release()
		job.tile.busy = false
	_jobs.clear()
	invalidate_detail()


## Flattening footprints over `tile` (with a one-sample border, which its normals read).
func _flattening_over(tile: TerrainTile, spacing: float) -> Array[ContentFootprint]:
	var area: Rect2 = Rect2(tile.corner, Vector2.ONE * tile.size).grow(spacing)
	var found: Variant = _terrain.get_footprints(area, ContentFootprint.Effect.FLATTEN)
	# Null (not settled): built without; the source reports the change once settled.
	return found if found != null else [] as Array[ContentFootprint]


func _apply(job: TerrainTileBuilder.Job) -> void:
	var tile: TerrainTile = job.tile
	var mesh: ArrayMesh = ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, job.result.arrays)
	tile.built_version = job.version
	if tile.instance:
		# Rebuilt in place (footprints changed): same node, new mesh, height grid and collider.
		tile.instance.mesh = mesh
		tile.heights = job.result.heights
		tile.colors = job.result.colors if tile.level == 0 else PackedColorArray()
		if tile.body:
			_collision.refresh_collider(tile, _center)
		_terrain.on_tile_rebuilt(tile)
		return

	tile.instance = MeshInstance3D.new()
	tile.instance.name = "Tile_L%d_%d_%d" % [tile.level, tile.coord.x, tile.coord.y]
	tile.instance.material_override = _terrain.material
	tile.instance.position = Vector3(tile.center.x, 0.0, tile.center.y)
	tile.instance.mesh = mesh
	tile.instance.visible = false # _update_drawn_tiles() decides.
	# No owner is set on purpose, so tiles never get serialised into the .tscn.
	_terrain.add_child(tile.instance)
	tile.quads_per_side = job.quads_per_side
	tile.heights = job.result.heights
	tile.colors = job.result.colors if tile.level == 0 else PackedColorArray()
