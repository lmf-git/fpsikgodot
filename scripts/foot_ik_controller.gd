extends Node3D
class_name FootIKController

## Procedural walking and terrain-adaptive foot placement via IK.
## When moving: one foot plants while the other steps with a knee-lifting arc.
## When standing: both feet settle to terrain below.

@export var enabled := true
@export var ray_length := 1.5
@export var foot_offset := 0.05  # Height above ground
@export var hip_adjustment_speed := 8.0
@export var foot_ik_speed := 18.0
@export var stepping_ik_speed := 25.0
@export var max_step_height := 0.5

# Narrow surface balancing
@export var normal_foot_spread := 0.22
@export var narrow_foot_spread := 0.06
@export var side_check_distance := 0.12
var current_foot_spread := 0.22

# Procedural walk parameters
@export var stride_length := 0.75  # How far ahead of body to target landing
@export var step_trigger_dist := 0.3  # Body distance from foot before it steps
@export var walk_step_speed := 3.5  # Steps per second (natural walking pace)
@export var walk_step_height := 0.15  # Foot lift on flat ground
@export var stair_step_extra := 0.15  # Extra lift when stepping up/down

## Minimum height difference before foot IK kicks in (avoids jitter on flat ground)
@export var min_height_threshold := 0.03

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
var left_side_ray: RayCast3D
var right_side_ray: RayCast3D

# Ground detection state
var ik_ready := false
var current_hip_offset := 0.0
var left_foot_grounded := false
var right_foot_grounded := false
var left_ground_pos := Vector3.ZERO  # Raw raycast hit position
var right_ground_pos := Vector3.ZERO

# Procedural walk state
enum FootState { PLANTED, STEPPING }
var left_state := FootState.PLANTED
var right_state := FootState.PLANTED
var left_plant_pos := Vector3.ZERO  # World position where foot is planted
var right_plant_pos := Vector3.ZERO
var step_from := Vector3.ZERO  # Starting position of active step
var step_to := Vector3.ZERO  # Target position of active step
var step_progress := 0.0  # 0-1 through active step
var current_step_lift := 0.08  # Calculated lift for current step
var is_walking := false
var walk_initialized := false

# Turn-in-place tracking
var accumulated_yaw := 0.0
var last_player_yaw := 0.0

# Smoothed positions for IK targets
var left_foot_smoothed := Vector3.ZERO
var right_foot_smoothed := Vector3.ZERO

# Original poses
var original_left_foot_pose: Transform3D
var original_right_foot_pose: Transform3D
var original_hips_pose: Transform3D

var ladder_controller: Node
var pickup_controller: Node
var mantle_controller: Node
var ragdoll_controller: RagdollController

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

	# Find sibling controllers
	var parent = get_parent()
	for child in parent.get_children():
		if child is LadderClimbController:
			ladder_controller = child
		if child is PickupIKController:
			pickup_controller = child
		if child is MantleController:
			mantle_controller = child
		if child is RagdollController:
			ragdoll_controller = child

	# Initialize positions and yaw tracking
	last_player_yaw = player.rotation.y
	left_foot_smoothed = player.global_position
	right_foot_smoothed = player.global_position
	left_plant_pos = player.global_position
	right_plant_pos = player.global_position
	left_ground_pos = player.global_position
	right_ground_pos = player.global_position

	ik_ready = true
	print("FootIKController: Setup complete!")

func _find_bone_indices() -> void:
	for i in skeleton.get_bone_count():
		var bone_name = skeleton.get_bone_name(i)
		var lower = bone_name.to_lower()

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
			elif "r_" in lower or "right" in lower:
				right_foot_idx = i

		if "hip" in lower or "pelvis" in lower:
			hips_idx = i

	# Store original hips pose
	if hips_idx >= 0:
		original_hips_pose = skeleton.get_bone_pose(hips_idx)

