class_name Entity extends CharacterBody3D
## Base of everything that lives in the world and can be hit: collider, animation tree, stats,
## status, health and combat. Doesn't move on its own (see DynamicEntity) and has no HUD
## (see Character).

@export var stats_component: StatsComponent
@onready var status_component: StatusComponent = StatusComponent.new()

## Getters rather than @onready, so they're usable before the node enters the tree (child nodes
## exist right after instantiate()), e.g. by TreeEntity.configure().
var collider: CollisionShape3D:
	get: return $EntityCollider
var shape: CapsuleShape3D:
	get: return collider.shape

@onready var health_component: HealthComponent = $HealthComponent
@onready var combat_component: CombatComponent = $CombatComponent

func _ready() -> void:
	setup_health_component()
	combat_component.setup(status_component)
	stats_component.initialize_stats()

func apply_status_effect(effect: StatusEffect) -> void:
	add_child(effect)

func hurt(amount: float, instigator: Entity = null) -> void:
	if status_component.is_invulnerable or status_component.is_alive == false:
		return
	health_component.hurt(amount)
	if instigator:
		combat_component.enter_combat()

func deal_damage(amount: float, target: Entity) -> void:
	target.hurt(amount, self)
	combat_component.enter_combat()

func heal(amount: float) -> void:
	if status_component.is_alive == false:
		return
	health_component.heal(amount)

func receive_healing(amount: float, _instigator: Entity = null) -> void:
	heal(amount)

func revive() -> void:
	if status_component.is_alive:
		return
	status_component.set_is_alive(true)
	health_component.revive()

func _on_death() -> void:
	status_component.set_is_alive(false)

func setup_health_component() -> void:
	health_component.setup(stats_component)
