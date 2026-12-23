class_name DynamicEntity extends Entity
## An Entity that moves: adds the movement state machine.

@onready var movement_component: MovementComponent = $MovementComponent

func _ready() -> void:
	super()
	movement_component.setup(stats_component, status_component, self as CharacterBody3D)