func _create_raycasts() -> void:
	left_ray = RayCast3D.new()
	left_ray.name = "LeftFootRay"
	left_ray.target_position = Vector3(0, -ray_length, 0)
	left_ray.collision_mask = 1
	left_ray.enabled = true
	add_child(left_ray)

	right_ray = RayCast3D.new()
	right_ray.name = "RightFootRay"
	right_ray.target_position = Vector3(0, -ray_length, 0)
	right_ray.collision_mask = 1
	right_ray.enabled = true
	add_child(right_ray)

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
	left_ik.magnet = Vector3(0, 0, 1)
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

	var skip_hips = _is_pickup_in_progress() or _is_mantle_in_progress()

	# Disable foot IK while mantling
	if _is_mantle_in_progress():
		if left_ik:
			left_ik.interpolation = lerpf(left_ik.interpolation, 0.0, foot_ik_speed * delta)
		if right_ik:
			right_ik.interpolation = lerpf(right_ik.interpolation, 0.0, foot_ik_speed * delta)
		current_hip_offset = lerpf(current_hip_offset, 0.0, hip_adjustment_speed * delta)
		walk_initialized = false
		return

	# Disable foot IK while climbing
	if ladder_controller and ladder_controller.has_method("is_on_ladder") and ladder_controller.is_on_ladder():
		if left_ik:
			left_ik.interpolation = lerpf(left_ik.interpolation, 0.0, foot_ik_speed * delta)
		if right_ik:
			right_ik.interpolation = lerpf(right_ik.interpolation, 0.0, foot_ik_speed * delta)
		current_hip_offset = lerpf(current_hip_offset, 0.0, hip_adjustment_speed * delta)
		if hips_idx >= 0 and not skip_hips:
			var hip_pose = original_hips_pose
			hip_pose.origin.y += current_hip_offset
			skeleton.set_bone_pose(hips_idx, hip_pose)
		walk_initialized = false
		return

	# Grounded if on floor or actively step climbing
	var step_remaining = player.get("_step_climb_remaining")
	var is_step_climbing = step_remaining != null and step_remaining > 0.01
	var grounded = (player.is_grounded() if player.has_method("is_grounded") else player.is_on_floor()) or is_step_climbing

	if not grounded:
		if left_ik:
			left_ik.interpolation = lerpf(left_ik.interpolation, 0.0, foot_ik_speed * delta)
		if right_ik:
			right_ik.interpolation = lerpf(right_ik.interpolation, 0.0, foot_ik_speed * delta)
		current_hip_offset = lerpf(current_hip_offset, 0.0, hip_adjustment_speed * delta)
		if hips_idx >= 0 and not skip_hips:
			var hip_pose = original_hips_pose
			hip_pose.origin.y += current_hip_offset
			skeleton.set_bone_pose(hips_idx, hip_pose)
		walk_initialized = false
		return

	_update_foot_raycasts()
	_process_walk(delta)
	_update_ik_targets(delta)

# --- Ground Detection ---

func _update_foot_raycasts() -> void:
	if not skeleton or not player:
		return

	var player_pos = player.global_position
	var player_right = player.global_transform.basis.x

	var left_foot_base = player_pos - player_right * current_foot_spread
	var right_foot_base = player_pos + player_right * current_foot_spread

	left_ray.global_position = left_foot_base + Vector3(0, ray_length * 0.5, 0)
	right_ray.global_position = right_foot_base + Vector3(0, ray_length * 0.5, 0)

	left_side_ray.global_position = player_pos - player_right * (current_foot_spread + side_check_distance) + Vector3(0, ray_length * 0.5, 0)
	right_side_ray.global_position = player_pos + player_right * (current_foot_spread + side_check_distance) + Vector3(0, ray_length * 0.5, 0)

	left_ray.force_raycast_update()
	right_ray.force_raycast_update()
	left_side_ray.force_raycast_update()
	right_side_ray.force_raycast_update()

	# Narrow surface detection
	var left_side_has_ground = left_side_ray.is_colliding()
	var right_side_has_ground = right_side_ray.is_colliding()
	var center_has_ground = left_ray.is_colliding() or right_ray.is_colliding()

	var target_spread = normal_foot_spread
	if center_has_ground and not left_side_has_ground and not right_side_has_ground:
		target_spread = narrow_foot_spread
	elif center_has_ground and (not left_side_has_ground or not right_side_has_ground):
		target_spread = (normal_foot_spread + narrow_foot_spread) * 0.5

	current_foot_spread = lerpf(current_foot_spread, target_spread, 6.0 * get_physics_process_delta_time())

	# Ground hit positions
	left_foot_grounded = left_ray.is_colliding()
	right_foot_grounded = right_ray.is_colliding()

	var base_height = player_pos.y + foot_offset

	if left_foot_grounded:
		left_ground_pos = left_ray.get_collision_point() + Vector3(0, foot_offset, 0)
		if left_ground_pos.y - base_height > max_step_height:
			left_ground_pos.y = base_height
	else:
		left_ground_pos = left_foot_base

	if right_foot_grounded:
		right_ground_pos = right_ray.get_collision_point() + Vector3(0, foot_offset, 0)
		if right_ground_pos.y - base_height > max_step_height:
			right_ground_pos.y = base_height
	else:
		right_ground_pos = right_foot_base

