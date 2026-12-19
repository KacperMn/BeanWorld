extends Node

var TEST_WORLD = preload("uid://cg2qbxupgei15")
var GENERATED_WORLD = preload("uid://rxs8vwtjuarj")

signal back_to_main
signal exit_game

@onready var pause_menu = $PauseMenu
@onready var hud: HUD = $HUD

var game_world: Node

var paused: bool = true

func _ready() -> void:
	pause_menu.visible = paused

func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("pause") and game_world != null:
		toggle_game_paused()
		get_viewport().set_input_as_handled()

func load_game(savefile: String) -> void:
	if savefile == "test_world":
		game_world = TEST_WORLD.instantiate()
	elif savefile == "generated_world":
		game_world = GENERATED_WORLD.instantiate()
	else:
		pass
	add_child(game_world)
	hud.bind(game_world.find_child("Player") as Player)
	toggle_game_paused()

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
