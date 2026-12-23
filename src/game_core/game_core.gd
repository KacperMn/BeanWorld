extends Node

var TEST_WORLD = preload("uid://cg2qbxupgei15")
var GENERATED_WORLD = preload("uid://rxs8vwtjuarj")
## Put into generated worlds (GameWorld) at a spawn point; other worlds bring their own Player.
var PLAYER_SCENE = preload("uid://c1j8jtmg0krv3")

signal back_to_main
signal exit_game

## The world only counts as loaded once frames stay under this long (seconds)...
const SMOOTH_FRAME_TIME: float = 0.1
## ...for this long in a row (seconds).
const SMOOTH_DURATION: float = 0.75
## Gives up waiting after this long (seconds) and starts anyway.
const LOAD_TIMEOUT: float = 60.0
## A spawned player starts this high above the ground (its origin is at its feet), so it
## settles onto the collider instead of starting in it.
const SPAWN_LIFT: float = 0.25
## Generated worlds look for a spawn point nearest this point of their XZ plane.
const SPAWN_ORIGIN: Vector2 = Vector2.ZERO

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

## Adds the world and returns (a coroutine) once it has finished loading: the world around
## the player is built (GameWorld.is_loaded()) and frames have been smooth for a moment. Until
## then the caller's loading screen stays up, the game UI is hidden and the player is frozen,
## so nothing moves (or falls through unbuilt ground) during the startup hitches.
## A generated world has no player of its own: one is spawned at the spawn point nearest
## SPAWN_ORIGIN (GameWorld.find_spawn_point()), so the world loads around it. Once loaded, the
## point is checked again against the built ground and the contents now known (it may move
## off a tree trunk) before the player is released.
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
	add_child(game_world)
	var world: GameWorld = game_world as GameWorld
	var player: Player
	if world:
		player = PLAYER_SCENE.instantiate() as Player
		player.position = world.find_spawn_point(SPAWN_ORIGIN) + Vector3.UP * SPAWN_LIFT
	else:
		player = game_world.find_child("Player") as Player
	var player_mode: Node.ProcessMode = Node.PROCESS_MODE_INHERIT
	if player:
		player_mode = player.process_mode
		player.process_mode = Node.PROCESS_MODE_DISABLED
	if world:
		world.add_child(player)
		world.focus = player
		world.clearance_target = player
	hud.bind(player)

	await _wait_until_loaded(world)

	if world:
		var settled: Vector3 = world.find_spawn_point(Vector2(player.position.x, player.position.z))
		player.position = settled + Vector3.UP * SPAWN_LIFT
	if player:
		player.process_mode = player_mode
	hud.visible = true
	loading = false
	toggle_game_paused()


## Waits until `world` (may be null) is loaded and frames have stayed smooth while it is.
func _wait_until_loaded(world: GameWorld) -> void:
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
		if frame > SMOOTH_FRAME_TIME or (world and not world.is_loaded()):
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
