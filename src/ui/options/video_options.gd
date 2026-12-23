class_name VideoOptions
extends Control
## The video options screen, shared by the main menu and the pause menu. One row per setting of
## VideoSettings.get_active(), built from ROWS. Changes apply at once (a running world follows
## them live); sliders apply when let go, so dragging doesn't rebuild grass or trees on every
## step. save() stores the player's values (VideoSettings.save_user()); OptionsScreen calls it
## when the screen is left.

signal back_pressed

enum Kind {SLIDER, TOGGLE, CHOICE}

## Each row: [group or label, VideoSettings property, kind, min, max, step, unit, tooltip] for
## sliders; [label, property, Kind.TOGGLE, tooltip]; [label, property, Kind.CHOICE, values,
## tooltip]. A row with only a string is a group heading. "terrain_detail" stands for
## lod_distances (see _get_value()).
const ROWS: Array = [
	["Render distance"],
	["Render distance", &"render_distance", Kind.SLIDER, 2, 32, 1, " chunks",
			"How far the world is loaded and drawn, in chunks of 128 m."],
	["Edge fade", &"render_edge_fade", Kind.SLIDER, 0, 256, 8, " m",
			"The world fades out over this distance before the render distance."],
	["Terrain"],
	["Terrain detail", &"terrain_detail", Kind.SLIDER, 128, 1024, 64, " m",
			"Full terrain detail up to here; each coarser level starts twice as far."],
	["Grass"],
	["Grass distance", &"grass_detail_distance", Kind.SLIDER, 32, 512, 8, " m",
			"How far grass is drawn."],
	["Grass fade", &"grass_detail_fade", Kind.SLIDER, 0, 128, 1, " m",
			"Grass shrinks away over this distance before the grass distance."],
	["Grass density", &"grass_density_scale", Kind.SLIDER, 0.1, 1.0, 0.05, "%",
			"Share of the world's grass that is drawn. Lower is faster."],
	["Full density radius", &"grass_full_density_radius", Kind.SLIDER, 1, 128, 1, " m",
			"Grass is drawn at full density up to here, then thins out."],
	["Thinning per doubling", &"grass_density_falloff", Kind.SLIDER, 0.1, 1.0, 0.05, "%",
			"Share of blades kept each time the distance doubles."],
	["Far density", &"grass_far_density", Kind.SLIDER, 0.0, 1.0, 0.01, "%",
			"Never fewer than this share of blades, however far."],
	["Far blade widening", &"grass_far_widen", Kind.SLIDER, 0.0, 2.0, 0.05, "%",
			"How much wider the most thinned-out blades are drawn."],
	["Trees"],
	["Tree model distance", &"tree_detail_distance", Kind.SLIDER, 32, 1024, 8, " m",
			"Tree models up to here; flat billboards beyond."],
	["Tree crossfade", &"tree_detail_fade", Kind.SLIDER, 0, 256, 1, " m",
			"Models blend into billboards over this distance."],
	["Tree shadow distance", &"tree_shadow_distance", Kind.SLIDER, 0, 1024, 8, " m",
			"Trees cast shadows up to here."],
	["Simple tree shadows", &"tree_shadow_proxies", Kind.TOGGLE,
			"Shadows from simple shapes instead of every leaf. Much faster."],
	["Billboard views", &"tree_billboard_frames", Kind.SLIDER, 4, 16, 1, "",
			"Views baked per tree for its billboard. More turn more smoothly."],
	["Billboard resolution", &"tree_billboard_resolution", Kind.CHOICE, [64, 128, 256, 512],
			"Pixel size of each baked billboard view."],
]

const FONT_SIZE: int = 22
const HEADING_SIZE: int = 28

var _settings: VideoSettings
## Property -> [control, value label (sliders) or null].
var _controls: Dictionary[StringName, Array] = {}
var _dragging: bool = false


func _ready() -> void:
	_settings = VideoSettings.get_active()
	_build()
	refresh()


