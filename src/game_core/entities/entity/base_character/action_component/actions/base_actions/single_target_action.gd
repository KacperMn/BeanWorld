class_name SingleTargetAction extends Action

@export var max_range: float = 3.0
@export_flags_3d_physics var target_mask: int = 1 | 8 ## Entity and Tree.

func on_activate() -> void:
	var hit := _cast_ray()
	if hit:
		apply_effects(effects, hit)

func _cast_ray() -> Entity:
	var origin_node: Node3D = _owner.facing_direction_node
	var from := origin_node.global_position
	var to := from - origin_node.global_basis.z * max_range

	var query := PhysicsRayQueryParameters3D.create(from, to, target_mask, [_owner.get_rid()])
	var result := _owner.get_world_3d().direct_space_state.intersect_ray(query)

	if result.is_empty():
		return null
	return result.collider as Entity