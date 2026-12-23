class_name Character extends DynamicEntity

@onready var facing_direction_node: FacingDirectionNode = $FacingDirectionNode
@onready var action_component: ActionComponent = $ActionComponent
@onready var awareness_component: AwarenessComponent = $AwarenessComponent

@onready var hud: EntityHUD = $EntityHUD

func _ready() -> void:
	awareness_component.setup(self)
	action_component.setup(self, facing_direction_node)
	super()
	setup_hud()

func setup_hud() -> void:
	hud.setup(stats_component.health_stat.max_value, stats_component.health_stat.current_value, shape)

func deal_damage(amount: float, target: Entity) -> void:
	target.hurt(amount, self)
	if target is Character:
		target.combat_component.enter_combat()