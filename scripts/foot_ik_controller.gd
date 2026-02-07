extends Node3D
class_name FootIKController

## Adjusts feet positions using IK to match terrain (stairs, ramps, uneven ground)

@export var enabled := true
@export var ray_length := 1.5
@export var foot_offset := 0.05  # Height above ground
@export var hip_adjustment_speed := 8.0
@export var foot_ik_speed := 12.0
@export var max_step_height := 0.5

var skeleton: Skeleton3D
var player: CharacterBody3D

# Bone indices
var left_upper_leg_idx := -1
var left_lower_leg_idx := -1
var left_foot_idx := -1
var right_upper_leg_idx := -1
var right_lower_leg_idx := -1
var right_foot_idx := -1
var hips_idx := -1

# IK nodes
var left_ik: SkeletonIK3D
var right_ik: SkeletonIK3D
var left_target: Marker3D
var right_target: Marker3D

# Raycasts for ground detection
var left_ray: RayCast3D
var right_ray: RayCast3D

# Side raycasts for narrow surface detection
var left_side_ray: RayCast3D   # Cast outward from left foot
var right_side_ray: RayCast3D  # Cast outward from right foot

# State
var ik_ready := false
var original_hip_height := 0.0
var current_hip_offset := 0.0
var left_foot_target_pos := Vector3.ZERO
var right_foot_target_pos := Vector3.ZERO
var left_foot_smoothed_pos := Vector3.ZERO
var right_foot_smoothed_pos := Vector3.ZERO
var left_foot_grounded := false
var right_foot_grounded := false

# Narrow surface balancing
@export var normal_foot_spread := 0.15  # Default distance from center to each foot
@export var narrow_foot_spread := 0.03  # Spread when on a narrow surface
@export var side_check_distance := 0.12  # How far to the side to check for ground
var current_foot_spread := 0.15  # Smoothed current spread

# Step-up knee lift tracking
var left_step_lifting := false
var right_step_lifting := false
var left_step_lift_height := 0.0  # How high to lift foot for step clearance
var right_step_lift_height := 0.0
var left_prev_target_y := 0.0
var right_prev_target_y := 0.0
var left_lift_timer := 0.0
var right_lift_timer := 0.0
const STEP_LIFT_THRESHOLD := 0.08  # Y change that triggers knee lift
const STEP_LIFT_DURATION := 0.15  # Seconds for knee lift arc
const STEP_LIFT_CLEARANCE := 0.15  # Extra height above step for clearance

# Original poses
var original_left_foot_pose: Transform3D
var original_right_foot_pose: Transform3D
var original_hips_pose: Transform3D

var ladder_controller: Node
var pickup_controller: Node
var mantle_controller: Node

func _ready() -> void:
	await get_tree().create_timer(0.5).timeout
	_setup()

func _setup() -> void:
	skeleton = _find_skeleton(get_parent())
	if not skeleton:
		push_error("FootIKController: No skeleton found!")
		return

	player = _find_player()
	if not player:
		push_error("FootIKController: No player found!")
		return

	_find_bone_indices()

	if left_foot_idx == -1 or right_foot_idx == -1:
		push_error("FootIKController: Could not find foot bones!")
		return

	# Store original poses
	if left_foot_idx >= 0:
		original_left_foot_pose = skeleton.get_bone_pose(left_foot_idx)
	if right_foot_idx >= 0:
		original_right_foot_pose = skeleton.get_bone_pose(right_foot_idx)

	# Create raycasts for ground detection
	_create_raycasts()

	# Create IK targets
	left_target = Marker3D.new()
	left_target.name = "LeftFootIKTarget"
	add_child(left_target)

	right_target = Marker3D.new()
	right_target.name = "RightFootIKTarget"
	add_child(right_target)

	await get_tree().process_frame

	# Setup leg IK
	_setup_leg_ik()

	await get_tree().process_frame

	if left_ik:
		left_ik.start()
	if right_ik:
		right_ik.start()

	# Find ladder controller if exists
	var parent = get_parent()
	for child in parent.get_children():
		if child is LadderClimbController:
			ladder_controller = child
		if child is PickupIKController:
			pickup_controller = child
		if child is MantleController:
			mantle_controller = child

	# Initialize smoothed positions to current player position
	left_foot_smoothed_pos = player.global_position
	right_foot_smoothed_pos = player.global_position
	left_prev_target_y = player.global_position.y
	right_prev_target_y = player.global_position.y

	ik_ready = true
	print("FootIKController: Setup complete!")