# --- Procedural Walk ---

func _process_walk(delta: float) -> void:
	# Track yaw changes for turn-in-place
	var current_yaw = player.rotation.y
	var yaw_delta = current_yaw - last_player_yaw
	if yaw_delta > PI:
		yaw_delta -= TAU
	elif yaw_delta < -PI:
		yaw_delta += TAU
	last_player_yaw = current_yaw

	var vel_2d = Vector2(player.velocity.x, player.velocity.z)
	var speed = vel_2d.length()
	is_walking = speed > 0.5

	if is_walking:
		accumulated_yaw = 0.0  # Reset when walking — walk steps handle repositioning
		var move_dir = Vector3(player.velocity.x, 0, player.velocity.z).normalized()

		if not walk_initialized:
			_init_plant_positions()
			walk_initialized = true
			# Immediately begin a step so feet don't lag behind body
			_begin_step(true, move_dir)

		# Check if a foot needs to step (only when both are planted)
		if left_state == FootState.PLANTED and right_state == FootState.PLANTED:
			var left_behind = _get_behind_distance(left_plant_pos, move_dir)
			var right_behind = _get_behind_distance(right_plant_pos, move_dir)

			# Also check total distance from expected position (handles turning)
			var player_right = player.global_transform.basis.x
			var expected_left = player.global_position - player_right * current_foot_spread
			var expected_right = player.global_position + player_right * current_foot_spread
			var left_total = Vector2(left_plant_pos.x - expected_left.x, left_plant_pos.z - expected_left.z).length()
			var right_total = Vector2(right_plant_pos.x - expected_right.x, right_plant_pos.z - expected_right.z).length()

			var left_needs = left_behind > step_trigger_dist or left_total > step_trigger_dist * 1.5
			var right_needs = right_behind > step_trigger_dist or right_total > step_trigger_dist * 1.5

			if left_needs or right_needs:
				var left_urgency = maxf(left_behind, left_total)
				var right_urgency = maxf(right_behind, right_total)
				if left_urgency >= right_urgency:
					_begin_step(true, move_dir)
				else:
					_begin_step(false, move_dir)

		# Advance active step
		if left_state == FootState.STEPPING or right_state == FootState.STEPPING:
			var speed_scale = clampf(speed / 5.0, 0.6, 1.5)
			step_progress += walk_step_speed * speed_scale * delta

			if step_progress >= 1.0:
				step_progress = 1.0
				_finish_step(move_dir, speed)
	else:
		# Standing still
		accumulated_yaw += absf(yaw_delta)
		if left_state == FootState.STEPPING or right_state == FootState.STEPPING:
			# Finish any in-progress step quickly
			step_progress += walk_step_speed * 1.5 * delta
			if step_progress >= 1.0:
				step_progress = 1.0
				_finish_step(Vector3.FORWARD, 0.0)
		else:
			# Turn-in-place: reposition feet after significant rotation
			if accumulated_yaw > 0.4:
				accumulated_yaw = 0.0
				var player_right = player.global_transform.basis.x
				var player_fwd = -player.global_transform.basis.z
				# Pick the foot furthest from its expected position
				var expected_left = player.global_position - player_right * current_foot_spread
				var expected_right = player.global_position + player_right * current_foot_spread
				var left_dist = Vector2(left_plant_pos.x - expected_left.x, left_plant_pos.z - expected_left.z).length()
				var right_dist = Vector2(right_plant_pos.x - expected_right.x, right_plant_pos.z - expected_right.z).length()
				if left_dist >= right_dist:
					_begin_step(true, player_fwd)
					# Override step_to directly to expected position ground
					step_to = _predict_ground_at(expected_left)
				else:
					_begin_step(false, player_fwd)
					step_to = _predict_ground_at(expected_right)
			else:
				# Both planted - settle to raycast ground positions
				if left_foot_grounded:
					left_plant_pos = left_plant_pos.lerp(left_ground_pos, 3.0 * delta)
				if right_foot_grounded:
					right_plant_pos = right_plant_pos.lerp(right_ground_pos, 3.0 * delta)

