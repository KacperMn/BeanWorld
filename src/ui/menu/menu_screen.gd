class_name MenuScreen
extends Control
## One screen of a menu (title, loading, options, pause...), each its own scene. A
## MenuScreenSwitcher shows one of its MenuScreen children at a time and calls the hooks below.
## Screens only report what the player chose (through their own signals); the menu that holds
## them decides what happens next.


## Called each time the switcher shows this screen.
func _screen_entered() -> void:
	pass


## Called when the switcher shows another screen instead of this one.
func _screen_left() -> void:
	pass