func _find_bone_indices() -> void:
	for i in skeleton.get_bone_count():
		var bone_name = skeleton.get_bone_name(i)
		var lower = bone_name.to_lower()

		# Find leg bones
		if "thigh" in lower or ("upper" in lower and "leg" in lower):
			if "l_" in lower or "left" in lower:
				left_upper_leg_idx = i
			elif "r_" in lower or "right" in lower:
				right_upper_leg_idx = i

		if "calf" in lower or "shin" in lower or ("lower" in lower and "leg" in lower):
			if "l_" in lower or "left" in lower:
				left_lower_leg_idx = i
			elif "r_" in lower or "right" in lower:
				right_lower_leg_idx = i

		if "foot" in lower and not "toe" in lower:
			if "l_" in lower or "left" in lower:
				left_foot_idx = i
				print("FootIK: Found left foot: ", bone_name)
			elif "r_" in lower or "right" in lower:
				right_foot_idx = i
				print("FootIK: Found right foot: ", bone_name)

		if "hip" in lower or "pelvis" in lower:
			hips_idx = i
			print("FootIK: Found hips: ", bone_name)

	# Store original hips pose
	if hips_idx >= 0:
		original_hips_pose = skeleton.get_bone_pose(hips_idx)

func _create_raycasts() -> void:
	left_ray = RayCast3D.new()
	left_ray.name = "LeftFootRay"
	left_ray.target_position = Vector3(0, -ray_length, 0)
	left_ray.collision_mask = 1  # World layer
	left_ray.enabled = true
	add_child(left_ray)

	right_ray = RayCast3D.new()
	right_ray.name = "RightFootRay"
	right_ray.target_position = Vector3(0, -ray_length, 0)
	right_ray.collision_mask = 1
	right_ray.enabled = true
	add_child(right_ray)

	# Side raycasts: check if there's ground to the outside of each foot
	left_side_ray = RayCast3D.new()
	left_side_ray.name = "LeftSideRay"
	left_side_ray.target_position = Vector3(0, -ray_length, 0)
	left_side_ray.collision_mask = 1
	left_side_ray.enabled = true
	add_child(left_side_ray)

	right_side_ray = RayCast3D.new()
	right_side_ray.name = "RightSideRay"
	right_side_ray.target_position = Vector3(0, -ray_length, 0)
	right_side_ray.collision_mask = 1
	right_side_ray.enabled = true
	add_child(right_side_ray)

func _setup_leg_ik() -> void:
	var left_root = ""
	var left_tip = ""
	var right_root = ""
	var right_tip = ""

	# Find bone names for IK
	for i in skeleton.get_bone_count():
		var bone_name = skeleton.get_bone_name(i)
		var lower = bone_name.to_lower()

		if ("thigh" in lower or ("upper" in lower and "leg" in lower)):
			if "l_" in lower or "left" in lower:
				left_root = bone_name
			elif "r_" in lower or "right" in lower:
				right_root = bone_name

		if "foot" in lower and not "toe" in lower:
			if "l_" in lower or "left" in lower:
				left_tip = bone_name
			elif "r_" in lower or "right" in lower:
				right_tip = bone_name

	if left_root.is_empty() or left_tip.is_empty():
		push_error("FootIK: Could not find left leg bones for IK")
		return

	if right_root.is_empty() or right_tip.is_empty():
		push_error("FootIK: Could not find right leg bones for IK")
		return

	# Left leg IK
	left_ik = SkeletonIK3D.new()
	left_ik.name = "LeftLegIK"
	left_ik.root_bone = left_root
	left_ik.tip_bone = left_tip
	left_ik.use_magnet = true
	left_ik.magnet = Vector3(0, 0, 1)  # Knees point forward
	left_ik.override_tip_basis = false
	left_ik.interpolation = 0.0
	skeleton.add_child(left_ik)
	left_ik.target_node = left_target.get_path()

	# Right leg IK
	right_ik = SkeletonIK3D.new()
	right_ik.name = "RightLegIK"
	right_ik.root_bone = right_root
	right_ik.tip_bone = right_tip
	right_ik.use_magnet = true
	right_ik.magnet = Vector3(0, 0, 1)
	right_ik.override_tip_basis = false
	right_ik.interpolation = 0.0
	skeleton.add_child(right_ik)
	right_ik.target_node = right_target.get_path()

	print("FootIK: Leg IK setup - Left: ", left_root, " -> ", left_tip)
	print("FootIK: Leg IK setup - Right: ", right_root, " -> ", right_tip)