func reset_positions() -> void:
	if not player or not ik_ready:
		return
	walk_initialized = false
	is_walking = false
	left_state = FootState.PLANTED
	right_state = FootState.PLANTED
	step_progress = 0.0
	accumulated_yaw = 0.0
	last_player_yaw = player.rotation.y
	current_hip_offset = 0.0

	var player_right = player.global_transform.basis.x
	var base_left = player.global_position - player_right * current_foot_spread
	var base_right = player.global_position + player_right * current_foot_spread
	base_left.y = player.global_position.y + foot_offset
	base_right.y = player.global_position.y + foot_offset

	left_plant_pos = base_left
	right_plant_pos = base_right
	left_foot_smoothed = base_left
	right_foot_smoothed = base_right
	left_ground_pos = base_left
	right_ground_pos = base_right

	if left_ik:
		left_ik.interpolation = 0.0
	if right_ik:
		right_ik.interpolation = 0.0

func get_foot_targets() -> Dictionary:
	return {"left": left_foot_smoothed, "right": right_foot_smoothed}

func _is_ragdoll_driving_legs() -> bool:
	return false

func _init_plant_positions() -> void:
	var player_right = player.global_transform.basis.x
	if left_foot_grounded:
		left_plant_pos = left_ground_pos
	else:
		left_plant_pos = player.global_position - player_right * current_foot_spread
	if right_foot_grounded:
		right_plant_pos = right_ground_pos
	else:
		right_plant_pos = player.global_position + player_right * current_foot_spread

func _get_behind_distance(foot_pos: Vector3, move_dir: Vector3) -> float:
	var to_foot = foot_pos - player.global_position
	to_foot.y = 0
	return -to_foot.dot(move_dir)  # Positive = behind player

func _begin_step(is_left: bool, move_dir: Vector3) -> void:
	step_progress = 0.0
	var player_right = player.global_transform.basis.x
	var lateral_offset = current_foot_spread

	# Predict where body will be when step completes
	var speed_2d = Vector2(player.velocity.x, player.velocity.z).length()
	var step_duration = 1.0 / maxf(walk_step_speed * clampf(speed_2d / 5.0, 0.6, 1.5), 1.0)
	var predicted_pos = player.global_position + move_dir * speed_2d * step_duration

	# Target: stride*0.5 ahead of predicted position, offset left/right
	var target_pos: Vector3
	if is_left:
		step_from = left_plant_pos
		target_pos = predicted_pos + move_dir * stride_length * 0.5 - player_right * lateral_offset
		left_state = FootState.STEPPING
	else:
		step_from = right_plant_pos
		target_pos = predicted_pos + move_dir * stride_length * 0.5 + player_right * lateral_offset
		right_state = FootState.STEPPING

	# Raycast at target to find ground height
	step_to = _predict_ground_at(target_pos)

	# Calculate lift height based on height change
	var height_change = step_to.y - step_from.y
	current_step_lift = walk_step_height
	if height_change > 0.05:
		# Stepping up: extra lift to clear the step edge
		current_step_lift = height_change + stair_step_extra
	elif height_change < -0.05:
		# Stepping down: moderate lift
		current_step_lift = walk_step_height + absf(height_change) * 0.3

