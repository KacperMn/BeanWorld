# Main.gd
extends Node

var MAIN_MENU_UID = preload("uid://og0gtlg177wk")
var GAME_CORE_UID = preload("uid://ctiejsn2dc1vc")

var main_menu: Control
var game_core: Node

func _ready() -> void:
	main_menu = MAIN_MENU_UID.instantiate()
	main_menu.load_game.connect(load_game)
	add_child(main_menu)

func load_game(savefile: String) -> void:
	game_core = GAME_CORE_UID.instantiate()
	add_child(game_core)
	game_core.back_to_main.connect(_on_exit_to_main_menu)
	game_core.exit_game.connect(_on_quit)
	# The menu's loading screen stays up (drawn over the world) until the world has loaded.
	await game_core.load_game(savefile)
	main_menu.close_menu()

func _on_exit_to_main_menu() -> void:
	get_tree().paused = false
	game_core.unload_game()
	game_core.queue_free()
	main_menu = MAIN_MENU_UID.instantiate()
	main_menu.load_game.connect(load_game)
	add_child(main_menu)

func _on_quit() -> void:
	get_tree().quit()
