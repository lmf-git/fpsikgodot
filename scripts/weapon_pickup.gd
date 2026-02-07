extends RigidBody3D
class_name WeaponPickup

@export var weapon_resource: WeaponResource

var weapon_scene: PackedScene
var weapon_model: Node3D

@onready var mesh: MeshInstance3D = $MeshInstance3D
@onready var collision: CollisionShape3D = $CollisionShape3D

func _ready() -> void:
	add_to_group("weapon_pickup")
	if weapon_resource:
		weapon_scene = weapon_resource.weapon_scene
		_update_visual()

func setup(resource: WeaponResource) -> void:
	weapon_resource = resource
	weapon_scene = resource.weapon_scene
	call_deferred("_update_visual")

func _update_visual() -> void:
	if not weapon_resource or not weapon_resource.weapon_scene:
		return

	# Hide the placeholder mesh
	if mesh:
		mesh.visible = false

	# Remove old weapon model if exists
	if weapon_model:
		weapon_model.queue_free()
		weapon_model = null

	# Instance the actual weapon scene and extract just the model
	var weapon_instance = weapon_resource.weapon_scene.instantiate()

	# Find the Model node in the weapon
	var model_node = weapon_instance.get_node_or_null("Model")
	if model_node:
		# Reparent the model to this pickup
		model_node.get_parent().remove_child(model_node)
		_clear_owner_recursive(model_node)
		add_child(model_node)
		weapon_model = model_node
		weapon_instance.queue_free()
	else:
		# No separate Model node, use the whole weapon but disable script
		weapon_instance.set_script(null)
		_clear_owner_recursive(weapon_instance)
		add_child(weapon_instance)
		weapon_model = weapon_instance

func _clear_owner_recursive(node: Node) -> void:
	node.owner = null
	for child in node.get_children():
		_clear_owner_recursive(child)

	# Scale down slightly for pickup appearance
	if weapon_model:
		weapon_model.scale = Vector3(0.9, 0.9, 0.9)