## Shows the current values (e.g. after they changed elsewhere).
func refresh() -> void:
	for property: StringName in _controls:
		var control: Control = _controls[property][0]
		var value: Variant = _get_value(property)
		if control is HSlider:
			(control as HSlider).set_value_no_signal(value)
			_show_value(property, value)
		elif control is CheckButton:
			(control as CheckButton).set_pressed_no_signal(value)
		elif control is OptionButton:
			var button: OptionButton = control
			for item: int in button.item_count:
				if button.get_item_id(item) == int(value):
					button.select(item)


# --- Building ------------------------------------------------------------------------

func _build() -> void:
	var background: Panel = Panel.new()
	var style: StyleBoxFlat = StyleBoxFlat.new()
	style.bg_color = Color(0.08, 0.08, 0.08, 0.75)
	style.set_corner_radius_all(16)
	background.add_theme_stylebox_override(&"panel", style)
	background.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(background)

	var margin: MarginContainer = MarginContainer.new()
	margin.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	for side: StringName in [&"margin_left", &"margin_right", &"margin_top", &"margin_bottom"]:
		margin.add_theme_constant_override(side, 32)
	add_child(margin)

	var column: VBoxContainer = VBoxContainer.new()
	column.add_theme_constant_override(&"separation", 16)
	margin.add_child(column)

	var title: Label = _label("Video options", 40)
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	column.add_child(title)

	var scroll: ScrollContainer = ScrollContainer.new()
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	column.add_child(scroll)
	var grid: GridContainer = GridContainer.new()
	grid.columns = 3
	grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	grid.add_theme_constant_override(&"h_separation", 24)
	grid.add_theme_constant_override(&"v_separation", 10)
	scroll.add_child(grid)
	for row: Array in ROWS:
		_add_row(grid, row)

	var buttons: HBoxContainer = HBoxContainer.new()
	buttons.alignment = BoxContainer.ALIGNMENT_CENTER
	buttons.add_theme_constant_override(&"separation", 24)
	column.add_child(buttons)
	var reset: Button = _button("Reset to defaults")
	reset.pressed.connect(_on_reset_pressed)
	buttons.add_child(reset)
	var back: Button = _button("Back")
	back.pressed.connect(_on_back_pressed)
	buttons.add_child(back)


func _add_row(grid: GridContainer, row: Array) -> void:
	if row.size() == 1:
		var heading: Label = _label(row[0], HEADING_SIZE)
		heading.add_theme_color_override(&"font_color", Color(1.0, 0.85, 0.55))
		grid.add_child(heading)
		grid.add_child(Control.new())
		grid.add_child(Control.new())
		return
	var property: StringName = row[1]
	var kind: Kind = row[2]
	var name_label: Label = _label(row[0], FONT_SIZE)
	name_label.tooltip_text = row[row.size() - 1]
	name_label.mouse_filter = Control.MOUSE_FILTER_PASS
	grid.add_child(name_label)
	match kind:
		Kind.SLIDER:
			var slider: HSlider = HSlider.new()
			slider.min_value = row[3]
			slider.max_value = row[4]
			slider.step = row[5]
			slider.custom_minimum_size = Vector2(360, 32)
			slider.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			slider.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			slider.tooltip_text = name_label.tooltip_text
			slider.value_changed.connect(_on_slider_changed.bind(property))
			slider.drag_started.connect(func() -> void: _dragging = true)
			slider.drag_ended.connect(_on_slider_released.bind(property, slider))
			grid.add_child(slider)
			var value_label: Label = _label("", FONT_SIZE)
			value_label.custom_minimum_size = Vector2(130, 0)
			value_label.set_meta(&"unit", row[6])
			grid.add_child(value_label)
			_controls[property] = [slider, value_label]
		Kind.TOGGLE:
			var toggle: CheckButton = CheckButton.new()
			toggle.tooltip_text = name_label.tooltip_text
			toggle.toggled.connect(func(on: bool) -> void: _set_value(property, on))
			grid.add_child(toggle)
			grid.add_child(Control.new())
			_controls[property] = [toggle, null]
		Kind.CHOICE:
			var choice: OptionButton = OptionButton.new()
			choice.add_theme_font_size_override(&"font_size", FONT_SIZE)
			choice.tooltip_text = name_label.tooltip_text
			for value: int in row[3]:
				choice.add_item(str(value), value)
			choice.item_selected.connect(func(item: int) -> void:
				_set_value(property, choice.get_item_id(item)))
			grid.add_child(choice)
			grid.add_child(Control.new())
			_controls[property] = [choice, null]


