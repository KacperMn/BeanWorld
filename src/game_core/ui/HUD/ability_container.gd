class_name AbilityContainer extends VBoxContainer

@onready var ability_slots: Array = [
	$AbilityHUDSlot1,
	$AbilityHUDSlot2,
	$AbilityHUDSlot3,
	$AbilityHUDSlot4,
	$AbilityHUDSlot5,
	$AbilityHUDSlot6
]

const KEY_LABELS: Dictionary[ActionComponent.ActionSlotName, String] = {
	ActionComponent.ActionSlotName.PRIMARY_ACTION: "LMB",
	ActionComponent.ActionSlotName.SECONDARY_ACTION: "RMB",
	ActionComponent.ActionSlotName.ABILITY_1: "1",
	ActionComponent.ActionSlotName.ABILITY_2: "2",
	ActionComponent.ActionSlotName.ABILITY_3: "3",
	ActionComponent.ActionSlotName.ABILITY_4: "4",
}

func set_actions(action_component: ActionComponent) -> void:
	for slot_name: ActionComponent.ActionSlotName in ActionComponent.ActionSlotName.values():
		var hud_slot: AbilityHUDSlot = ability_slots[slot_name]
		hud_slot.set_action(action_component.get_action(slot_name), KEY_LABELS[slot_name])
