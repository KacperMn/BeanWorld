class_name MainMenu
extends Control

signal load_game(savefile: String)

enum Screen {
	TITLE,
	LOADING,
	SETTINGS,
}

@onready var title_screen: Control = $TitleScreen
@onready var loading_screen: Control = $LoadingScreen
@onready var settings_screen: Control = $SettingsScreen

var current_screen: Screen = Screen.TITLE

func _ready() -> void:
	show_screen(Screen.TITLE)

func _on_new_game_button_pressed() -> void:
	show_screen(Screen.LOADING)
	await RenderingServer.frame_post_draw
	load_game.emit("generated_world")

func _on_load_game_button_pressed() -> void:
	show_screen(Screen.LOADING)
	await RenderingServer.frame_post_draw
	load_game.emit("test_world")

func _on_options_button_pressed() -> void:
	show_screen(Screen.SETTINGS)

func _on_settings_back_button_pressed() -> void:
	show_screen(Screen.TITLE)

func close_menu() -> void:
	queue_free()

func show_screen(screen: Screen) -> void:
	current_screen = screen
	title_screen.visible = screen == Screen.TITLE
	loading_screen.visible = screen == Screen.LOADING
	settings_screen.visible = screen == Screen.SETTINGS