func _find_skeleton(node: Node) -> Skeleton3D:
	if node is Skeleton3D:
		return node
	for child in node.get_children():
		var found = _find_skeleton(child)
		if found:
			return found
	return null

func _find_player() -> CharacterBody3D:
	var current = get_parent()
	while current:
		if current is CharacterBody3D:
			return current
		current = current.get_parent()
	return null

func _is_pickup_in_progress() -> bool:
	if pickup_controller and pickup_controller.has_method("is_picking_up"):
		return pickup_controller.is_picking_up()
	return false

func _is_mantle_in_progress() -> bool:
	if mantle_controller and mantle_controller.has_method("is_mantling"):
		return mantle_controller.is_mantling()
	return false

func _physics_process(delta: float) -> void:
	if not ik_ready or not enabled or not skeleton or not player:
		return

	# Skip hips modification during pickup or mantle animation
	var skip_hips = _is_pickup_in_progress() or _is_mantle_in_progress()

	# Disable foot IK while mantling (MantleController controls legs and hips)
	if _is_mantle_in_progress():
		if left_ik:
			left_ik.interpolation = lerpf(left_ik.interpolation, 0.0, foot_ik_speed * delta)
		if right_ik:
			right_ik.interpolation = lerpf(right_ik.interpolation, 0.0, foot_ik_speed * delta)
		current_hip_offset = lerpf(current_hip_offset, 0.0, hip_adjustment_speed * delta)
		return

	# Disable foot IK while climbing ladder
	if ladder_controller and ladder_controller.has_method("is_on_ladder") and ladder_controller.is_on_ladder():
		if left_ik:
			left_ik.interpolation = lerpf(left_ik.interpolation, 0.0, foot_ik_speed * delta)
		if right_ik:
			right_ik.interpolation = lerpf(right_ik.interpolation, 0.0, foot_ik_speed * delta)
		# Reset hips while climbing (unless pickup is controlling them)
		current_hip_offset = lerpf(current_hip_offset, 0.0, hip_adjustment_speed * delta)
		if hips_idx >= 0 and not skip_hips:
			var hip_pose = original_hips_pose
			hip_pose.origin.y += current_hip_offset
			skeleton.set_bone_pose(hips_idx, hip_pose)
		return

	# Only apply foot IK when grounded
	var grounded = player.is_on_floor()

	if not grounded:
		# Fade out IK when airborne
		if left_ik:
			left_ik.interpolation = lerpf(left_ik.interpolation, 0.0, foot_ik_speed * delta)
		if right_ik:
			right_ik.interpolation = lerpf(right_ik.interpolation, 0.0, foot_ik_speed * delta)
		current_hip_offset = lerpf(current_hip_offset, 0.0, hip_adjustment_speed * delta)
		# Reset hip bone when not grounded (unless pickup is controlling them)
		if hips_idx >= 0 and not skip_hips:
			var hip_pose = original_hips_pose
			hip_pose.origin.y += current_hip_offset
			skeleton.set_bone_pose(hips_idx, hip_pose)
		return

	_update_foot_raycasts()
	_update_ik_targets(delta)

