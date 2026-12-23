@tool
class_name VideoSettings
extends Resource
## How much of the world this client draws, and in how much detail. Per player, never part of
## the world itself: two players in the same world may draw it differently. The world (its
## shape, biomes, what grows where) is described by a WorldDefinition instead.
##
## get_active() is the instance everything reads:
## - In the editor: the project defaults (DEFAULTS_PATH), so editing that file shows live.
## - In the game: a copy of the defaults with the player's own values (USER_PATH) loaded over
##   them. A settings menu changes the active instance and calls save_user().
## Every change emits `changed`; GameWorld applies it live.

const DEFAULTS_PATH: String = "res://src/game_core/settings/default_video_settings.tres"
## The player's values, as plain key = value pairs (a ConfigFile, never a resource, so loading
## it can't run code).
const USER_PATH: String = "user://video_settings.cfg"
const USER_SECTION: String = "video"

@export_group("Render distance")
## How far the world is loaded around the focus, in chunks. A chunk is one full-detail terrain
## tile (Terrain.tile_size metres). Terrain, contents and their billboards beyond are not
## built, and are freed when the focus moves away; nothing is drawn past it. 0 = the whole world.
@export_range(0, 64, 1, "suffix:chunks") var render_distance: int = 10:
	set(v):
		render_distance = v
		emit_changed()

## The world fades out (dithered) over this many metres before the render distance.
@export_range(0.0, 256.0, 1.0, "suffix:m") var render_edge_fade: float = 48.0:
	set(v):
		render_edge_fade = v
		emit_changed()

@export_group("Terrain")
## Distances from the focus (to a tile's nearest point) where each coarser terrain level
## starts. Three entries = four levels: 128, 256, 512 and 1024 m tiles with 2, 4, 8 and 16 m
## quads (default tile and quad size). Levels are capped where one tile covers the world.
@export var lod_distances: PackedFloat32Array = PackedFloat32Array([256.0, 512.0, 1024.0]):
	set(v):
		lod_distances = v
		emit_changed()

@export_group("Grass")
## Grass is drawn up to here from the focus, in metres (and only scattered within it).
@export_range(8.0, 1024.0, 1.0, "suffix:m") var grass_detail_distance: float = 170.0:
	set(v):
		grass_detail_distance = v
		emit_changed()

## Blades shrink away over this many metres before grass_detail_distance.
@export_range(0.0, 256.0, 0.5, "suffix:m") var grass_detail_fade: float = 59.5:
	set(v):
		grass_detail_fade = v
		emit_changed()

## Share of the world's grass density drawn (1 = as the world describes it). Lower is faster.
@export_range(0.1, 1.0, 0.01) var grass_density_scale: float = 1.0:
	set(v):
		grass_density_scale = v
		emit_changed()

## Full density and the finest blade mesh within this distance of the focus, in metres. Each
## doubling of the distance beyond it is a coarser band: fewer blades (grass_density_falloff)
## and a simpler mesh (GrassScatter.blade_meshes). The blades left are drawn wider to make up
## for the gaps.
@export_range(1.0, 256.0, 1.0, "suffix:m") var grass_full_density_radius: float = 16.0:
	set(v):
		grass_full_density_radius = v
		emit_changed()

## Share of blades kept each time the distance doubles: 0.5 = half at 32 m, a quarter at 64 m
## (with grass_full_density_radius 16). Smooth in between, so the bands don't show as rings.
@export_range(0.1, 1.0, 0.01) var grass_density_falloff: float = 0.5:
	set(v):
		grass_density_falloff = v
		emit_changed()

## Never fewer than this share of blades, however far.
@export_range(0.0, 1.0, 0.01) var grass_far_density: float = 0.05:
	set(v):
		grass_far_density = v
		emit_changed()

## How much wider the most thinned-out blades get (0.6 = 60% wider).
@export_range(0.0, 2.0, 0.01) var grass_far_widen: float = 1.15:
	set(v):
		grass_far_widen = v
		emit_changed()

@export_group("Trees")
## Tree models are drawn up to here from the focus, in metres; billboards beyond.
@export_range(8.0, 1024.0, 1.0, "suffix:m") var tree_detail_distance: float = 350.0:
	set(v):
		tree_detail_distance = v
		emit_changed()

## Models crossfade (dithered) into their billboards over this many metres before
## tree_detail_distance.
@export_range(0.0, 256.0, 0.5, "suffix:m") var tree_detail_fade: float = 50.0:
	set(v):
		tree_detail_fade = v
		emit_changed()

## Tree models cast shadows within this distance (by cell).
@export_range(0.0, 1024.0, 1.0, "suffix:m") var tree_shadow_distance: float = 100.0:
	set(v):
		tree_shadow_distance = v
		emit_changed()

## Shadows come from cheap stand-ins (bark plus a few opaque blobs for the foliage, see
## TreeModel.shadow_mesh) instead of the leaf cards. Alpha-tested leaves drawn into every
## shadow cascade are the costliest part of trees; off gives exact leaf shadows.
@export var tree_shadow_proxies: bool = true:
	set(v):
		tree_shadow_proxies = v
		emit_changed()

## Views baked around each tree model for its billboard. More turn more smoothly, at more
## texture memory.
@export_range(4, 16, 1) var tree_billboard_frames: int = 8:
	set(v):
		tree_billboard_frames = v
		emit_changed()

## Pixel size of one baked billboard view.
@export_range(32, 512, 16) var tree_billboard_resolution: int = 128:
	set(v):
		tree_billboard_resolution = v
		emit_changed()


static var _active: VideoSettings


## The settings everything draws with (see the class description).
static func get_active() -> VideoSettings:
	if _active == null:
		var defaults: VideoSettings = load(DEFAULTS_PATH) as VideoSettings
		if defaults == null:
			defaults = VideoSettings.new()
		if Engine.is_editor_hint():
			_active = defaults
		else:
			_active = defaults.duplicate() as VideoSettings
			_active.load_user()
	return _active


## Loads the player's values (USER_PATH) over this instance. Unknown keys and values of the
## wrong type are ignored.
func load_user() -> void:
	var config: ConfigFile = ConfigFile.new()
	if config.load(USER_PATH) != OK:
		return
	for property: Dictionary in _stored_properties():
		var key: String = property.name
		if not config.has_section_key(USER_SECTION, key):
			continue
		var value: Variant = config.get_value(USER_SECTION, key)
		if typeof(value) == property.type:
			set(key, value)


## Saves every value to USER_PATH.
func save_user() -> Error:
	var config: ConfigFile = ConfigFile.new()
	for property: Dictionary in _stored_properties():
		config.set_value(USER_SECTION, property.name, get(property.name))
	return config.save(USER_PATH)


## Render distance in metres for chunks `chunk_size` metres wide (INF when unlimited).
func get_render_radius(chunk_size: float) -> float:
	return INF if render_distance <= 0 else render_distance * chunk_size


func _stored_properties() -> Array[Dictionary]:
	var stored: Array[Dictionary] = []
	for property: Dictionary in get_property_list():
		if property.usage & PROPERTY_USAGE_SCRIPT_VARIABLE and property.usage & PROPERTY_USAGE_STORAGE:
			stored.append(property)
	return stored
