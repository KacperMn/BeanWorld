# ability_hud_slot.gd
class_name AbilityHUDSlot extends VBoxContainer

@onready var icon: ColorRect = $AbilityIcon
@onready var name_label: Label = $NameLabel
@onready var key_label: Label = $KeyLabel

func set_action(action: Action, key: String) -> void:
	key_label.text = key

	if action:
		name_label.text = action.action_name
		icon.color = Color(1, 1, 1, 0.5)
	else:
		name_label.text = "N/A"
		icon.color = Color(0, 0, 0, 0.3)