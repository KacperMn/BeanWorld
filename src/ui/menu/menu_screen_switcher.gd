class_name MenuScreenSwitcher
extends Control
## Shows one of its MenuScreen children at a time; the first one at start.

signal screen_changed(screen: MenuScreen)

## The screen on display.
var current: MenuScreen


func _ready() -> void:
	for child: Node in get_children():
		if child is MenuScreen:
			(child as MenuScreen).visible = false
	show_first()


## Shows the given screen (a child of this switcher) and hides the one before it.
func show_screen(screen: MenuScreen) -> void:
	if screen == current:
		return
	if current != null:
		current.visible = false
		current._screen_left()
	current = screen
	screen.visible = true
	screen._screen_entered()
	screen_changed.emit(screen)


## Goes back to the first screen (e.g. when the menu is closed and opened again).
func show_first() -> void:
	for child: Node in get_children():
		if child is MenuScreen:
			show_screen(child as MenuScreen)
			return
