@tool
class_name GameWorld
extends Node3D
## A generated world around the focus. Runs its two children, which never touch each other
## directly:
## - Terrain: the ground and its decorators (grass).
## - WorldContents: everything standing in the world (trees; placed contents later). The
##   terrain learns about contents only through their footprints (see WorldContents).
## What the world is comes from `definition` (WorldDefinition); how far and how detailed this
## client draws it from VideoSettings.get_active(). Both are applied live when they change.
## Also runs what belongs to the world as a whole: the focus, the world-wide shader values
## (WorldShading), the wind, the atmosphere (WorldAtmosphere) and the camera clearance.
## Terrain and contents share this node's space: keep both children at the origin.

## Seconds between the slower updates: tile detail, colliders, cells to load, atmosphere.
const TICK_INTERVAL: float = 0.25

## Metres between the rings searched for a spawn point.
const SPAWN_SEARCH_STEP: float = 8.0
## The search gives up this far from where it started.
const SPAWN_SEARCH_RADIUS: float = 2048.0
## Steepest ground a spawn point may be on, in degrees.
const SPAWN_MAX_SLOPE: float = 25.0
## Metres between the samples measuring the slope at a spawn point.
const SPAWN_SLOPE_STEP: float = 2.0
## Spawn points keep this far from contents' footprints (tree trunks, buildings), in metres.
const SPAWN_CLEARANCE: float = 1.5

@export_tool_button("Rebuild") var rebuild_button: Callable = rebuild
@export_tool_button("Roll new seed") var roll_button: Callable = roll_new_seed

## The world: seed, size, terrain, decorators and contents. Save it as a .tres to reuse it.
@export var definition: WorldDefinition:
	set(v):
		_watch_definition(definition, v)
		definition = v
		queue_rebuild()

@export var terrain: Terrain
@export var contents: WorldContents

## Who detail, loading and collision follow. Defaults to the current camera (the editor's in
## the editor).
@export var focus: Node3D

@export_group("Wind")
## Direction the wind blows towards, in this node's XZ plane. Grass and trees sway in it.
@export var wind_direction: Vector2 = Vector2(1.0, 0.3):
	set(v):
		wind_direction = v
		_apply_wind()

## Sway of a tree 10 m above its foot, in metres (grass bends by its material's wind_bend share
## of it). 0 = still.
@export_range(0.0, 2.0, 0.01, "suffix:m") var wind_strength: float = 0.25:
	set(v):
		wind_strength = v
		_apply_wind()

## How fast things sway, and how fast gusts travel over the grass.
@export_range(0.0, 5.0, 0.01) var wind_speed: float = 1.1:
	set(v):
		wind_speed = v
		_apply_wind()

@export_group("Atmosphere")
## Sun and environment whose colours follow the biome palettes at runtime. Leave empty to
## keep them as they are. The environment itself is environment/world_environment.tres.
@export var sun: DirectionalLight3D
@export var world_environment: WorldEnvironment

@export_group("Editor view")
## Show the environment's fog in the editor. Off, the fog is only switched off in the
## renderer: the Environment resource keeps its settings, and the game always has fog.
@export var editor_fog: bool = false:
	set(v):
		editor_fog = v
		_apply_editor_fog()
## Limit the editor view to the render distance (VideoSettings), with its dithered edge. Off,
## the editor loads the terrain of the whole world and draws it without an edge. Contents
## (trees) still load only within the render distance. The game always uses the limit.
@export var editor_render_distance: bool = false:
	set(v):
		editor_render_distance = v
		if is_node_ready():
			_apply_render_distance()

