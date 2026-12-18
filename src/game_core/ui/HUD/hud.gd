class_name HUD extends CanvasLayer

@onready var health_bar: ProgressBar = $Root/HealthBar
@onready var ability_slots_container: AbilityContainer = $Root/AbilityContainer

var bound_health_component: HealthComponent

func bind(player: Player) -> void:
	if bound_health_component:
		bound_health_component.health_changed.disconnect(_on_health_changed)

	bound_health_component = player.health_component
	bound_health_component.health_changed.connect(_on_health_changed)
	_on_health_changed(bound_health_component.stats_component.health_stat.current_value)
	ability_slots_container.set_actions(player.action_component)

func _exit_tree() -> void:
	if bound_health_component and bound_health_component.health_changed.is_connected(_on_health_changed):
		bound_health_component.health_changed.disconnect(_on_health_changed)
	bound_health_component = null

func _on_health_changed(current: float) -> void:
	health_bar.max_value = bound_health_component.stats_component.health_stat.max_value
	health_bar.value = current
