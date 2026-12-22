extends Node

var TEST_WORLD = preload("uid://cg2qbxupgei15")
var GENERATED_WORLD = preload("uid://rxs8vwtjuarj")

signal back_to_main
signal exit_game

## The world only counts as loaded once frames stay under this long (seconds)...
const SMOOTH_FRAME_TIME: float = 0.1
## ...for this long in a row (seconds).
const SMOOTH_DURATION: float = 0.75
## Gives up waiting after this long (seconds) and starts anyway.
const LOAD_TIMEOUT: float = 60.0

@onready var pause_menu = $PauseMenu
@onready var hud: HUD = $HUD

var game_world: Node

var paused: bool = true
var loading: bool = false

func _ready() -> void:
	pause_menu.visible = paused

func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("pause") and game_world != null and not loading:
		toggle_game_paused()
		get_viewport().set_input_as_handled()

## Adds the world and returns (a coroutine) once it has finished loading: the terrain around
## the player is built (Terrain.is_loaded()) and frames have been smooth for a moment. Until
## then the caller's loading screen stays up, the game UI is hidden and the player is frozen,
## so nothing moves (or falls through unbuilt ground) during the startup hitches.
func load_game(savefile: String) -> void:
	if savefile == "test_world":
		game_world = TEST_WORLD.instantiate()
	elif savefile == "generated_world":
		game_world = GENERATED_WORLD.instantiate()
	else:
		pass
	loading = true
	pause_menu.visible = false
	hud.visible = false
	var player: Player = game_world.find_child("Player") as Player
	var player_mode: Node.ProcessMode = Node.PROCESS_MODE_INHERIT
	if player:
		player_mode = player.process_mode
		player.process_mode = Node.PROCESS_MODE_DISABLED
	add_child(game_world)
	hud.bind(player)

	await _wait_until_loaded(game_world.find_child("Terrain") as Terrain)

	if player:
		player.process_mode = player_mode
	hud.visible = true
	loading = false
	toggle_game_paused()


## Waits until `terrain` (may be null) is loaded and frames have stayed smooth while it is.
func _wait_until_loaded(terrain: Terrain) -> void:
	var start: int = Time.get_ticks_msec()
	var smooth: float = 0.0
	var last: int = Time.get_ticks_usec()
	while smooth < SMOOTH_DURATION:
		await get_tree().process_frame
		var now: int = Time.get_ticks_usec()
		var frame: float = (now - last) / 1000000.0
		last = now
		if (Time.get_ticks_msec() - start) / 1000.0 > LOAD_TIMEOUT:
			push_warning("GameCore: the world took over %d s to load; starting anyway." % LOAD_TIMEOUT)
			return
		if frame > SMOOTH_FRAME_TIME or (terrain and not terrain.is_loaded()):
			smooth = 0.0
		else:
			smooth += frame

func unload_game() -> void:
	if game_world:
		game_world.queue_free()
		game_world = null

func toggle_game_paused() -> void:
	paused = !paused
	if paused:
		pause_menu.visible = paused
		get_tree().paused = paused
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	else:
		pause_menu.visible = paused
		get_tree().paused = paused
		Input.mouse_mode = Input.MOUSE_MODE_CAPTURED

func on_back_to_main() -> void:
	back_to_main.emit()

func quit() -> void:
	exit_game.emit()
