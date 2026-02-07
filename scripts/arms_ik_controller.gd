extends Node3D
class_name ArmsIKController

var skeleton: Skeleton3D
var weapon_manager: WeaponManager

var left_ik: SkeletonIK3D
var right_ik: SkeletonIK3D

var left_target: Marker3D
var right_target: Marker3D

var left_hand_bone := ""
var right_hand_bone := ""
var left_root_bone := ""
var right_root_bone := ""

var ik_ready := false

func _ready() -> void:
	await get_tree().create_timer(0.5).timeout
	_setup()

func _setup() -> void:
	skeleton = _find_skeleton(get_parent())
	if not skeleton:
		push_error("ArmsIKController: No skeleton found!")
		return

	print("IK Setup - Found skeleton: ", skeleton.name)

	# Find bone names dynamically
	_find_bone_names()

	if left_hand_bone.is_empty() or right_hand_bone.is_empty():
		push_error("ArmsIKController: Could not find hand bones!")
		return

	if left_root_bone.is_empty() or right_root_bone.is_empty():
		push_error("ArmsIKController: Could not find arm root bones!")
		return

	weapon_manager = _find_weapon_manager()
	if not weapon_manager:
		push_error("ArmsIKController: No weapon manager found!")
		return

	print("IK Setup - Found weapon manager")

	# Create IK targets
	left_target = Marker3D.new()
	left_target.name = "LeftIKTarget"
	add_child(left_target)

	right_target = Marker3D.new()
	right_target.name = "RightIKTarget"
	add_child(right_target)

	# Wait a frame before setting up IK
	await get_tree().process_frame

	# Setup left arm IK
	left_ik = SkeletonIK3D.new()
	left_ik.name = "LeftArmIK"
	left_ik.root_bone = left_root_bone
	left_ik.tip_bone = left_hand_bone
	left_ik.use_magnet = true
	left_ik.magnet = Vector3(-0.5, -0.2, -0.3)
	left_ik.override_tip_basis = true
	left_ik.interpolation = 0.0
	skeleton.add_child(left_ik)
	left_ik.target_node = left_target.get_path()

	# Setup right arm IK
	right_ik = SkeletonIK3D.new()
	right_ik.name = "RightArmIK"
	right_ik.root_bone = right_root_bone
	right_ik.tip_bone = right_hand_bone
	right_ik.use_magnet = true
	right_ik.magnet = Vector3(0.7, -0.2, -0.4)
	right_ik.override_tip_basis = true
	right_ik.interpolation = 0.0
	skeleton.add_child(right_ik)
	right_ik.target_node = right_target.get_path()

	# Wait another frame then start
	await get_tree().process_frame

	if left_ik:
		left_ik.start()
		print("Left arm IK started")
	if right_ik:
		right_ik.start()
		print("Right arm IK started")

	ik_ready = true
	print("IK Setup - Complete!")

func _find_bone_names() -> void:
	print("Scanning skeleton bones...")
	for i in skeleton.get_bone_count():
		var bone_name = skeleton.get_bone_name(i)
		var lower = bone_name.to_lower()

		# Find hand bones (not finger bones)
		if "hand" in lower and not "thumb" in lower and not "index" in lower and not "middle" in lower and not "ring" in lower and not "little" in lower and not "pinky" in lower:
			if "l_" in lower or "left" in lower:
				left_hand_bone = bone_name
				print("  Found left hand: ", bone_name)
			elif "r_" in lower or "right" in lower:
				right_hand_bone = bone_name
				print("  Found right hand: ", bone_name)

		# Find upper arm bones (IK root)
		if "upper" in lower and "arm" in lower:
			if "l_" in lower or "left" in lower:
				left_root_bone = bone_name
				print("  Found left upper arm: ", bone_name)
			elif "r_" in lower or "right" in lower:
				right_root_bone = bone_name
				print("  Found right upper arm: ", bone_name)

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

func _process(delta: float) -> void:
	if not ik_ready or not skeleton or not weapon_manager:
		return

	var has_weapon = weapon_manager.has_weapon()
	var target_interp = 1.0 if has_weapon else 0.0

	if left_ik:
		left_ik.interpolation = lerp(left_ik.interpolation, target_interp, 10.0 * delta)
	if right_ik:
		right_ik.interpolation = lerp(right_ik.interpolation, target_interp, 10.0 * delta)

	if has_weapon:
		_update_ik_targets()

func _update_ik_targets() -> void:
	# Get grip transforms directly from weapon for accurate positioning
	var current_weapon = weapon_manager.current_weapon
	if not current_weapon:
		return

	if current_weapon.left_grip and left_target:
		left_target.global_transform = current_weapon.left_grip.global_transform
	if current_weapon.right_grip and right_target:
		right_target.global_transform = current_weapon.right_grip.global_transform
