@tool
class_name Terrain
extends Node3D
## Builds the terrain described by a TerrainGenerator as a quadtree of tiles around the focus:
## small full-detail tiles nearby, ever bigger and coarser tiles further out. This node holds
## the settings and runs three helpers each frame:
## - TerrainQuadtree: tiles, detail levels, worker jobs, meshes.
## - TerrainCollision: heightfield colliders near the focus.
## - TerrainGrass: grass on full-detail tiles near the focus.
## - TerrainTrees: trees over the whole island (models near, billboards far, entities close by).
## - TerrainAtmosphere: sky, haze and sun following the biome around the focus (game only).
## Colours come from `palette`, pushed into the terrain material and from there into the grass
## and tree materials.
## Every job is waited for, and the node waits for running jobs when it leaves the tree.

@export_tool_button("Rebuild") var rebuild_button: Callable = rebuild
@export_tool_button("Roll new seed") var roll_button: Callable = roll_new_seed

## The terrain description. Save it as a .tres to reuse it elsewhere.
@export var generator: TerrainGenerator:
	set(v):
		generator = TerrainUtils.rewatch(generator, v, queue_rebuild)
		queue_rebuild()

## Shader material shared by all tiles. Its "height" parameter is set to the peak height.
@export var material: ShaderMaterial:
	set(v):
		material = v
		_apply_palette()
		_quadtree.set_material(v)
		_grass.mark_stale()
		_trees.mark_stale()

## Colours of each biome: ground, rock, sand, leaves, bark, and sky and light.
@export var palette: WorldPalette:
	set(v):
		palette = TerrainUtils.rewatch(palette, v, _on_palette_changed)
		_on_palette_changed()

@export_group("Tiles")
## Side length of a full-detail tile in metres. Each coarser level doubles it.
@export_range(32.0, 512.0, 16.0) var tile_size: float = 128.0:
	set(v):
		tile_size = v
		queue_rebuild()

## Distance between vertices at full detail, in metres. Each coarser level doubles it.
## Rounded so a tile has a power-of-two number of quads per side (the same at every level).
@export_range(0.5, 8.0, 0.5) var quad_size: float = 2.0:
	set(v):
		quad_size = v
		queue_rebuild()

## Distances from the focus (to a tile's nearest point) where each coarser level starts.
## Three entries = four levels: 128, 256, 512 and 1024 m tiles with 2, 4, 8 and 16 m quads
## (default tile_size and quad_size). Levels are capped where one tile covers the world.
@export var lod_distances: PackedFloat32Array = PackedFloat32Array([256.0, 512.0, 1024.0]):
	set(v):
		var levels_changed: bool = v.size() != lod_distances.size()
		lod_distances = v
		if levels_changed:
			queue_rebuild()
		else:
			_quadtree.invalidate_detail()

## Worker jobs running at the same time. GDScript sampling stops scaling at about 4 threads,
## and more jobs only slow the game's own scripts down.
@export_range(1, 8, 1) var max_jobs: int = 3

## The focus must move this far, in metres, before tile detail is re-evaluated.
@export_range(1.0, 128.0, 1.0) var refresh_distance: float = 16.0

@export_group("Collision")
## Builds heightfield colliders at runtime (never in the editor).
@export var generate_collision: bool = true

## Tiles within this distance of the focus (to their nearest point) get a collider. Keep it
## below the first lod_distances entry, so colliders are full detail.
@export_range(0.0, 2048.0, 16.0) var collision_radius: float = 256.0

## Physics layers of the terrain colliders. Takes effect for colliders built afterwards.
@export_flags_3d_physics var collision_layer: int = 2

@export_group("Grass")
## Grass scattered near the focus on full-detail tiles. Leave empty for no grass.
@export var grass: GrassScatter:
	set(v):
		grass = TerrainUtils.rewatch(grass, v, _on_grass_changed)
		_on_grass_changed()

@export_group("Trees")
## Trees over the whole island: models near the focus, billboards beyond, and at runtime
## entities on the closest ones. Leave empty for no trees.
@export var trees: TreeScatter:
	set(v):
		trees = TerrainUtils.rewatch(trees, v, _on_trees_changed)
		_on_trees_changed()

@export_group("Atmosphere")
## Sun and environment whose colours follow the biome palettes at runtime. Leave empty to
## keep them as they are.
@export var sun: DirectionalLight3D
@export var world_environment: WorldEnvironment

@export_group("Camera clearance")
## Grass and trees between the camera and this node, or very close to the camera, are hidden
## (dithered) so they never block the view of it. Usually the player. Runtime only. The size
## of the clear area is set in the grass and tree materials (camera_clearance group).
@export var clearance_target: Node3D
## Height above clearance_target's origin to keep in view, in metres (e.g. the chest).
@export_range(0.0, 4.0, 0.05, "suffix:m") var clearance_height: float = 1.0

@export_group("")
## Who detail and collision follow. Defaults to the current camera (the editor's in the editor).
@export var focus: Node3D

# Created before the exported properties are assigned, so their setters can use them.
var _collision: TerrainCollision = TerrainCollision.new(self)
var _quadtree: TerrainQuadtree = TerrainQuadtree.new(self, _collision)
var _grass: TerrainGrass = TerrainGrass.new(self, _quadtree)
var _trees: TerrainTrees = TerrainTrees.new(self, _quadtree)
var _atmosphere: TerrainAtmosphere = TerrainAtmosphere.new(self)
var _dirty: bool = false
var _clearance_on: bool = false
var _timer: float = 0.0