func _update_foot_raycasts() -> void:
	if not skeleton or not player:
		return

	# Use player-relative foot positions for stable raycasting
	var player_pos = player.global_position
	var player_right = player.global_transform.basis.x

	var left_foot_base = player_pos - player_right * current_foot_spread
	var right_foot_base = player_pos + player_right * current_foot_spread

	# Position rays above expected foot positions
	left_ray.global_position = left_foot_base + Vector3(0, ray_length * 0.5, 0)
	right_ray.global_position = right_foot_base + Vector3(0, ray_length * 0.5, 0)

	# Side raycasts: check further outward from each foot for ground
	left_side_ray.global_position = player_pos - player_right * (current_foot_spread + side_check_distance) + Vector3(0, ray_length * 0.5, 0)
	right_side_ray.global_position = player_pos + player_right * (current_foot_spread + side_check_distance) + Vector3(0, ray_length * 0.5, 0)

	# Force update all rays
	left_ray.force_raycast_update()
	right_ray.force_raycast_update()
	left_side_ray.force_raycast_update()
	right_side_ray.force_raycast_update()

	# Detect narrow surface: if side rays miss ground but foot rays hit, surface is narrow
	var left_side_has_ground = left_side_ray.is_colliding()
	var right_side_has_ground = right_side_ray.is_colliding()
	var center_has_ground = left_ray.is_colliding() or right_ray.is_colliding()

	var target_spread = normal_foot_spread
	if center_has_ground and not left_side_has_ground and not right_side_has_ground:
		# Both sides missing ground - very narrow surface
		target_spread = narrow_foot_spread
	elif center_has_ground and (not left_side_has_ground or not right_side_has_ground):
		# One side missing - somewhat narrow
		target_spread = (normal_foot_spread + narrow_foot_spread) * 0.5

	current_foot_spread = lerpf(current_foot_spread, target_spread, 6.0 * get_physics_process_delta_time())

	# Get hit points
	left_foot_grounded = left_ray.is_colliding()
	right_foot_grounded = right_ray.is_colliding()

	var base_height = player_pos.y + foot_offset

	if left_foot_grounded:
		left_foot_target_pos = left_ray.get_collision_point() + Vector3(0, foot_offset, 0)
		var above_amount = left_foot_target_pos.y - base_height
		if above_amount > max_step_height:
			left_foot_target_pos.y = base_height
	else:
		left_foot_target_pos = left_foot_base

	if right_foot_grounded:
		right_foot_target_pos = right_ray.get_collision_point() + Vector3(0, foot_offset, 0)
		var above_amount = right_foot_target_pos.y - base_height
		if above_amount > max_step_height:
			right_foot_target_pos.y = base_height
	else:
		right_foot_target_pos = right_foot_base

## Minimum height difference before foot IK kicks in (avoids jitter on flat ground)
@export var min_height_threshold := 0.03

