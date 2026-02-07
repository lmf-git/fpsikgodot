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

var spine_idx := -1
var chest_idx := -1
var upper_chest_idx := -1
var neck_idx := -1
var head_idx := -1

var original_spine_pose: Transform3D
var original_chest_pose: Transform3D
var original_upper_chest_pose: Transform3D
var original_neck_pose: Transform3D
var original_head_pose: Transform3D

# Head yaw tracking
var head_yaw := 0.0
var target_head_yaw := 0.0
const HEAD_YAW_DEADZONE := 0.15
const HEAD_YAW_MAX := 0.4
const HEAD_YAW_SPEED := 6.0
var last_player_yaw := 0.0

var ladder_controller: LadderClimbController
var mantle_controller: MantleController
var climb_blend := 0.0  # 0 = normal, 1 = climbing/mantling (suppresses spine rotation)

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

	# Find ladder and mantle controllers
	var parent = get_parent()
	for child in parent.get_children():
		if child is LadderClimbController:
			ladder_controller = child
		if child is MantleController:
			mantle_controller = child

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
			skeleton.set_bone_pose(spine_idx, original_spine_pose)
		if chest_idx >= 0:
			skeleton.set_bone_pose(chest_idx, original_chest_pose)
		if upper_chest_idx >= 0:
			skeleton.set_bone_pose(upper_chest_idx, original_upper_chest_pose)
		if not is_fps_character:
			if neck_idx >= 0:
				skeleton.set_bone_pose(neck_idx, original_neck_pose)
			if head_idx >= 0:
				skeleton.set_bone_pose(head_idx, original_head_pose)
		return

	# Reduce pitch influence during climbing blend
	pitch *= (1.0 - climb_blend)
	var pitch_per_bone = pitch / 4.0

	if spine_idx >= 0:
		var pose = original_spine_pose
		pose.basis = pose.basis * Basis(Vector3.RIGHT, pitch_per_bone)
		skeleton.set_bone_pose(spine_idx, pose)

	if chest_idx >= 0:
		var pose = original_chest_pose
		pose.basis = pose.basis * Basis(Vector3.RIGHT, pitch_per_bone)
		skeleton.set_bone_pose(chest_idx, pose)

	if upper_chest_idx >= 0:
		var pose = original_upper_chest_pose
		pose.basis = pose.basis * Basis(Vector3.RIGHT, pitch_per_bone)
		skeleton.set_bone_pose(upper_chest_idx, pose)

	# Skip neck/head rotation for FPS character (they're hidden anyway)
	if is_fps_character:
		return

	if neck_idx >= 0:
		var pose = original_neck_pose
		pose.basis = pose.basis * Basis(Vector3.RIGHT, pitch_per_bone)
		pose.basis = pose.basis * Basis(Vector3.UP, head_yaw * 0.5)
		skeleton.set_bone_pose(neck_idx, pose)

	if head_idx >= 0:
		var pose = original_head_pose
		pose.basis = pose.basis * Basis(Vector3.UP, head_yaw * 0.5)
		skeleton.set_bone_pose(head_idx, pose)
