class_name TreeEntity
extends Entity
## A tree near the focus as an Entity: trunk collision and health. The world's contents
## (TreeLayer, through ContentEntities) put one over every tree within TreeScatter.entity_radius
## at runtime and pool it again out of range. The tree itself stays drawn by the tree layer's
## MultiMeshes, so this scene has no mesh.
## Trees never move: the movement state machine is switched off. The health bar shows once the
## tree is hurt. Death isn't handled yet.

## Stable content id of the tree ("trees/<cell x>/<cell z>/<spot>", see TreeLayer). The same
## every run; WorldContents.remove() takes it to fell the tree.
var content_id: String
var species: TreeSpecies
## Height of the drawn tree in metres.
var tree_height: float = 0.0


## Places the entity on tree `id` (foot in the world's space). Called by TreeLayer before the
## node enters the tree, on fresh and on pooled entities alike.
func configure(id: String, tree_species: TreeSpecies, foot: Vector3, angle: float,
		trunk_radius: float, height: float) -> void:
	content_id = id
	species = tree_species
	tree_height = height
	position = foot
	rotation = Vector3(0.0, angle, 0.0)
	var collider: CollisionShape3D = get_node(^"EntityCollider")
	var capsule: CapsuleShape3D = collider.shape
	capsule.radius = trunk_radius
	capsule.height = maxf(clampf(height * 0.5, 2.0, 8.0), trunk_radius * 2.0 + 0.1)
	collider.position = Vector3(0.0, capsule.height * 0.5, 0.0)
	if is_node_ready():
		_reset()


func _ready() -> void:
	super()
	movement_component.set_physics_process(false)
	movement_component.set_process(false)
	health_component.health_changed.connect(_on_tree_health_changed)
	_show_hud(false)


## A pooled entity taken for another tree: full health, bar hidden and moved to the new trunk.
func _reset() -> void:
	status_component.set_is_alive(true)
	stats_component.health_stat.set_value_to_max()
	hud.position.y = shape.height + 1.0
	hud._on_health_changed(stats_component.health_stat.current_value)
	_show_hud(false)


func _on_tree_health_changed(_value: float) -> void:
	_show_hud(true)


## The bar's SubViewport only renders while shown, so dozens of trees cost nothing.
func _show_hud(shown: bool) -> void:
	hud.visible = shown
	var viewport: SubViewport = hud.get_node_or_null(^"SubViewport")
	if viewport:
		viewport.render_target_update_mode = SubViewport.UPDATE_WHEN_VISIBLE if shown \
				else SubViewport.UPDATE_DISABLED
