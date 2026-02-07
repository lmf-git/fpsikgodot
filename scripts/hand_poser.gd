extends Node3D
class_name HandPoser

## Curls fingers into a grip pose when holding a weapon

var skeleton: Skeleton3D
var weapon_manager: WeaponManager

var finger_bones: Array[int] = []
var is_gripping := false
var grip_amount := 0.0

const GRIP_SPEED := 8.0
const FINGER_CURL_ANGLE := deg_to_rad(70.0)
const THUMB_CURL_ANGLE := deg_to_rad(30.0)

func _ready() -> void:
	await get_tree().create_timer(0.5).timeout
	_setup()

func _setup() -> void:
	skeleton = _find_skeleton(get_parent())
	if not skeleton:
		push_warning("HandPoser: No skeleton found!")
		return

	weapon_manager = _find_weapon_manager()
	if not weapon_manager:
		push_warning("HandPoser: No weapon manager found!")
		return

	# Find all finger bones
	for i in skeleton.get_bone_count():
		var bone_name = skeleton.get_bone_name(i)
		var lower = bone_name.to_lower()

		# Find finger bones (thumb, index, middle, ring, little/pinky)
		if "thumb" in lower or "index" in lower or "middle" in lower or "ring" in lower or "little" in lower or "pinky" in lower:
			finger_bones.append(i)
			print("HandPoser: Found finger bone [", i, "] ", bone_name)

	print("HandPoser: Setup complete, found ", finger_bones.size(), " finger bones")

func _process(delta: float) -> void:
	if not skeleton or not weapon_manager:
		return

	var has_weapon = weapon_manager.has_weapon()
	var target_grip = 1.0 if has_weapon else 0.0
	grip_amount = lerp(grip_amount, target_grip, GRIP_SPEED * delta)

	if grip_amount > 0.01:
		_apply_grip_pose()

func _apply_grip_pose() -> void:
	for bone_idx in finger_bones:
		var bone_name = skeleton.get_bone_name(bone_idx).to_lower()

		# Determine curl angle based on finger type
		var curl_angle: float
		if "thumb" in bone_name:
			curl_angle = THUMB_CURL_ANGLE * grip_amount
		else:
			curl_angle = FINGER_CURL_ANGLE * grip_amount

		# Apply rotation around X axis (curl inward)
		var curl_rotation = Basis(Vector3.RIGHT, curl_angle)
		var new_basis = curl_rotation * skeleton.get_bone_rest(bone_idx).basis

		skeleton.set_bone_pose_rotation(bone_idx, new_basis.get_rotation_quaternion())

func _find_skeleton(node: Node) -> Skeleton3D:
	if node is Skeleton3D:
		return node
	for child in node.get_children():
		var found = _find_skeleton(child)
		if found:
			return found
	return null

func _find_weapon_manager() -> WeaponManager:
	var current = get_parent()
	while current:
		# Check both old and new paths
		var wm = current.get_node_or_null("BodyAimPivot/WeaponManager")
		if wm:
			return wm
		wm = current.get_node_or_null("CameraPivot/WeaponManager")
		if wm:
			return wm
		for child in current.get_children():
			if child is WeaponManager:
				return child
		current = current.get_parent()
	return null