@export_group("Camera clearance")
## Grass between the camera and this node, or very close to the camera, is dithered away so
## it never blocks the view. Usually the player. Runtime only; leave empty for none.
@export var clearance_target: Node3D
## Height above clearance_target's origin to keep in view, in metres (e.g. the chest).
@export_range(0.0, 4.0, 0.05, "suffix:m") var clearance_height: float = 1.0
## Radius of the clear cone at the target, around the line from the camera to the target. The
## cone narrows towards the camera.
@export_range(0.0, 10.0, 0.05, "suffix:m") var clearance_radius: float = 5.0
## Grass within this distance of the camera is hidden too.
@export_range(0.0, 10.0, 0.05, "suffix:m") var clearance_near: float = 5.0

var _video: VideoSettings
var _atmosphere: WorldAtmosphere = WorldAtmosphere.new(self)
var _dirty: bool = false
var _built: bool = false ## rebuild() ran with the current children.
var _clearance_active: bool = false
var _focus_world: Vector3 = Vector3.INF ## Focus last handed to the shaders.
var _tick_timer: float = 0.0


func _ready() -> void:
	_video = VideoSettings.get_active()
	_video.changed.connect(_on_video_changed)
	rebuild()


func _exit_tree() -> void:
	if contents:
		contents.wait_for_jobs()
	if terrain:
		terrain.wait_for_jobs()


func _process(delta: float) -> void:
	if Engine.is_editor_hint():
		_apply_editor_fog()
	if not _built:
		return
	var center: Vector2 = _focus_xz()
	contents.process(center)
	var changed: bool = terrain.process(center)
	_tick_timer += delta
	if _tick_timer >= TICK_INTERVAL:
		_tick_timer = 0.0
		contents.update(center)
		changed = terrain.update(center) or changed
		_atmosphere.update_target(center)
	_atmosphere.process(delta)
	_update_shader_focus(center)
	_update_clearance()
	if changed and Engine.is_editor_hint():
		update_configuration_warnings()


## True once everything near the focus is built: the terrain under everything drawn in full
## detail (see get_loaded_radius()), colliders, the grass and the nearby contents (models,
## billboards, entities). Coarser terrain further out may still be filling in at the horizon.
## For loading screens: GameCore waits for this (and for smooth frames) before handing control
## to the player.
func is_loaded() -> bool:
	if not _built:
		return definition == null
	if _dirty:
		return false
	var center: Vector2 = _focus_xz()
	return terrain.is_loaded(center, get_loaded_radius()) and contents.is_loaded(center)


## How far around the focus the terrain must be built to count as loaded: the ground under
## everything drawn in full detail (colliders, grass and tree models).
func get_loaded_radius() -> float:
	var radius: float = terrain.collision_radius if terrain else 0.0
	if terrain:
		radius = maxf(radius, terrain.get_footprint_reach())
	if _video:
		radius = maxf(radius, _video.tree_detail_distance)
	return minf(radius, get_render_radius())


## Ground height at a point of this node's XZ plane, with contents' levelled ground applied.
func get_ground_height(x: float, z: float) -> float:
	if not _built:
		return 0.0
	return contents.get_ground_height(definition.terrain, Vector2(x, z))


## Height of the built ground mesh at a point of this node's XZ plane (a ray down onto the
## terrain colliders), or NAN where no collider is built yet.
func get_surface_height(x: float, z: float) -> float:
	if terrain == null or not is_inside_tree():
		return NAN
	var top: float = definition.terrain.get_peak_height() + 100.0 if definition else 10000.0
	var query: PhysicsRayQueryParameters3D = PhysicsRayQueryParameters3D.create(
			to_global(Vector3(x, top, z)), to_global(Vector3(x, -top, z)), terrain.collision_layer)
	var hit: Dictionary = get_world_3d().direct_space_state.intersect_ray(query)
	return to_local(hit.position).y if not hit.is_empty() else NAN


# --- Spawning ---------------------------------------------------------------------

