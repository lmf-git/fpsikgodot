extends Node3D
class_name UpperBodyFollow

## Makes the upper body bones follow the camera pitch and head follows yaw

@export var enable_head_yaw := true  # Set to false for FPS character
@export var is_fps_character := false  # Disables head/neck rotation for FPS

var skeleton: Skeleton3D
var camera_pivot: Node3D
var player: Node3D

const SPINE_BONE := "characters3d.com___Spine"
const CHEST_BONE := "characters3d.com___Chest"
const UPPER_CHEST_BONE := "characters3d.com___Upper_Chest"
const NECK_BONE := "characters3d.com___Neck"
const HEAD_BONE := "characters3d.com___Head"
const L_SHOULDER_BONE := "characters3d.com___L_Shoulder"
const R_SHOULDER_BONE := "characters3d.com___R_Shoulder"
const L_UPPER_ARM_BONE := "characters3d.com___L_Upper_Arm"
const R_UPPER_ARM_BONE := "characters3d.com___R_Upper_Arm"

var spine_idx := -1
var chest_idx := -1
var upper_chest_idx := -1
var neck_idx := -1
var head_idx := -1
var l_shoulder_idx := -1
var r_shoulder_idx := -1
var l_upper_arm_idx := -1
var r_upper_arm_idx := -1

var original_spine_pose: Transform3D
var original_chest_pose: Transform3D
var original_upper_chest_pose: Transform3D
var original_neck_pose: Transform3D
var original_head_pose: Transform3D
var original_l_shoulder_pose: Transform3D
var original_r_shoulder_pose: Transform3D
var original_l_upper_arm_pose: Transform3D
var original_r_upper_arm_pose: Transform3D

# Head yaw tracking
var head_yaw := 0.0
var target_head_yaw := 0.0
const HEAD_YAW_DEADZONE := 0.15
const HEAD_YAW_MAX := 0.4
const HEAD_YAW_SPEED := 6.0
var last_player_yaw := 0.0

var ladder_controller: LadderClimbController
var mantle_controller: MantleController
var foot_ik_controller: FootIKController
var ragdoll_controller: RagdollController
var climb_blend := 0.0  # 0 = normal, 1 = climbing/mantling (suppresses spine rotation)

# Walk animation state
var walk_shoulder_twist := 0.0  # Counter-rotation for arm swing effect
var walk_lean_forward := 0.0  # Forward lean into movement
var walk_lean_lateral := 0.0  # Side lean into turns
var walk_spine_twist := 0.0  # Spine twist from turning
var walk_arm_swing := 0.0  # Arm swing angle (positive = left arm forward, right arm back)

# Target poses for ragdoll spring forces (ragdoll_controller reads these)
var target_bone_poses: Dictionary = {}  # bone_idx → local Transform3D

func _ready() -> void:
	await get_tree().create_timer(0.25).timeout
	_setup()

func _setup() -> void:
	skeleton = _find_skeleton(get_parent())
	if not skeleton:
		push_error("UpperBodyFollow: No skeleton found!")
		return

	player = _find_player()
	if player:
		camera_pivot = player.get_node_or_null("CameraPivot")
		last_player_yaw = player.rotation.y

	if not camera_pivot and not player.has_method("get_body_pitch"):
		push_error("UpperBodyFollow: No camera pivot or body pitch found!")
		return

	spine_idx = skeleton.find_bone(SPINE_BONE)
	chest_idx = skeleton.find_bone(CHEST_BONE)
	upper_chest_idx = skeleton.find_bone(UPPER_CHEST_BONE)
	neck_idx = skeleton.find_bone(NECK_BONE)
	head_idx = skeleton.find_bone(HEAD_BONE)
	l_shoulder_idx = skeleton.find_bone(L_SHOULDER_BONE)
	r_shoulder_idx = skeleton.find_bone(R_SHOULDER_BONE)
	l_upper_arm_idx = skeleton.find_bone(L_UPPER_ARM_BONE)
	r_upper_arm_idx = skeleton.find_bone(R_UPPER_ARM_BONE)

	if spine_idx >= 0:
		original_spine_pose = skeleton.get_bone_pose(spine_idx)
	if chest_idx >= 0:
		original_chest_pose = skeleton.get_bone_pose(chest_idx)
	if upper_chest_idx >= 0:
		original_upper_chest_pose = skeleton.get_bone_pose(upper_chest_idx)
	if neck_idx >= 0:
		original_neck_pose = skeleton.get_bone_pose(neck_idx)
	if head_idx >= 0:
		original_head_pose = skeleton.get_bone_pose(head_idx)
	if l_shoulder_idx >= 0:
		original_l_shoulder_pose = skeleton.get_bone_pose(l_shoulder_idx)
	if r_shoulder_idx >= 0:
		original_r_shoulder_pose = skeleton.get_bone_pose(r_shoulder_idx)
	if l_upper_arm_idx >= 0:
		original_l_upper_arm_pose = skeleton.get_bone_pose(l_upper_arm_idx)
	if r_upper_arm_idx >= 0:
		original_r_upper_arm_pose = skeleton.get_bone_pose(r_upper_arm_idx)

	# Find sibling controllers
	var parent = get_parent()
	for child in parent.get_children():
		if child is LadderClimbController:
			ladder_controller = child
		if child is MantleController:
			mantle_controller = child
		if child is FootIKController:
			foot_ik_controller = child
		if child is RagdollController:
			ragdoll_controller = child

	print("UpperBodyFollow setup complete (FPS mode: ", is_fps_character, ")")

