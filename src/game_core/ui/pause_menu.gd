class_name PauseMenu
extends CanvasLayer
## The pause overlay: the pause screen and the options screen, one at a time. Opens on the
## pause screen each time; hiding it while the options are open saves them (OptionsScreen).

signal back_to_game
signal exit_to_main
signal quit

@onready var _screens: MenuScreenSwitcher = $PauseMenu/Screens
@onready var _pause_screen: PauseScreen = $PauseMenu/Screens/PauseScreen
@onready var _options_screen: OptionsScreen = $PauseMenu/Screens/OptionsScreen


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	visibility_changed.connect(_on_visibility_changed)
	_pause_screen.continue_requested.connect(back_to_game.emit)
	_pause_screen.options_requested.connect(_screens.show_screen.bind(_options_screen))
	_pause_screen.exit_to_main_requested.connect(exit_to_main.emit)
	_pause_screen.quit_requested.connect(quit.emit)
	_options_screen.back_requested.connect(_screens.show_screen.bind(_pause_screen))


func set_paused(paused: bool) -> void:
	visible = paused


func _on_visibility_changed() -> void:
	if not visible:
		_screens.show_first()