## The nearest good place to `near` (this node's XZ plane) to put a player, searching outward
## in rings: on land, within the base relief (between the terrain's land_base and
## land_base + relief_height, so not on a mountain or in the sea), on gentle ground and clear
## of contents whose footprints are known. The height is the built ground mesh's where it
## exists, else the terrain's. Returns `near` at the terrain's height if nothing fits.
func find_spawn_point(near: Vector2 = Vector2.ZERO) -> Vector3:
	var generator: TerrainGenerator = get_generator()
	if generator == null or not _built:
		return Vector3(near.x, 0.0, near.y)
	var lowest: float = generator.land_base
	var highest: float = generator.land_base + generator.relief_height
	var max_rise: float = tan(deg_to_rad(SPAWN_MAX_SLOPE)) * SPAWN_SLOPE_STEP
	var ring: int = 0
	while ring * SPAWN_SEARCH_STEP <= SPAWN_SEARCH_RADIUS:
		var radius: float = ring * SPAWN_SEARCH_STEP
		var points: int = maxi(1, ceili(TAU * radius / SPAWN_SEARCH_STEP))
		for index: int in points:
			var angle: float = TAU * index / points
			var candidate: Vector2 = near + Vector2(cos(angle), sin(angle)) * radius
			var height: float = get_ground_height(candidate.x, candidate.y)
			if height < lowest or height > highest:
				continue
			var rise_x: float = absf(get_ground_height(candidate.x + SPAWN_SLOPE_STEP, candidate.y) - height)
			var rise_z: float = absf(get_ground_height(candidate.x, candidate.y + SPAWN_SLOPE_STEP) - height)
			if rise_x > max_rise or rise_z > max_rise:
				continue
			if _blocked_by_contents(candidate):
				continue
			var surface: float = get_surface_height(candidate.x, candidate.y)
			return Vector3(candidate.x, surface if not is_nan(surface) else height, candidate.y)
		ring += 1
	push_warning("GameWorld: no spawn point within %d m of %s; spawning there anyway." % [SPAWN_SEARCH_RADIUS, near])
	return Vector3(near.x, get_ground_height(near.x, near.y), near.y)


## True if a footprint of contents (known so far) is within SPAWN_CLEARANCE of `point`.
func _blocked_by_contents(point: Vector2) -> bool:
	var area: Rect2 = Rect2(point, Vector2.ZERO).grow(SPAWN_CLEARANCE)
	var effects: int = ContentFootprint.Effect.CLEAR_DECORATORS | ContentFootprint.Effect.BLOCK_CONTENTS
	var found: Variant = contents.get_footprints(area, effects)
	if found == null:
		return false # Not scattered here yet; checked again once loaded (see GameCore).
	return ContentFootprint.any_contains(found, point, SPAWN_CLEARANCE)


func get_generator() -> TerrainGenerator:
	return definition.terrain if definition else null


# --- Building ---------------------------------------------------------------------

func roll_new_seed() -> void:
	if definition == null:
		return
	definition.roll_new_seed()
	rebuild()


func rebuild() -> void:
	if not is_node_ready():
		return
	_built = false
	if _video == null:
		_video = VideoSettings.get_active()
	if terrain == null or contents == null:
		update_configuration_warnings()
		return
	terrain.contents = contents
	contents.ground_material = terrain.material
	contents.ground_pending = terrain.is_ground_pending
	if definition == null:
		contents.rebuild(null, _video)
		terrain.rebuild(null, _video, Vector2.ZERO)
		_dirty = false
		update_configuration_warnings()
		return

	# prepare() assigns noise seeds, which emits `changed`, so clear the dirty flag after it.
	definition.prepare()
	_watch_definition(definition, definition)
	_dirty = false
	WorldShading.set_peak_height(definition.terrain.get_peak_height())
	_apply_biome_palettes()
	_apply_wind()
	_apply_render_distance()
	var center: Vector2 = _focus_xz()
	contents.rebuild(definition, _video)
	terrain.rebuild(definition, _video, center)
	contents.set_footprint_radius(terrain.get_footprint_reach())
	_built = true
	update_configuration_warnings()


