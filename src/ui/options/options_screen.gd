class_name OptionsScreen
extends MenuScreen
## The options screen, used by both the main menu and the pause menu. Shows the current
## values when entered and saves the player's settings when left.

signal back_requested

@onready var _video_options: VideoOptions = $VideoOptions


func _ready() -> void:
	_video_options.back_pressed.connect(back_requested.emit)


func _screen_entered() -> void:
	_video_options.refresh()


func _screen_left() -> void:
	_video_options.save()