func _find_skeleton(node: Node) -> Skeleton3D:
	if node is Skeleton3D:
		return node
	for child in node.get_children():
		var found = _find_skeleton(child)
		if found:
			return found
	return null

func _find_player() -> Node:
	var current = get_parent()
	while current:
		if current is CharacterBody3D:
			return current
		current = current.get_parent()
	return null

func _process(delta: float) -> void:
	if not skeleton or not player:
		return

	# Detect climbing/mantling state and smoothly blend
	var is_climbing = ladder_controller and ladder_controller.is_on_ladder()
	var is_mantling = mantle_controller and mantle_controller.is_mantling()
	var target_climb_blend = 1.0 if (is_climbing or is_mantling) else 0.0
	climb_blend = lerpf(climb_blend, target_climb_blend, 6.0 * delta)

	# Head yaw only for third person (disable while climbing)
	if enable_head_yaw and not is_fps_character and climb_blend < 0.5:
		var current_yaw = player.rotation.y
		var yaw_delta = current_yaw - last_player_yaw
		last_player_yaw = current_yaw

		target_head_yaw -= yaw_delta
		target_head_yaw = clamp(target_head_yaw, -HEAD_YAW_MAX, HEAD_YAW_MAX)

		if abs(target_head_yaw) < HEAD_YAW_DEADZONE:
			target_head_yaw = lerp(target_head_yaw, 0.0, delta * 4.0)

		head_yaw = lerp(head_yaw, target_head_yaw, HEAD_YAW_SPEED * delta)
	else:
		head_yaw = lerp(head_yaw, 0.0, 6.0 * delta)
		last_player_yaw = player.rotation.y

	# Get body pitch from player (inverted because character rotated 180°)
	var pitch = 0.0
	if player.has_method("get_body_pitch"):
		pitch = -player.get_body_pitch()
	elif camera_pivot:
		pitch = -camera_pivot.rotation.x

	# Fully suppress spine/head rotation during climbing (body faces wall)
	if climb_blend > 0.99:
		# Reset all bones to original pose - climbing IK controls everything
		if spine_idx >= 0:
			target_bone_poses[spine_idx] = original_spine_pose
			if not _is_bone_simulated(spine_idx):
				skeleton.set_bone_pose(spine_idx, original_spine_pose)
		if chest_idx >= 0:
			target_bone_poses[chest_idx] = original_chest_pose
			if not _is_bone_simulated(chest_idx):
				skeleton.set_bone_pose(chest_idx, original_chest_pose)
		if upper_chest_idx >= 0:
			target_bone_poses[upper_chest_idx] = original_upper_chest_pose
			if not _is_bone_simulated(upper_chest_idx):
				skeleton.set_bone_pose(upper_chest_idx, original_upper_chest_pose)
		if not is_fps_character:
			if neck_idx >= 0:
				target_bone_poses[neck_idx] = original_neck_pose
				if not _is_bone_simulated(neck_idx):
					skeleton.set_bone_pose(neck_idx, original_neck_pose)
			if head_idx >= 0:
				target_bone_poses[head_idx] = original_head_pose
				if not _is_bone_simulated(head_idx):
					skeleton.set_bone_pose(head_idx, original_head_pose)
		return

	# Reduce pitch influence during climbing blend
	pitch *= (1.0 - climb_blend)
	var pitch_per_bone = pitch / 4.0

	# Walk-responsive upper body animation
	_update_walk_animation(delta)

	if spine_idx >= 0:
		var pose = original_spine_pose
		pose.basis = pose.basis * Basis(Vector3.RIGHT, pitch_per_bone)
		pose.basis = pose.basis * Basis(Vector3.UP, walk_shoulder_twist * 0.4 + walk_spine_twist * 0.5)
		pose.basis = pose.basis * Basis(Vector3.RIGHT, walk_lean_forward * 0.5)
		pose.basis = pose.basis * Basis(Vector3.FORWARD, walk_lean_lateral * 0.5)
		target_bone_poses[spine_idx] = pose
		if not _is_bone_simulated(spine_idx):
			skeleton.set_bone_pose(spine_idx, pose)

	if chest_idx >= 0:
		var pose = original_chest_pose
		pose.basis = pose.basis * Basis(Vector3.RIGHT, pitch_per_bone)
		pose.basis = pose.basis * Basis(Vector3.UP, walk_shoulder_twist * 0.6 + walk_spine_twist * 0.3)
		pose.basis = pose.basis * Basis(Vector3.RIGHT, walk_lean_forward * 0.3)
		pose.basis = pose.basis * Basis(Vector3.FORWARD, walk_lean_lateral * 0.3)
		target_bone_poses[chest_idx] = pose
		if not _is_bone_simulated(chest_idx):
			skeleton.set_bone_pose(chest_idx, pose)

	if upper_chest_idx >= 0:
		var pose = original_upper_chest_pose
		pose.basis = pose.basis * Basis(Vector3.RIGHT, pitch_per_bone)
		pose.basis = pose.basis * Basis(Vector3.UP, walk_shoulder_twist * 0.3)
		pose.basis = pose.basis * Basis(Vector3.RIGHT, walk_lean_forward * 0.2)
		target_bone_poses[upper_chest_idx] = pose
		if not _is_bone_simulated(upper_chest_idx):
			skeleton.set_bone_pose(upper_chest_idx, pose)

	# Skip neck/head rotation for FPS character (they're hidden anyway)
	if is_fps_character:
		return

	if neck_idx >= 0:
		var pose = original_neck_pose
		pose.basis = pose.basis * Basis(Vector3.RIGHT, pitch_per_bone)
		pose.basis = pose.basis * Basis(Vector3.UP, head_yaw * 0.5)
		target_bone_poses[neck_idx] = pose
		if not _is_bone_simulated(neck_idx):
			skeleton.set_bone_pose(neck_idx, pose)

	if head_idx >= 0:
		var pose = original_head_pose
		pose.basis = pose.basis * Basis(Vector3.UP, head_yaw * 0.5)
		target_bone_poses[head_idx] = pose
		if not _is_bone_simulated(head_idx):
			skeleton.set_bone_pose(head_idx, pose)

	# Arm swing — always compute target, only set_bone_pose if not simulated
	var has_weapon = "weapon_manager" in player and player.weapon_manager and player.weapon_manager.has_weapon()
	if not has_weapon:
		if l_upper_arm_idx >= 0:
			var pose = original_l_upper_arm_pose
			pose.basis = pose.basis * Basis(Vector3.RIGHT, -walk_arm_swing)
			target_bone_poses[l_upper_arm_idx] = pose
			if not _is_bone_simulated(l_upper_arm_idx):
				skeleton.set_bone_pose(l_upper_arm_idx, pose)
		if r_upper_arm_idx >= 0:
			var pose = original_r_upper_arm_pose
			pose.basis = pose.basis * Basis(Vector3.RIGHT, walk_arm_swing)
			target_bone_poses[r_upper_arm_idx] = pose
			if not _is_bone_simulated(r_upper_arm_idx):
				skeleton.set_bone_pose(r_upper_arm_idx, pose)