## The terrain changed shape: shown as pending until rebuilt (Rebuild button), since a rebuild
## of the whole world is costly.
func queue_rebuild() -> void:
	_dirty = true
	if is_node_ready():
		update_configuration_warnings()


## The terrain material changed: trees copy its ground colours.
func on_terrain_material_changed() -> void:
	if contents and terrain:
		contents.ground_material = terrain.material
		contents.mark_stale()


# --- World-wide shader values ---------------------------------------------------------

## Render distance in metres (INF when unlimited); a chunk is one full-detail terrain tile.
func get_render_radius() -> float:
	if _video == null or terrain == null:
		return INF
	return _video.get_render_radius(terrain.tile_size)


## Hands the render distance to the terrain, the contents and every shader
## (shading/render_distance.gdshaderinc, where a radius of 0 means no limit).
## In the editor with editor_render_distance off, the terrain loads everything and nothing
## is cut off.
func _apply_render_distance() -> void:
	var radius: float = get_render_radius()
	var unlimited: bool = Engine.is_editor_hint() and not editor_render_distance
	if terrain:
		terrain.set_render_radius(INF if unlimited else radius)
	if contents:
		contents.set_render_radius(radius)
	if unlimited or is_inf(radius):
		WorldShading.set_render_distance(0.0, 0.0)
	else:
		WorldShading.set_render_distance(radius, _video.render_edge_fade if _video else 0.0)


## Editor only: switches the fog off in the renderer unless editor_fog is set. Sent every
## frame, because any edit of the Environment sends its fog to the renderer again. The
## resource itself is never changed, so nothing editor-only can be saved into it.
func _apply_editor_fog() -> void:
	if not Engine.is_editor_hint() or world_environment == null or world_environment.environment == null:
		return
	var environment: Environment = world_environment.environment
	RenderingServer.environment_set_fog(environment.get_rid(), environment.fog_enabled and editor_fog,
			environment.fog_light_color, environment.fog_light_energy, environment.fog_sun_scatter,
			environment.fog_density, environment.fog_height, environment.fog_height_density,
			environment.fog_aerial_perspective, environment.fog_sky_affect,
			environment.fog_mode as int as RenderingServer.EnvironmentFogMode)


## Hands the wind to every grass and tree shader.
func _apply_wind() -> void:
	WorldShading.set_wind(wind_direction, wind_strength, wind_speed)


func _apply_biome_palettes() -> void:
	var generator: TerrainGenerator = get_generator()
	if generator and generator.biomes:
		WorldShading.set_biome_palettes(generator.biomes.get_biome_list())


## Per frame: hands the focus to every shader (render distance, tree crossfade, grass).
func _update_shader_focus(center: Vector2) -> void:
	var world: Vector3 = to_global(Vector3(center.x, 0.0, center.y))
	if world == _focus_world:
		return
	_focus_world = world
	WorldShading.set_focus(world)


# --- Camera clearance -------------------------------------------------------------

## Per frame: hands the point to keep in view to the grass (runtime only).
func _update_clearance() -> void:
	var active: bool = not Engine.is_editor_hint() and is_instance_valid(clearance_target) \
			and clearance_target.is_inside_tree()
	if not active and not _clearance_active:
		return
	_clearance_active = active
	if active:
		var target: Vector3 = clearance_target.global_position + Vector3.UP * clearance_height
		terrain.set_clearance(true, target, clearance_radius, clearance_near)
	else:
		terrain.set_clearance(false, Vector3.ZERO, 0.0, 0.0)


# --- Focus ------------------------------------------------------------------------

## The focus position in this node's XZ plane.
func _focus_xz() -> Vector2:
	var world: Vector3 = global_position
	if focus:
		world = focus.global_position
	else:
		var camera: Camera3D = _active_camera()
		if camera:
			world = camera.global_position
	var local: Vector3 = to_local(world)
	return Vector2(local.x, local.z)


