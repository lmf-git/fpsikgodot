extends StaticBody3D
class_name Fence

## A hip-level obstacle that the player can mantle/vault over

@export var fence_height := 0.5  # Height from node origin to top edge

func _ready() -> void:
	add_to_group("mantleable")

func get_top_y() -> float:
	# If we can find a mesh, use its actual extents
	for child in get_children():
		if child is MeshInstance3D and child.mesh is BoxMesh:
			return global_position.y + child.mesh.size.y / 2.0
	return global_position.y + fence_height

func get_forward() -> Vector3:
	return global_transform.basis.z

func get_right() -> Vector3:
	return global_transform.basis.x

func get_half_width() -> float:
	# Try to get width from collision shape
	for child in get_children():
		if child is CollisionShape3D and child.shape is BoxShape3D:
			return child.shape.size.x / 2.0
	return 1.0