func _update_ik_targets(delta: float) -> void:
	if not left_target or not right_target:
		return

	# Calculate hip offset based on lowest foot
	var left_height_diff := 0.0
	var right_height_diff := 0.0

	var base_foot_height = player.global_position.y + foot_offset

	if left_foot_grounded:
		left_height_diff = left_foot_target_pos.y - base_foot_height
	if right_foot_grounded:
		right_height_diff = right_foot_target_pos.y - base_foot_height

	# Clamp step height
	left_height_diff = clamp(left_height_diff, -max_step_height, max_step_height)
	right_height_diff = clamp(right_height_diff, -max_step_height, max_step_height)

	# Activate foot IK on slopes/stairs OR when on a narrow surface
	var height_range = absf(left_height_diff - right_height_diff)
	var max_diff = maxf(absf(left_height_diff), absf(right_height_diff))
	var on_narrow_surface = current_foot_spread < normal_foot_spread - 0.02
	var needs_ik = height_range > min_height_threshold or max_diff > min_height_threshold or on_narrow_surface

	# Fade IK interpolation based on whether we need it
	var target_ik_interp = 1.0 if needs_ik else 0.0
	if left_ik:
		left_ik.interpolation = lerpf(left_ik.interpolation, target_ik_interp, foot_ik_speed * delta)
	if right_ik:
		right_ik.interpolation = lerpf(right_ik.interpolation, target_ik_interp, foot_ik_speed * delta)

	# Hip needs to lower to the lowest foot
	var target_hip_offset: float = minf(left_height_diff, right_height_diff)
	if target_hip_offset > 0.0:
		target_hip_offset = 0.0  # Don't raise hips, only lower

	# Only apply hip offset when IK is active
	if not needs_ik:
		target_hip_offset = 0.0

	current_hip_offset = lerpf(current_hip_offset, target_hip_offset, hip_adjustment_speed * delta)

	# Apply hip offset directly to hip bone (unless pickup is controlling them)
	if hips_idx >= 0 and not _is_pickup_in_progress():
		var hip_pose = original_hips_pose
		hip_pose.origin.y += current_hip_offset
		skeleton.set_bone_pose(hips_idx, hip_pose)

	# Detect step-up transitions and trigger knee lift
	var left_y_change = left_foot_target_pos.y - left_prev_target_y
	if left_y_change > STEP_LIFT_THRESHOLD and not left_step_lifting:
		left_step_lifting = true
		left_step_lift_height = left_foot_target_pos.y + STEP_LIFT_CLEARANCE
		left_lift_timer = 0.0

	var right_y_change = right_foot_target_pos.y - right_prev_target_y
	if right_y_change > STEP_LIFT_THRESHOLD and not right_step_lifting:
		right_step_lifting = true
		right_step_lift_height = right_foot_target_pos.y + STEP_LIFT_CLEARANCE
		right_lift_timer = 0.0

	left_prev_target_y = left_foot_target_pos.y
	right_prev_target_y = right_foot_target_pos.y

	# Process knee-lift arcs for stepping up
	if left_step_lifting:
		left_lift_timer += delta
		var t = clampf(left_lift_timer / STEP_LIFT_DURATION, 0.0, 1.0)
		# Arc: foot lifts above step, then settles onto it
		var lift_y = left_step_lift_height + sin(t * PI) * STEP_LIFT_CLEARANCE * 0.5
		var arc_target = left_foot_target_pos
		arc_target.y = maxf(arc_target.y, lift_y) if t < 0.7 else left_foot_target_pos.y
		left_foot_smoothed_pos = left_foot_smoothed_pos.lerp(arc_target, foot_ik_speed * 1.5 * delta)
		if t >= 1.0:
			left_step_lifting = false
	else:
		left_foot_smoothed_pos = left_foot_smoothed_pos.lerp(left_foot_target_pos, foot_ik_speed * delta)

	if right_step_lifting:
		right_lift_timer += delta
		var t = clampf(right_lift_timer / STEP_LIFT_DURATION, 0.0, 1.0)
		var lift_y = right_step_lift_height + sin(t * PI) * STEP_LIFT_CLEARANCE * 0.5
		var arc_target = right_foot_target_pos
		arc_target.y = maxf(arc_target.y, lift_y) if t < 0.7 else right_foot_target_pos.y
		right_foot_smoothed_pos = right_foot_smoothed_pos.lerp(arc_target, foot_ik_speed * 1.5 * delta)
		if t >= 1.0:
			right_step_lifting = false
	else:
		right_foot_smoothed_pos = right_foot_smoothed_pos.lerp(right_foot_target_pos, foot_ik_speed * delta)

	# Update foot IK targets using skeleton forward (model is rotated 180 from player)
	var skel_basis = skeleton.global_transform.basis
	var model_forward = -skel_basis.z  # Skeleton's actual forward

	# Set target positions at smoothed positions with proper foot orientation
	var left_target_transform = Transform3D()
	left_target_transform.origin = left_foot_smoothed_pos
	left_target_transform.basis = _get_foot_basis(model_forward, Vector3.UP)

	var right_target_transform = Transform3D()
	right_target_transform.origin = right_foot_smoothed_pos
	right_target_transform.basis = _get_foot_basis(model_forward, Vector3.UP)

	# Apply foot rotation based on surface normal (only on slopes)
	if left_foot_grounded and left_ray.is_colliding():
		var normal = left_ray.get_collision_normal()
		if normal.dot(Vector3.UP) < 0.99:  # Only align on non-flat surfaces
			left_target_transform.basis = _get_foot_basis(model_forward, normal)

	if right_foot_grounded and right_ray.is_colliding():
		var normal = right_ray.get_collision_normal()
		if normal.dot(Vector3.UP) < 0.99:
			right_target_transform.basis = _get_foot_basis(model_forward, normal)

	left_target.global_transform = left_target_transform
	right_target.global_transform = right_target_transform

func _get_foot_basis(model_forward: Vector3, up_normal: Vector3) -> Basis:
	# Create foot orientation using the skeleton's forward direction (not player's)
	var forward = (model_forward - up_normal * model_forward.dot(up_normal)).normalized()
	if forward.length_squared() < 0.01:
		forward = model_forward

	var right = forward.cross(up_normal).normalized()
	forward = up_normal.cross(right).normalized()

	return Basis(right, up_normal, -forward)