func _is_bone_simulated(bone_idx: int) -> bool:
	if not ragdoll_controller or bone_idx < 0:
		return false
	return ragdoll_controller.is_bone_simulated(bone_idx) if ragdoll_controller.has_method("is_bone_simulated") else false

func _update_walk_animation(delta: float) -> void:
	if not player or climb_blend > 0.5:
		walk_shoulder_twist = lerpf(walk_shoulder_twist, 0.0, 8.0 * delta)
		walk_lean_forward = lerpf(walk_lean_forward, 0.0, 8.0 * delta)
		walk_lean_lateral = lerpf(walk_lean_lateral, 0.0, 8.0 * delta)
		walk_spine_twist = lerpf(walk_spine_twist, 0.0, 8.0 * delta)
		walk_arm_swing = lerpf(walk_arm_swing, 0.0, 8.0 * delta)
		return

	var vel = player.velocity
	var speed_2d = Vector2(vel.x, vel.z).length()
	var is_walking = speed_2d > 0.5

	if not is_walking:
		walk_shoulder_twist = lerpf(walk_shoulder_twist, 0.0, 6.0 * delta)
		walk_lean_forward = lerpf(walk_lean_forward, 0.0, 6.0 * delta)
		walk_lean_lateral = lerpf(walk_lean_lateral, 0.0, 6.0 * delta)
		walk_spine_twist = lerpf(walk_spine_twist, 0.0, 6.0 * delta)
		walk_arm_swing = lerpf(walk_arm_swing, 0.0, 6.0 * delta)
		return

	# Shoulder counter-rotation: twist based on step cycle from foot IK
	var target_twist := 0.0
	if foot_ik_controller:
		var t = foot_ik_controller.step_progress
		# Left stepping = shoulders twist right (positive), right = twist left
		# Sine wave through step for smooth motion
		var twist_amount = sin(t * PI) * 0.08  # ~4.5 degrees max
		if foot_ik_controller.left_state == FootIKController.FootState.STEPPING:
			target_twist = twist_amount
		elif foot_ik_controller.right_state == FootIKController.FootState.STEPPING:
			target_twist = -twist_amount
	walk_shoulder_twist = lerpf(walk_shoulder_twist, target_twist, 10.0 * delta)

	# Forward lean: lean into movement direction
	var move_dir = Vector3(vel.x, 0, vel.z).normalized()
	var player_forward = -player.global_transform.basis.z
	var forward_dot = move_dir.dot(player_forward)
	# Lean forward when moving forward, less when strafing/backing
	var target_lean_fwd = clampf(forward_dot, -0.3, 1.0) * 0.04 * (speed_2d / 5.0)
	walk_lean_forward = lerpf(walk_lean_forward, target_lean_fwd, 6.0 * delta)

	# Lateral lean: lean into strafe direction
	var player_right = player.global_transform.basis.x
	var lateral_dot = move_dir.dot(player_right)
	var target_lean_lat = lateral_dot * -0.03 * (speed_2d / 5.0)
	walk_lean_lateral = lerpf(walk_lean_lateral, target_lean_lat, 6.0 * delta)

	# Spine twist during turning (yaw velocity)
	var current_yaw = player.rotation.y
	var yaw_delta = current_yaw - last_player_yaw
	# Wrap around -PI to PI
	if yaw_delta > PI:
		yaw_delta -= TAU
	elif yaw_delta < -PI:
		yaw_delta += TAU
	var target_spine_twist = clampf(yaw_delta * 2.0, -0.1, 0.1)
	walk_spine_twist = lerpf(walk_spine_twist, target_spine_twist, 8.0 * delta)

	# Arm swing: opposite to same-side leg
	var target_arm_swing := 0.0
	if foot_ik_controller:
		var t = foot_ik_controller.step_progress
		var swing_amount = sin(t * PI) * 0.4  # ~23 degrees max
		# Left leg stepping → left arm goes back (negative swing), right arm forward
		if foot_ik_controller.left_state == FootIKController.FootState.STEPPING:
			target_arm_swing = -swing_amount
		elif foot_ik_controller.right_state == FootIKController.FootState.STEPPING:
			target_arm_swing = swing_amount
	walk_arm_swing = lerpf(walk_arm_swing, target_arm_swing, 10.0 * delta)

func reset_walk_state() -> void:
	walk_shoulder_twist = 0.0
	walk_lean_forward = 0.0
	walk_lean_lateral = 0.0
	walk_spine_twist = 0.0
	walk_arm_swing = 0.0
	head_yaw = 0.0
	target_head_yaw = 0.0
	climb_blend = 0.0
	if player:
		last_player_yaw = player.rotation.y