func _active_camera() -> Camera3D:
	if Engine.is_editor_hint():
		# Looked up by name, so exported games never reference the editor-only class.
		var editor: Object = Engine.get_singleton("EditorInterface") \
				if Engine.has_singleton("EditorInterface") else null
		if editor:
			var editor_viewport: SubViewport = editor.get_editor_viewport_3d(0)
			if editor_viewport:
				return editor_viewport.get_camera_3d()
		return null
	var viewport: Viewport = get_viewport()
	return viewport.get_camera_3d() if viewport else null


# --- Change handling --------------------------------------------------------------

## Follows the definition's own changes and those of each level's resource separately, so only
## what depends on the changed level is rebuilt.
func _watch_definition(old_definition: WorldDefinition, new_definition: WorldDefinition) -> void:
	for watched: WorldDefinition in [old_definition, new_definition]:
		if watched == null:
			continue
		WorldUtils.unwatch(watched, _on_definition_changed)
		WorldUtils.unwatch(watched.terrain, queue_rebuild)
		WorldUtils.rewatch_signal(watched.terrain, null, &"appearance_changed", _on_biome_appearance_changed)
		WorldUtils.unwatch(watched.grass, _on_grass_changed)
		WorldUtils.unwatch(watched.trees, _on_trees_changed)
	if new_definition == null:
		return
	WorldUtils.watch(new_definition, _on_definition_changed)
	WorldUtils.watch(new_definition.terrain, queue_rebuild)
	WorldUtils.rewatch_signal(null, new_definition.terrain, &"appearance_changed", _on_biome_appearance_changed)
	WorldUtils.watch(new_definition.grass, _on_grass_changed)
	WorldUtils.watch(new_definition.trees, _on_trees_changed)


## Seed, size or a level's resource changed.
func _on_definition_changed() -> void:
	_watch_definition(definition, definition)
	queue_rebuild()


## The grass's world settings changed.
func _on_grass_changed() -> void:
	if terrain:
		terrain.mark_grass_stale()
		if contents:
			contents.set_footprint_radius(terrain.get_footprint_reach())


## The trees changed: they are scattered again, and grass follows their new footprints.
func _on_trees_changed() -> void:
	if contents:
		contents.mark_stale()
	if terrain:
		terrain.mark_grass_stale()


## A biome's palette or vegetation changed: new colours for the shaders, and grass and trees
## are scattered again (coverage and species, and each tree's leaf colour is picked while
## scattering). The terrain's shape stays.
func _on_biome_appearance_changed() -> void:
	_apply_biome_palettes()
	_on_trees_changed()


func _on_video_changed() -> void:
	_apply_render_distance()
	if not _built:
		return
	terrain.apply_video(_video)
	contents.set_video(_video)
	contents.set_footprint_radius(terrain.get_footprint_reach())


func _get_configuration_warnings() -> PackedStringArray:
	var warnings: PackedStringArray = PackedStringArray()
	if definition == null:
		warnings.append("Assign a WorldDefinition.")
	if terrain == null:
		warnings.append("Assign the Terrain child.")
	if contents == null:
		warnings.append("Assign the WorldContents child.")
	if _dirty:
		warnings.append("Pending changes. Press Rebuild to apply them.")
	if terrain == null:
		return warnings
	var pending: int = terrain.pending_count()
	if pending > 0:
		warnings.append("Building terrain: %d tiles left." % pending)
	var radius: float = get_render_radius()
	if terrain.collision_radius > radius:
		warnings.append("The terrain's collision_radius reaches past the render distance; nothing is loaded there.")
	if _video and _video.grass_detail_distance > radius:
		warnings.append("The video settings' grass detail distance reaches past the render distance; no grass grows beyond it.")
	if _video and not _video.lod_distances.is_empty() and terrain.collision_radius > _video.lod_distances[0]:
		warnings.append("The terrain's collision_radius reaches past full detail; far colliders follow the coarser meshes.")
	return warnings