func _ready() -> void:
	if generator == null:
		generator = TerrainGenerator.new()
	rebuild()


func _exit_tree() -> void:
	_quadtree.wait_for_jobs()
	_trees.wait_for_jobs()
	_grass.wait_for_jobs()


func _process(delta: float) -> void:
	var center: Vector2 = _focus_xz()
	var changed: bool = _quadtree.collect(center)
	_timer += delta
	if _timer >= 0.25:
		_timer = 0.0
		if _quadtree.needs_refresh(center):
			_quadtree.refresh_detail(center)
			changed = true
		_collision.update(_quadtree.tiles, center)
		_trees.update(center)
		_grass.update(center)
		_atmosphere.update_target(center)
	changed = _quadtree.dispatch() or changed
	_trees.collect(center)
	_trees.dispatch(center)
	_trees.update_view(center)
	_grass.collect(center)
	_grass.dispatch(center)
	_grass.update_view(center)
	_atmosphere.process(delta)
	_update_clearance()
	if changed and Engine.is_editor_hint():
		update_configuration_warnings()


## Hands clearance_target's position to the grass and tree materials (runtime only).
func _update_clearance() -> void:
	var enabled: bool = not Engine.is_editor_hint() and is_instance_valid(clearance_target) \
			and clearance_target.is_inside_tree()
	if not enabled and not _clearance_on:
		return
	_clearance_on = enabled
	var target: Vector3 = clearance_target.global_position + Vector3.UP * clearance_height if enabled else Vector3.ZERO
	_trees.set_clearance(enabled, target)
	_grass.set_clearance(enabled, target)


# --- Building ---------------------------------------------------------------------

func roll_new_seed() -> void:
	if generator == null:
		return
	generator.roll_new_seed()
	rebuild()


func rebuild() -> void:
	_grass.clear()
	_trees.clear()
	if generator == null:
		_quadtree.clear()
		_dirty = false
		return

	# prepare() assigns noise seeds, which emits `changed`, so clear the dirty flag after it.
	generator.prepare()
	_dirty = false
	_grass.mark_stale()
	_trees.mark_stale()
	if material:
		material.set_shader_parameter(&"height", generator.get_peak_height())
	_apply_palette()
	_quadtree.rebuild(generator, _focus_xz())
	if Engine.is_editor_hint():
		update_configuration_warnings()


# --- Focus ------------------------------------------------------------------------

## The focus position in this node's XZ plane.
func _focus_xz() -> Vector2:
	var world: Vector3 = global_position
	if focus:
		world = focus.global_position
	else:
		var camera: Camera3D = _camera()
		if camera:
			world = camera.global_position
	var local: Vector3 = to_local(world)
	return Vector2(local.x, local.z)


func _camera() -> Camera3D:
	if Engine.is_editor_hint():
		# Looked up by name, so exported games never reference the editor-only class.
		var editor: Object = Engine.get_singleton("EditorInterface") \
				if Engine.has_singleton("EditorInterface") else null
		if editor:
			var viewport: SubViewport = editor.get_editor_viewport_3d(0)
			if viewport:
				return viewport.get_camera_3d()
		return null
	var viewport: Viewport = get_viewport()
	return viewport.get_camera_3d() if viewport else null


# --- Editor plumbing ------------------------------------------------------------

func queue_rebuild() -> void:
	_dirty = true
	if Engine.is_editor_hint():
		update_configuration_warnings()


func _on_grass_changed() -> void:
	_grass.mark_stale()


## New colours reach the grass and tree materials when they are rebuilt; trees are scattered
## again, since each one's leaf colour is picked while scattering.
func _on_palette_changed() -> void:
	_apply_palette()
	_grass.mark_stale()
	_trees.mark_stale()


func _apply_palette() -> void:
	if palette and material:
		palette.apply(material)


## Grass keeps clear of trunks, so it follows the trees.
func _on_trees_changed() -> void:
	_trees.mark_stale()
	_grass.mark_stale()


## True once everything around the focus is built: every terrain tile, colliders near the
## focus, the nearby trees (models, billboards, entities) and the grass. For loading screens:
## GameCore waits for this (and for smooth frames) before handing control to the player.
func is_loaded() -> bool:
	if generator == null:
		return true
	if _dirty or _quadtree.pending_count() > 0:
		return false
	var center: Vector2 = _focus_xz()
	if _collision.pending(_quadtree.tiles, center):
		return false
	return _trees.is_loaded(center) and _grass.is_loaded()


## Trunk circles reaching into a square, for the grass: see TerrainTrees.clearings().
func get_tree_clearings(origin: Vector2, size: float) -> Variant:
	return _trees.clearings(origin, size)


func _get_configuration_warnings() -> PackedStringArray:
	var warnings: PackedStringArray = PackedStringArray()
	if generator == null:
		warnings.append("Assign a TerrainGenerator.")
	if _dirty:
		warnings.append("Pending changes. Press Rebuild to apply them.")
	var pending: int = _quadtree.pending_count()
	if pending > 0:
		warnings.append("Building terrain: %d tiles left." % pending)
	if not lod_distances.is_empty() and collision_radius > lod_distances[0]:
		warnings.append("collision_radius reaches past full detail; far colliders follow the coarser meshes.")
	return warnings
