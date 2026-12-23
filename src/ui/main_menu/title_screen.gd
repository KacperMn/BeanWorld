class_name TitleScreen
extends MenuScreen
## The main menu's first screen: pick a world or open the options.

## A world was picked; its name as GameCore.load_game() expects it.
signal world_chosen(world: String)
signal options_requested


func _on_generated_world_button_pressed() -> void:
	world_chosen.emit("generated_world")


func _on_test_world_button_pressed() -> void:
	world_chosen.emit("test_world")


func _on_options_button_pressed() -> void:
	options_requested.emit()
