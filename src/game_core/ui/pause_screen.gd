class_name PauseScreen
extends MenuScreen
## The pause menu's first screen.

signal continue_requested
signal options_requested
signal exit_to_main_requested
signal quit_requested


func _on_continue_game_button_pressed() -> void:
	continue_requested.emit()


func _on_options_button_pressed() -> void:
	options_requested.emit()


func _on_back_to_menu_button_pressed() -> void:
	exit_to_main_requested.emit()


func _on_exit_game_button_pressed() -> void:
	quit_requested.emit()