func _label(text: String, font_size: int) -> Label:
	var label: Label = Label.new()
	label.text = text
	label.add_theme_font_size_override(&"font_size", font_size)
	label.add_theme_color_override(&"font_color", Color.WHITE)
	label.add_theme_color_override(&"font_shadow_color", Color(0, 0, 0, 0.8))
	label.add_theme_constant_override(&"shadow_offset_x", 2)
	label.add_theme_constant_override(&"shadow_offset_y", 2)
	return label


## Styled by the menu theme (menu_theme.tres), inherited from the screen.
func _button(text: String) -> Button:
	var button: Button = Button.new()
	button.text = text
	button.custom_minimum_size = Vector2(280, 64)
	button.add_theme_font_size_override(&"font_size", 28)
	return button


# --- Values --------------------------------------------------------------------------

func _get_value(property: StringName) -> Variant:
	if property == &"terrain_detail":
		return _settings.lod_distances[0] if not _settings.lod_distances.is_empty() else 256.0
	return _settings.get(property)


## Applies a value to the active settings (a running world follows at once).
func _set_value(property: StringName, value: Variant) -> void:
	if property == &"terrain_detail":
		# Every coarser level starts twice as far as the one before, so the level count stays.
		var distances: PackedFloat32Array = PackedFloat32Array()
		var distance: float = value
		for level: int in maxi(_settings.lod_distances.size(), 1):
			distances.append(distance)
			distance *= 2.0
		_settings.lod_distances = distances
		return
	if typeof(_settings.get(property)) == TYPE_INT:
		value = int(value)
	if _settings.get(property) != value:
		_settings.set(property, value)


func _show_value(property: StringName, value: Variant) -> void:
	var label: Label = _controls[property][1]
	var unit: String = label.get_meta(&"unit")
	if unit == "%":
		label.text = "%d%%" % roundi(float(value) * 100.0)
	elif float(value) == floorf(float(value)):
		label.text = "%d%s" % [int(value), unit]
	else:
		label.text = "%.1f%s" % [float(value), unit]


func _on_slider_changed(value: float, property: StringName) -> void:
	_show_value(property, value)
	# Keyboard and clicks apply at once; drags apply when let go (_on_slider_released()).
	if not _dragging:
		_set_value(property, value)


func _on_slider_released(value_changed: bool, property: StringName, slider: HSlider) -> void:
	_dragging = false
	if value_changed:
		_set_value(property, slider.value)


func _on_reset_pressed() -> void:
	var defaults: VideoSettings = load(VideoSettings.DEFAULTS_PATH) as VideoSettings
	if defaults == null:
		defaults = VideoSettings.new()
	for property: Dictionary in _settings.get_property_list():
		if property.usage & PROPERTY_USAGE_SCRIPT_VARIABLE and property.usage & PROPERTY_USAGE_STORAGE:
			var value: Variant = defaults.get(property.name)
			if _settings.get(property.name) != value:
				_settings.set(property.name, value)
	refresh()


## Saves the settings to the player's file.
func save() -> void:
	var error: Error = _settings.save_user()
	if error != OK:
		push_warning("VideoOptions: could not save the video settings (error %d)." % error)


func _on_back_pressed() -> void:
	back_pressed.emit()