func _finish_step(move_dir: Vector3, speed: float) -> void:
	if left_state == FootState.STEPPING:
		left_plant_pos = step_to
		left_state = FootState.PLANTED
		# Chain: always step other foot while walking to maintain gait
		if speed > 0.5:
			_begin_step(false, move_dir)
	elif right_state == FootState.STEPPING:
		right_plant_pos = step_to
		right_state = FootState.PLANTED
		if speed > 0.5:
			_begin_step(true, move_dir)

func _predict_ground_at(pos: Vector3) -> Vector3:
	var space_state = player.get_world_3d().direct_space_state
	var ray_from = pos + Vector3(0, max_step_height + 0.3, 0)
	var ray_to = pos - Vector3(0, max_step_height + 0.5, 0)
	var query = PhysicsRayQueryParameters3D.create(ray_from, ray_to, 1)
	query.exclude = [player.get_rid()]
	var result = space_state.intersect_ray(query)
	if result:
		return result.position + Vector3(0, foot_offset, 0)
	return Vector3(pos.x, player.global_position.y + foot_offset, pos.z)

func _get_step_arc_pos(t: float) -> Vector3:
	# Smoothstep easing for natural motion
	var eased_t = t * t * (3.0 - 2.0 * t)
	var pos = step_from.lerp(step_to, eased_t)
	# Arc: foot lifts with sine curve, peaks at mid-step
	pos.y += sin(t * PI) * current_step_lift
	return pos

# --- IK Target Update ---

