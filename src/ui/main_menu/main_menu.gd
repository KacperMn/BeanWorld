class_name MainMenu
extends Control
## The main menu: the title, loading and options screens (each its own scene), one at a time.

signal load_game(savefile: String)

@onready var _screens: MenuScreenSwitcher = $Screens
@onready var _title_screen: TitleScreen = $Screens/TitleScreen
@onready var _loading_screen: MenuScreen = $Screens/LoadingScreen
@onready var _options_screen: OptionsScreen = $Screens/OptionsScreen


func _ready() -> void:
	_title_screen.world_chosen.connect(_on_world_chosen)
	_title_screen.options_requested.connect(_screens.show_screen.bind(_options_screen))
	_options_screen.back_requested.connect(_screens.show_screen.bind(_title_screen))


## Shows the loading screen and asks for the world. The loading screen stays up (drawn over the
## world) until Main closes the menu once the world has loaded.
func _on_world_chosen(world: String) -> void:
	_screens.show_screen(_loading_screen)
	await RenderingServer.frame_post_draw
	load_game.emit(world)


func close_menu() -> void:
	queue_free()