func _update_ik_targets(delta: float) -> void:
	if not left_target or not right_target:
		return

	# Determine foot positions from walk state
	var left_foot_pos: Vector3
	var right_foot_pos: Vector3

	if left_state == FootState.STEPPING:
		left_foot_pos = _get_step_arc_pos(step_progress)
	else:
		left_foot_pos = left_plant_pos

	if right_state == FootState.STEPPING:
		right_foot_pos = _get_step_arc_pos(step_progress)
	else:
		right_foot_pos = right_plant_pos

	# Planted foot slide correction: pull planted foot closer if too far behind
	# Tighter during step climbing to prevent stair sticking
	var step_remaining = player.get("_step_climb_remaining")
	var on_stairs = step_remaining != null and step_remaining > 0.01
	var max_planted_dist = stride_length * 0.4 if on_stairs else stride_length * 0.7
	var slide_speed = 15.0 if on_stairs else 8.0
	if left_state == FootState.PLANTED and is_walking:
		var to_left = left_plant_pos - player.global_position
		to_left.y = 0
		if to_left.length() > max_planted_dist:
			left_plant_pos = left_plant_pos.lerp(player.global_position + to_left.normalized() * max_planted_dist, slide_speed * delta)
			left_foot_pos = left_plant_pos
		# Also correct Y if body is significantly higher (stairs)
		if on_stairs and player.global_position.y - left_plant_pos.y > 0.1:
			left_plant_pos.y = lerpf(left_plant_pos.y, player.global_position.y + foot_offset, slide_speed * delta)
			left_foot_pos = left_plant_pos
	if right_state == FootState.PLANTED and is_walking:
		var to_right = right_plant_pos - player.global_position
		to_right.y = 0
		if to_right.length() > max_planted_dist:
			right_plant_pos = right_plant_pos.lerp(player.global_position + to_right.normalized() * max_planted_dist, slide_speed * delta)
			right_foot_pos = right_plant_pos
		if on_stairs and player.global_position.y - right_plant_pos.y > 0.1:
			right_plant_pos.y = lerpf(right_plant_pos.y, player.global_position.y + foot_offset, slide_speed * delta)
			right_foot_pos = right_plant_pos

	# Smooth foot positions to avoid jitter — faster during stepping
	var left_ik_spd = stepping_ik_speed if left_state == FootState.STEPPING else foot_ik_speed
	var right_ik_spd = stepping_ik_speed if right_state == FootState.STEPPING else foot_ik_speed
	left_foot_smoothed = left_foot_smoothed.lerp(left_foot_pos, left_ik_spd * delta)
	right_foot_smoothed = right_foot_smoothed.lerp(right_foot_pos, right_ik_spd * delta)

	# IK active when walking, on uneven terrain, or on narrow surface
	var base_foot_height = player.global_position.y + foot_offset
	var left_height_diff = clampf(left_foot_smoothed.y - base_foot_height, -max_step_height, max_step_height)
	var right_height_diff = clampf(right_foot_smoothed.y - base_foot_height, -max_step_height, max_step_height)

	var height_range = absf(left_height_diff - right_height_diff)
	var max_diff = maxf(absf(left_height_diff), absf(right_height_diff))
	var on_narrow = current_foot_spread < normal_foot_spread - 0.02
	var needs_ik = is_walking or height_range > min_height_threshold or max_diff > min_height_threshold or on_narrow

	# When ragdoll PD drives legs, disable SkeletonIK3D so physics controls bones
	var ragdoll_legs = _is_ragdoll_driving_legs()
	var target_interp = 0.0 if ragdoll_legs else (1.0 if needs_ik else 0.0)
	if left_ik:
		left_ik.interpolation = lerpf(left_ik.interpolation, target_interp, foot_ik_speed * delta)
	if right_ik:
		right_ik.interpolation = lerpf(right_ik.interpolation, target_interp, foot_ik_speed * delta)

	# Hip adjustment: lower to match lowest foot
	var target_hip_offset = minf(left_height_diff, right_height_diff)
	if target_hip_offset > 0.0:
		target_hip_offset = 0.0  # Only lower, don't raise

	# Walk bob: hips rise during mid-step, dip at footfall
	if left_state == FootState.STEPPING or right_state == FootState.STEPPING:
		target_hip_offset += sin(step_progress * PI) * 0.02

	if not needs_ik:
		target_hip_offset = 0.0

	current_hip_offset = lerpf(current_hip_offset, target_hip_offset, hip_adjustment_speed * delta)

	if hips_idx >= 0 and not _is_pickup_in_progress():
		var hip_pose = original_hips_pose
		hip_pose.origin.y += current_hip_offset
		# Hip rotation: rotate toward stepping leg during walk
		if left_state == FootState.STEPPING or right_state == FootState.STEPPING:
			var hip_rot_sign = 1.0 if left_state == FootState.STEPPING else -1.0
			hip_pose.basis = hip_pose.basis * Basis(Vector3.UP, sin(step_progress * PI) * 0.06 * hip_rot_sign)
		skeleton.set_bone_pose(hips_idx, hip_pose)

	# Set IK targets with proper foot orientation
	var skel_basis = skeleton.global_transform.basis
	var model_forward = -skel_basis.z

	var left_transform = Transform3D()
	left_transform.origin = left_foot_smoothed
	left_transform.basis = _get_foot_basis(model_forward, Vector3.UP)

	var right_transform = Transform3D()
	right_transform.origin = right_foot_smoothed
	right_transform.basis = _get_foot_basis(model_forward, Vector3.UP)

	# Align feet to surface normal on slopes
	if left_foot_grounded and left_ray.is_colliding():
		var normal = left_ray.get_collision_normal()
		if normal.dot(Vector3.UP) < 0.99:
			left_transform.basis = _get_foot_basis(model_forward, normal)

	if right_foot_grounded and right_ray.is_colliding():
		var normal = right_ray.get_collision_normal()
		if normal.dot(Vector3.UP) < 0.99:
			right_transform.basis = _get_foot_basis(model_forward, normal)

	left_target.global_transform = left_transform
	right_target.global_transform = right_transform

func _get_foot_basis(model_forward: Vector3, up_normal: Vector3) -> Basis:
	var forward = (model_forward - up_normal * model_forward.dot(up_normal)).normalized()
	if forward.length_squared() < 0.01:
		forward = model_forward

	var right = forward.cross(up_normal).normalized()
	forward = up_normal.cross(right).normalized()

	return Basis(right, up_normal, -forward)
