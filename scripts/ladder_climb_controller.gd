extends Node3D
class_name LadderClimbController

## Handles ladder and wall climbing with IK for hands and feet

@export var climb_speed := 2.0
@export var grab_distance := 0.8
@export var hand_spacing := 0.3  # Distance between hands on ladder
@export var foot_spacing := 0.3  # Distance between feet
@export var rung_spacing := 0.35  # Vertical distance between rungs
@export var hold_reach_distance := 0.8  # Max distance to reach for holds

signal started_climbing
signal stopped_climbing

var skeleton: Skeleton3D
var player: CharacterBody3D
var arms_ik_controller: ArmsIKController

# IK targets for climbing
var left_hand_target: Marker3D
var right_hand_target: Marker3D
var left_foot_target: Marker3D
var right_foot_target: Marker3D

# Leg IK
var left_leg_ik: SkeletonIK3D
var right_leg_ik: SkeletonIK3D

# State
var is_climbing := false
var current_ladder: Node3D  # Can be Ladder or ClimbingWall
var climb_position := 0.0  # Height on ladder (0 = bottom)
var climb_phase := 0.0  # Animation phase (0-1 for full cycle)
var locked_rotation := 0.0  # Store rotation when grabbing ladder
var is_wall_climbing := false  # True if climbing a wall with handholds
var climb_side := 1.0  # 1.0 = front of ladder, -1.0 = back of ladder
var wall_lateral_pos := 0.0  # Position along wall width (for wall climbing)

# Current holds being used (for wall climbing)
var current_left_hand_hold: Node3D
var current_right_hand_hold: Node3D
var current_left_foot_hold: Node3D
var current_right_foot_hold: Node3D

# Smoothed IK positions (for animation)
var smooth_left_hand_pos := Vector3.ZERO
var smooth_right_hand_pos := Vector3.ZERO
var smooth_left_foot_pos := Vector3.ZERO
var smooth_right_foot_pos := Vector3.ZERO
var ik_lerp_speed := 8.0
var wall_ik_lerp_speed := 4.0  # Slower lerp for wall climbing for smoother animation

# Smoothed body position (for natural movement)
var target_body_pos := Vector3.ZERO
var body_lerp_speed := 6.0  # Speed for body position smoothing

# Wall climbing settle mechanic - must reach hold before moving to next
var is_settling := false
var settle_timer := 0.0
var settle_duration := 0.35  # Seconds to wait at each hold before moving again
var settle_threshold := 0.15  # Distance to target before considered "settled"
var last_move_target := Vector3.ZERO

# Reach-then-pull state for wall climbing
enum ReachPhase { IDLE, REACHING, PULLING }
var reach_phase := ReachPhase.IDLE
var reaching_limb := ""  # "left_hand", "right_hand", "left_foot", "right_foot"
var reach_target_hold: Node3D  # The hold being reached for
var reach_from_pos := Vector3.ZERO  # Limb start position before reaching
var reach_timer := 0.0
var reach_duration := 0.25  # Seconds for limb to reach out
var last_reach_was_left := false  # Alternate sides when going straight up/down

# Bone indices
var left_foot_idx := -1
var right_foot_idx := -1
var hips_idx := -1

# Bone names for IK
var left_leg_root := ""
var left_leg_tip := ""
var right_leg_root := ""
var right_leg_tip := ""

# Hip adjustment for climbing
var original_hips_pose: Transform3D
var climb_hip_offset := 0.0

var setup_complete := false

func _ready() -> void:
	await get_tree().create_timer(0.6).timeout
	_setup()

func _setup() -> void:
	skeleton = _find_skeleton(get_parent())
	if not skeleton:
		push_error("LadderClimbController: No skeleton found!")
		return

	player = _find_player()
	if not player:
		push_error("LadderClimbController: No player found!")
		return

	arms_ik_controller = _find_arms_ik_controller()

	_find_leg_bones()

	# Create climbing targets
	left_hand_target = Marker3D.new()
	left_hand_target.name = "ClimbLeftHand"
	add_child(left_hand_target)

	right_hand_target = Marker3D.new()
	right_hand_target.name = "ClimbRightHand"
	add_child(right_hand_target)

	left_foot_target = Marker3D.new()
	left_foot_target.name = "ClimbLeftFoot"
	add_child(left_foot_target)

	right_foot_target = Marker3D.new()
	right_foot_target.name = "ClimbRightFoot"
	add_child(right_foot_target)

	await get_tree().process_frame

	# Setup leg IK for climbing
	_setup_climbing_leg_ik()

	setup_complete = true
	print("LadderClimbController: Setup complete!")

func _find_leg_bones() -> void:
	for i in skeleton.get_bone_count():
		var bone_name = skeleton.get_bone_name(i)
		var lower = bone_name.to_lower()

		# Find hips/pelvis bone
		if hips_idx == -1 and ("hips" in lower or "pelvis" in lower):
			hips_idx = i
			original_hips_pose = skeleton.get_bone_pose(i)

		if "thigh" in lower or ("upper" in lower and "leg" in lower):
			if "l_" in lower or "left" in lower:
				left_leg_root = bone_name
			elif "r_" in lower or "right" in lower:
				right_leg_root = bone_name

		if "foot" in lower and not "toe" in lower:
			if "l_" in lower or "left" in lower:
				left_leg_tip = bone_name
				left_foot_idx = i
			elif "r_" in lower or "right" in lower:
				right_leg_tip = bone_name
				right_foot_idx = i

func _setup_climbing_leg_ik() -> void:
	if left_leg_root.is_empty() or left_leg_tip.is_empty():
		return
	if right_leg_root.is_empty() or right_leg_tip.is_empty():
		return

	# Left leg
	left_leg_ik = SkeletonIK3D.new()
	left_leg_ik.name = "ClimbLeftLegIK"
	left_leg_ik.root_bone = left_leg_root
	left_leg_ik.tip_bone = left_leg_tip
	left_leg_ik.use_magnet = true
	left_leg_ik.magnet = Vector3(0, 0, -1)  # Knees toward ladder
	left_leg_ik.override_tip_basis = false
	left_leg_ik.interpolation = 0.0
	skeleton.add_child(left_leg_ik)
	left_leg_ik.target_node = left_foot_target.get_path()
	left_leg_ik.start()

	# Right leg
	right_leg_ik = SkeletonIK3D.new()
	right_leg_ik.name = "ClimbRightLegIK"
	right_leg_ik.root_bone = right_leg_root
	right_leg_ik.tip_bone = right_leg_tip
	right_leg_ik.use_magnet = true
	right_leg_ik.magnet = Vector3(0, 0, -1)
	right_leg_ik.override_tip_basis = false
	right_leg_ik.interpolation = 0.0
	skeleton.add_child(right_leg_ik)
	right_leg_ik.target_node = right_foot_target.get_path()
	right_leg_ik.start()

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

func _find_arms_ik_controller() -> ArmsIKController:
	var parent = get_parent()
	for child in parent.get_children():
		if child is ArmsIKController:
			return child
	return null

func _unhandled_input(event: InputEvent) -> void:
	if not setup_complete or not player:
		return

	# Check for interaction with ladder
	if event.is_action_pressed("interact"):
		if is_climbing:
			exit_ladder()
		else:
			_try_grab_ladder()

func _try_grab_ladder() -> void:
	# Find nearby ladders
	var ladders = get_tree().get_nodes_in_group("ladder")
	for ladder in ladders:
		if not ladder is Node3D:
			continue

		# Check if close enough horizontally
		var horizontal_dist = Vector2(
			player.global_position.x - ladder.global_position.x,
			player.global_position.z - ladder.global_position.z
		).length()

		if horizontal_dist < grab_distance:
			enter_ladder(ladder)
			return

	# Find nearby climbing walls
	var walls = get_tree().get_nodes_in_group("climbing_wall")
	for wall in walls:
		if not wall is Node3D:
			continue

		# Check distance along wall's front/back axis (how far from wall surface)
		var wall_front = wall.global_transform.basis.z
		var wall_right = wall.global_transform.basis.x
		var to_player = player.global_position - wall.global_position

		var dist_from_wall = abs(to_player.dot(wall_front))
		var lateral_pos = to_player.dot(wall_right)

		# Get wall width (default to 6 if not available)
		var half_width = 3.0
		if wall.get("wall_width"):
			half_width = wall.wall_width / 2.0

		# Can grab if close to wall surface and within wall width
		if dist_from_wall < grab_distance + 0.5 and abs(lateral_pos) < half_width:
			enter_climbing_wall(wall)
			return

func enter_ladder(ladder: Node3D) -> void:
	if is_climbing:
		return

	current_ladder = ladder
	is_climbing = true
	is_wall_climbing = false

	# Tell player to stop normal movement
	if player.has_method("set_climbing"):
		player.set_climbing(true)

	# Get ladder position and orientation
	var ladder_pos = ladder.global_position
	# Ladder's +Z is the front face where player climbs
	var ladder_front = ladder.global_transform.basis.z

	# Detect which side of the ladder the player is approaching from
	var to_player = player.global_position - ladder_pos
	var dot_front = to_player.x * ladder_front.x + to_player.z * ladder_front.z
	climb_side = 1.0 if dot_front >= 0 else -1.0

	# Player model is rotated 180 degrees, so we need to account for that
	# Player should face the ladder from whichever side they're on
	var facing_dir = ladder_front * climb_side
	var angle_to_ladder = atan2(facing_dir.x, facing_dir.z)
	player.rotation.y = angle_to_ladder

	# Lock and store rotation
	locked_rotation = player.rotation.y

	# Calculate initial climb position based on player height relative to ladder bottom
	var ladder_bottom = ladder.global_position.y - 2.0  # Default half-height
	if ladder.has_method("get_bottom_y"):
		ladder_bottom = ladder.get_bottom_y()

	# Set target body position (will lerp toward it)
	target_body_pos = Vector3(
		ladder_pos.x + ladder_front.x * 0.55 * climb_side,
		player.global_position.y,  # Keep current Y, will be updated in physics
		ladder_pos.z + ladder_front.z * 0.55 * climb_side
	)

	climb_position = maxf(0.0, player.global_position.y - ladder_bottom)
	climb_phase = 0.0

	# Initialize smooth positions to actual rung positions
	# Hands start at eye level (about 5-6 rungs above feet)
	var pelvis_rung_index = floor(climb_position / rung_spacing)
	var init_left_hand_rung = pelvis_rung_index + 5  # At eye level
	var init_right_hand_rung = pelvis_rung_index + 6  # Slightly above eye level
	var init_left_foot_rung = pelvis_rung_index
	var init_right_foot_rung = pelvis_rung_index + 1

	var init_left_hand_height = ladder_bottom + init_left_hand_rung * rung_spacing
	var init_right_hand_height = ladder_bottom + init_right_hand_rung * rung_spacing
	var init_left_foot_height = ladder_bottom + init_left_foot_rung * rung_spacing
	var init_right_foot_height = ladder_bottom + init_right_foot_rung * rung_spacing

	var toward_ladder = -ladder_front * climb_side
	var ladder_right = ladder.global_transform.basis.x
	var grip_spread := 0.1

	smooth_left_hand_pos = Vector3(
		ladder_pos.x - ladder_right.x * grip_spread * climb_side,
		init_left_hand_height,
		ladder_pos.z - ladder_right.z * grip_spread * climb_side
	) + toward_ladder * 0.08

	smooth_right_hand_pos = Vector3(
		ladder_pos.x + ladder_right.x * grip_spread * climb_side,
		init_right_hand_height,
		ladder_pos.z + ladder_right.z * grip_spread * climb_side
	) + toward_ladder * 0.08

	var foot_spread := 0.1
	smooth_left_foot_pos = Vector3(
		ladder_pos.x - ladder_right.x * foot_spread * climb_side,
		init_left_foot_height,
		ladder_pos.z - ladder_right.z * foot_spread * climb_side
	) + toward_ladder * 0.05

	smooth_right_foot_pos = Vector3(
		ladder_pos.x + ladder_right.x * foot_spread * climb_side,
		init_right_foot_height,
		ladder_pos.z + ladder_right.z * foot_spread * climb_side
	) + toward_ladder * 0.05

	started_climbing.emit()
	print("Started climbing ladder at height: ", climb_position)

func enter_climbing_wall(wall: Node3D) -> void:
	if is_climbing:
		return

	current_ladder = wall
	is_climbing = true
	is_wall_climbing = true
	climb_side = 1.0  # Walls are only climbed from the front

	# Tell player to stop normal movement
	if player.has_method("set_climbing"):
		player.set_climbing(true)

	# Get wall position and orientation
	var wall_pos = wall.global_position
	var wall_front = wall.global_transform.basis.z
	var wall_right = wall.global_transform.basis.x

	# Calculate initial lateral position based on where player is approaching from
	var to_player = player.global_position - wall_pos
	wall_lateral_pos = to_player.dot(wall_right)

	# Clamp to wall width
	var half_width = 2.5
	if wall.get("wall_width"):
		half_width = wall.wall_width / 2.0 - 0.5
	wall_lateral_pos = clamp(wall_lateral_pos, -half_width, half_width)

	# Player model is rotated 180 degrees, so use same calculation as ladder
	var angle_to_wall = atan2(wall_front.x, wall_front.z)
	player.rotation.y = angle_to_wall

	# Lock and store rotation
	locked_rotation = player.rotation.y

	# Set target body position (will lerp toward it)
	var base_pos = wall_pos + wall_front * 0.85 + wall_right * wall_lateral_pos
	target_body_pos = Vector3(base_pos.x, player.global_position.y, base_pos.z)

	# Calculate initial climb position
	var wall_bottom = wall.global_position.y - 2.5
	if wall.has_method("get_bottom_y"):
		wall_bottom = wall.get_bottom_y()

	climb_position = maxf(0.0, player.global_position.y - wall_bottom)
	climb_phase = 0.0

	# Find initial holds first
	_find_nearest_holds()

	# Initialize smooth positions to the found holds (or defaults)
	var toward_wall = -wall_front
	var hand_height = player.global_position.y + 1.0  # Hands at eye level
	var foot_height = player.global_position.y - 0.9

	if current_left_hand_hold != null:
		smooth_left_hand_pos = current_left_hand_hold.global_position
	else:
		smooth_left_hand_pos = Vector3(player.global_position.x - wall_right.x * 0.3, hand_height, player.global_position.z) + toward_wall * 0.4

	if current_right_hand_hold != null:
		smooth_right_hand_pos = current_right_hand_hold.global_position
	else:
		smooth_right_hand_pos = Vector3(player.global_position.x + wall_right.x * 0.3, hand_height, player.global_position.z) + toward_wall * 0.4

	if current_left_foot_hold != null:
		smooth_left_foot_pos = current_left_foot_hold.global_position
	else:
		smooth_left_foot_pos = Vector3(player.global_position.x - wall_right.x * 0.15, foot_height, player.global_position.z) + toward_wall * 0.4

	if current_right_foot_hold != null:
		smooth_right_foot_pos = current_right_foot_hold.global_position
	else:
		smooth_right_foot_pos = Vector3(player.global_position.x + wall_right.x * 0.15, foot_height, player.global_position.z) + toward_wall * 0.4

	# Debug: Print found holds
	print("Initial holds found:")
	var lh_name: String = str(current_left_hand_hold.name) if current_left_hand_hold != null else "NONE"
	var rh_name: String = str(current_right_hand_hold.name) if current_right_hand_hold != null else "NONE"
	var lf_name: String = str(current_left_foot_hold.name) if current_left_foot_hold != null else "NONE"
	var rf_name: String = str(current_right_foot_hold.name) if current_right_foot_hold != null else "NONE"
	print("  Left hand: ", lh_name)
	print("  Right hand: ", rh_name)
	print("  Left foot: ", lf_name)
	print("  Right foot: ", rf_name)

	started_climbing.emit()
	print("Started climbing wall at height: ", climb_position)

func exit_ladder() -> void:
	if not is_climbing:
		return

	is_climbing = false
	is_wall_climbing = false
	current_ladder = null
	wall_lateral_pos = 0.0
	climb_hip_offset = 0.0
	is_settling = false
	settle_timer = 0.0
	reach_phase = ReachPhase.IDLE
	reaching_limb = ""
	reach_target_hold = null
	reach_timer = 0.0
	current_left_hand_hold = null
	current_right_hand_hold = null
	current_left_foot_hold = null
	current_right_foot_hold = null

	# Tell player to resume normal movement
	if player.has_method("set_climbing"):
		player.set_climbing(false)

	# Disable climbing IK
	if left_leg_ik:
		left_leg_ik.interpolation = 0.0
	if right_leg_ik:
		right_leg_ik.interpolation = 0.0

	# Reset hip pose
	if hips_idx >= 0 and skeleton:
		skeleton.set_bone_pose(hips_idx, original_hips_pose)

	stopped_climbing.emit()
	print("Stopped climbing")

func _find_nearest_holds() -> void:
	if not current_ladder or not current_ladder.has_method("get_handholds_in_range"):
		return

	var wall_pos = current_ladder.global_position
	var wall_right = current_ladder.global_transform.basis.x

	# Player's lateral position on the wall
	var player_lateral = (player.global_position - wall_pos).dot(wall_right)

	# Hands should reach ABOVE shoulder - min height at shoulder level
	var min_hand_height = player.global_position.y + 0.6

	# Max height for footholds - below waist
	var max_foot_height = player.global_position.y + 0.1

	# Max lateral spread for feet (hip width)
	var max_foot_spread := 0.5

	# === HANDHOLDS ===
	var best_left_hand: Node3D = null
	var best_left_hand_dist := 2.0
	var best_right_hand: Node3D = null
	var best_right_hand_dist := 2.0

	var handholds = current_ladder.get_handholds_in_range(player.global_position, 3.0)

	# First pass: find best left hand (prefers left side)
	for hold in handholds:
		if hold.global_position.y < min_hand_height:
			continue

		var hold_lateral = (hold.global_position - wall_pos).dot(wall_right)

		# Left hand prefers holds to the left
		if hold_lateral <= player_lateral + 0.3:
			# Score: prefer higher holds and closer laterally
			var height_bonus = (hold.global_position.y - min_hand_height) * 0.5
			var dist = hold.global_position.distance_to(player.global_position + Vector3(0, 1.2, 0))
			var score = dist - height_bonus
			if score < best_left_hand_dist:
				best_left_hand_dist = score
				best_left_hand = hold

	# Second pass: find best right hand, excluding the hold left hand is using
	for hold in handholds:
		if hold.global_position.y < min_hand_height:
			continue
		# Don't use the same hold as left hand
		if hold == best_left_hand:
			continue

		var hold_lateral = (hold.global_position - wall_pos).dot(wall_right)

		# Right hand prefers holds to the right
		if hold_lateral >= player_lateral - 0.3:
			var height_bonus = (hold.global_position.y - min_hand_height) * 0.5
			var dist = hold.global_position.distance_to(player.global_position + Vector3(0, 1.2, 0))
			var score = dist - height_bonus
			if score < best_right_hand_dist:
				best_right_hand_dist = score
				best_right_hand = hold

	current_left_hand_hold = best_left_hand
	current_right_hand_hold = best_right_hand

	# === FOOTHOLDS ===
	var best_left_foot: Node3D = null
	var best_left_foot_dist := 2.0
	var best_right_foot: Node3D = null
	var best_right_foot_dist := 2.0

	var footholds = current_ladder.get_footholds_in_range(player.global_position, 3.0)

	# First pass: find best left foot
	for hold in footholds:
		if hold.global_position.y > max_foot_height:
			continue

		var hold_lateral = (hold.global_position - wall_pos).dot(wall_right)

		# Limit how far left the foot can reach
		if hold_lateral > player_lateral + 0.1:
			continue
		if abs(hold_lateral - player_lateral) > max_foot_spread:
			continue

		var dist = hold.global_position.distance_to(player.global_position + Vector3(0, -0.7, 0))
		if dist < best_left_foot_dist:
			best_left_foot_dist = dist
			best_left_foot = hold

	# Second pass: find best right foot, excluding left foot's hold
	for hold in footholds:
		if hold.global_position.y > max_foot_height:
			continue
		# Don't use same hold as left foot
		if hold == best_left_foot:
			continue

		var hold_lateral = (hold.global_position - wall_pos).dot(wall_right)

		# Limit how far right the foot can reach
		if hold_lateral < player_lateral - 0.1:
			continue
		if abs(hold_lateral - player_lateral) > max_foot_spread:
			continue

		var dist = hold.global_position.distance_to(player.global_position + Vector3(0, -0.7, 0))
		if dist < best_right_foot_dist:
			best_right_foot_dist = dist
			best_right_foot = hold

	current_left_foot_hold = best_left_foot
	current_right_foot_hold = best_right_foot

func _update_wall_climbing_movement(delta: float, climb_input: float, lateral_input: float, _wall_pos: Vector3, wall_front: Vector3, wall_right: Vector3, snap_distance: float) -> void:
	# Reach-then-pull wall climbing: limb reaches first, then body follows
	var wall_pos = current_ladder.global_position

	match reach_phase:
		ReachPhase.REACHING:
			_process_reaching_phase(delta, wall_pos, wall_front, wall_right, snap_distance)
		ReachPhase.PULLING:
			_process_pulling_phase(delta, wall_pos, wall_front, wall_right, snap_distance)
		ReachPhase.IDLE:
			# Keep body snapped to current holds
			_snap_to_current_holds(wall_pos, wall_front, wall_right, snap_distance)

			if abs(climb_input) < 0.1 and abs(lateral_input) < 0.1:
				return

			# Find target hold in the movement direction
			var target_hold = _find_hold_in_direction(climb_input, lateral_input, wall_pos, wall_right)
			if not target_hold:
				return

			# Select which limb reaches for the hold
			reaching_limb = _select_reaching_limb(climb_input, lateral_input)
			reach_target_hold = target_hold

			# Store the reaching limb's current position
			match reaching_limb:
				"left_hand": reach_from_pos = smooth_left_hand_pos
				"right_hand": reach_from_pos = smooth_right_hand_pos
				"left_foot": reach_from_pos = smooth_left_foot_pos
				"right_foot": reach_from_pos = smooth_right_foot_pos

			reach_timer = 0.0
			reach_phase = ReachPhase.REACHING

			# Pre-calculate where the body will go after the reach
			var hold_pos = target_hold.global_position
			var target_y = hold_pos.y - 0.8
			var target_lateral = (hold_pos - wall_pos).dot(wall_right)
			var base_pos = wall_pos + wall_front * snap_distance + wall_right * target_lateral
			last_move_target = Vector3(base_pos.x, target_y, base_pos.z)

func _process_reaching_phase(delta: float, wall_pos: Vector3, wall_front: Vector3, wall_right: Vector3, snap_distance: float) -> void:
	reach_timer += delta

	# Body stays on current holds - don't move
	_snap_to_current_holds(wall_pos, wall_front, wall_right, snap_distance)

	# Transition to pulling when reach is complete
	if reach_timer >= reach_duration:
		reach_phase = ReachPhase.PULLING
		settle_timer = 0.0

		# Assign the reaching limb's hold
		match reaching_limb:
			"left_hand": current_left_hand_hold = reach_target_hold
			"right_hand": current_right_hand_hold = reach_target_hold
			"left_foot": current_left_foot_hold = reach_target_hold
			"right_foot": current_right_foot_hold = reach_target_hold

		# Update other limbs' holds (preserve the reaching limb's hold)
		_find_nearest_holds_excluding(reaching_limb)

	# Update climb_position
	var wall_bottom = current_ladder.get_bottom_y() if current_ladder.has_method("get_bottom_y") else wall_pos.y - 2.5
	climb_position = player.global_position.y - wall_bottom

func _process_pulling_phase(delta: float, wall_pos: Vector3, wall_front: Vector3, wall_right: Vector3, snap_distance: float) -> void:
	settle_timer += delta
	var dist_to_target = player.global_position.distance_to(last_move_target)

	if (dist_to_target < settle_threshold and settle_timer >= settle_duration) or settle_timer > 1.5:
		# Done pulling - return to idle
		reach_phase = ReachPhase.IDLE
		settle_timer = 0.0
		reaching_limb = ""
		return

	# Move body toward target
	var move_speed = climb_speed * delta * 1.2
	player.global_position.y = lerpf(player.global_position.y, last_move_target.y, move_speed)

	var settle_lateral = (last_move_target - wall_pos).dot(wall_right)
	wall_lateral_pos = lerpf(wall_lateral_pos, settle_lateral, move_speed)

	# Clamp to wall width
	var half_width = 2.5
	if current_ladder.get("wall_width"):
		half_width = current_ladder.wall_width / 2.0 - 0.5
	wall_lateral_pos = clamp(wall_lateral_pos, -half_width, half_width)

	var settle_base = wall_pos + wall_front * snap_distance + wall_right * wall_lateral_pos
	target_body_pos = Vector3(settle_base.x, player.global_position.y, settle_base.z)
	player.global_position = player.global_position.lerp(target_body_pos, body_lerp_speed * delta)

	# Update climb_position
	var wall_bottom = current_ladder.get_bottom_y() if current_ladder.has_method("get_bottom_y") else wall_pos.y - 2.5
	climb_position = player.global_position.y - wall_bottom

	# Update animation phase
	climb_phase += climb_speed * delta * 3.0

func _select_reaching_limb(climb_input: float, lateral_input: float) -> String:
	if climb_input > 0.1:
		# Moving UP: use hands
		if lateral_input < -0.1:
			return "left_hand"
		elif lateral_input > 0.1:
			return "right_hand"
		else:
			# Straight up: alternate hands
			last_reach_was_left = not last_reach_was_left
			return "left_hand" if last_reach_was_left else "right_hand"
	elif climb_input < -0.1:
		# Moving DOWN: use feet
		if lateral_input < -0.1:
			return "left_foot"
		elif lateral_input > 0.1:
			return "right_foot"
		else:
			# Straight down: alternate feet
			last_reach_was_left = not last_reach_was_left
			return "left_foot" if last_reach_was_left else "right_foot"
	else:
		# Pure lateral: use hand on that side
		if lateral_input < -0.1:
			return "left_hand"
		else:
			return "right_hand"

func _find_hold_in_direction(climb_input: float, lateral_input: float, _wall_pos: Vector3, wall_right: Vector3) -> Node3D:
	var search_radius := 1.5
	var hand_search_pos = player.global_position + Vector3.UP * 0.5
	var nearby_handholds = current_ladder.get_handholds_in_range(hand_search_pos, search_radius)

	var best_hold: Node3D = null
	var best_score := -999.0

	for hold in nearby_handholds:
		var to_hold = hold.global_position - player.global_position
		var lateral_offset = to_hold.dot(wall_right)
		var vertical_offset = to_hold.y

		var score := 0.0

		if climb_input > 0.1:
			score += vertical_offset * 2.0
		elif climb_input < -0.1:
			score -= vertical_offset * 2.0

		if lateral_input > 0.1:
			score += lateral_offset * 2.0
		elif lateral_input < -0.1:
			score -= lateral_offset * 2.0

		var dist = to_hold.length()
		score -= dist * 0.5

		if dist < 0.2:
			continue

		if score > best_score:
			best_score = score
			best_hold = hold

	return best_hold

func _find_nearest_holds_excluding(exclude_limb: String) -> void:
	# Save the reaching limb's hold before general search
	var saved_hold = reach_target_hold

	_find_nearest_holds()

	# Restore the reaching limb's hold
	match exclude_limb:
		"left_hand": current_left_hand_hold = saved_hold
		"right_hand": current_right_hand_hold = saved_hold
		"left_foot": current_left_foot_hold = saved_hold
		"right_foot": current_right_foot_hold = saved_hold

func _snap_to_current_holds(wall_pos: Vector3, wall_front: Vector3, wall_right: Vector3, snap_distance: float) -> void:
	# Keep player position based on current holds - smoothly
	var base_pos = wall_pos + wall_front * snap_distance + wall_right * wall_lateral_pos
	target_body_pos = Vector3(base_pos.x, player.global_position.y, base_pos.z)
	var delta = get_physics_process_delta_time()
	player.global_position = player.global_position.lerp(target_body_pos, body_lerp_speed * delta)
	player.velocity = Vector3.ZERO

func _physics_process(delta: float) -> void:
	if not setup_complete or not player:
		return

	# Update IK interpolation
	var target_interp = 1.0 if is_climbing else 0.0

	if left_leg_ik:
		left_leg_ik.interpolation = lerpf(left_leg_ik.interpolation, target_interp, 10.0 * delta)
	if right_leg_ik:
		right_leg_ik.interpolation = lerpf(right_leg_ik.interpolation, target_interp, 10.0 * delta)

	if not is_climbing or not current_ladder:
		return

	# Lock player rotation while climbing
	player.rotation.y = locked_rotation

	# Get ladder/wall position and orientation
	var ladder_pos = current_ladder.global_position
	var ladder_front = current_ladder.global_transform.basis.z
	var ladder_right = current_ladder.global_transform.basis.x
	var snap_distance = 0.85 if is_wall_climbing else 0.55

	# Handle climbing input
	var climb_input := 0.0
	if Input.is_action_pressed("move_forward"):
		climb_input = 1.0
	elif Input.is_action_pressed("move_back"):
		climb_input = -1.0

	var lateral_input := 0.0
	if Input.is_action_pressed("move_left"):
		lateral_input = -1.0
	elif Input.is_action_pressed("move_right"):
		lateral_input = 1.0

	if is_wall_climbing:
		# Wall climbing: movement based on available holds
		var wall_bottom = current_ladder.get_bottom_y() if current_ladder.has_method("get_bottom_y") else ladder_pos.y - 2.5
		var wall_top = current_ladder.get_top_y() if current_ladder.has_method("get_top_y") else ladder_pos.y + 2.5
		var half_width = 2.5
		if current_ladder.get("wall_width"):
			half_width = current_ladder.wall_width / 2.0 - 0.3

		# Check for exit at bottom (pressing down when near bottom)
		if player.global_position.y <= wall_bottom + 0.5 and climb_input < -0.1:
			# Exit at bottom
			player.global_position.y = wall_bottom + 0.1
			exit_ladder()
			return

		# Check for exit at top (pressing up when near top)
		if player.global_position.y >= wall_top - 1.0 and climb_input > 0.1:
			# Mount at top - step off on top of wall
			player.global_position.y = wall_top + 0.1
			player.global_position += ladder_front * 0.5  # Step forward onto top
			exit_ladder()
			return

		# Check for exit at left edge (pressing left with no holds available on left)
		if lateral_input < -0.1 and wall_lateral_pos <= -half_width + 0.3:
			# Check if there are any holds further left
			var has_left_holds = false
			var search_pos = player.global_position + Vector3(0, 0.5, 0)
			var nearby = current_ladder.get_handholds_in_range(search_pos, 1.5)
			for hold in nearby:
				var hold_lateral = (hold.global_position - ladder_pos).dot(ladder_right)
				if hold_lateral < wall_lateral_pos - 0.2:
					has_left_holds = true
					break
			if not has_left_holds:
				# Exit off left side
				player.global_position -= ladder_right * 0.5
				exit_ladder()
				return

		# Check for exit at right edge (pressing right with no holds available on right)
		if lateral_input > 0.1 and wall_lateral_pos >= half_width - 0.3:
			# Check if there are any holds further right
			var has_right_holds = false
			var search_pos = player.global_position + Vector3(0, 0.5, 0)
			var nearby = current_ladder.get_handholds_in_range(search_pos, 1.5)
			for hold in nearby:
				var hold_lateral = (hold.global_position - ladder_pos).dot(ladder_right)
				if hold_lateral > wall_lateral_pos + 0.2:
					has_right_holds = true
					break
			if not has_right_holds:
				# Exit off right side
				player.global_position += ladder_right * 0.5
				exit_ladder()
				return

		_update_wall_climbing_movement(delta, climb_input, lateral_input, ladder_pos, ladder_front, ladder_right, snap_distance)
		_update_wall_climbing_ik()  # Update IK for wall climbing
		return  # Skip the ladder-specific code below
	else:
		# Ladder climbing: free vertical movement on rungs
		# Update climb position and phase
		climb_position += climb_input * climb_speed * delta
		if abs(climb_input) > 0.1:
			climb_phase += climb_speed * delta * 3.0

	# Get ladder bounds
	var ladder_bottom := current_ladder.global_position.y - 2.0
	var ladder_top := current_ladder.global_position.y + 2.0

	if current_ladder.has_method("get_bottom_y"):
		ladder_bottom = current_ladder.get_bottom_y()
	if current_ladder.has_method("get_top_y"):
		ladder_top = current_ladder.get_top_y()

	var ladder_height = ladder_top - ladder_bottom

	# Clamp climb position
	climb_position = clamp(climb_position, 0.0, ladder_height)

	# Exit at top or bottom
	if climb_position <= 0.0 and climb_input < 0:
		exit_ladder()
		return
	if climb_position >= ladder_height - 0.3 and climb_input > 0:
		# Mount at top - step off on the side the player is climbing from
		player.global_position.y = ladder_top + 0.1
		player.global_position += ladder_front * 0.8 * climb_side
		exit_ladder()
		return

	# Update target body position
	var base_pos = ladder_pos + ladder_front * snap_distance * climb_side
	target_body_pos = Vector3(base_pos.x, ladder_bottom + climb_position, base_pos.z)

	# Smoothly move player toward target position
	player.global_position = player.global_position.lerp(target_body_pos, body_lerp_speed * delta)
	player.velocity = Vector3.ZERO

	# Update IK targets
	_update_climbing_ik()

func _update_climbing_ik() -> void:
	if not current_ladder:
		return

	if is_wall_climbing:
		_update_wall_climbing_ik()
		return

	_update_ladder_climbing_ik()

func _update_ladder_climbing_ik() -> void:
	var ladder_pos = current_ladder.global_position
	var ladder_front = current_ladder.global_transform.basis.z  # Front face of ladder

	# Get ladder bottom for absolute positioning
	var ladder_bottom := current_ladder.global_position.y - 2.0
	if current_ladder.has_method("get_bottom_y"):
		ladder_bottom = current_ladder.get_bottom_y()

	# Direction toward the ladder surface (accounts for which side we're on)
	var toward_ladder = -ladder_front * climb_side

	# Use ladder's right axis for consistent positioning regardless of which side
	var ladder_right = current_ladder.global_transform.basis.x

	# Calculate which rung each limb should be on based on climb_position
	# Rungs are spaced rung_spacing apart from ladder_bottom
	var pelvis_rung_index = floor(climb_position / rung_spacing)

	# Hands reach up - alternate which hand is higher
	# Use climb_position to determine alternation (one rung cycle = one hand swap)
	var hand_cycle = fmod(climb_position / rung_spacing, 2.0)
	var left_hand_higher = hand_cycle < 1.0

	var base_hand_rung = pelvis_rung_index + 5  # Hands at eye level (~5 rungs above feet)
	var left_hand_rung_idx = base_hand_rung + (1 if left_hand_higher else 0)
	var right_hand_rung_idx = base_hand_rung + (0 if left_hand_higher else 1)

	var left_hand_rung_y = ladder_bottom + left_hand_rung_idx * rung_spacing
	var right_hand_rung_y = ladder_bottom + right_hand_rung_idx * rung_spacing

	# Hands positioned relative to ladder center, spread along ladder's X axis
	# Left hand on left side of rung, right hand on right side (from player's view)
	var grip_spread := 0.1  # Distance from center to each hand
	var left_hand_pos = Vector3(
		ladder_pos.x - ladder_right.x * grip_spread * climb_side,
		left_hand_rung_y,
		ladder_pos.z - ladder_right.z * grip_spread * climb_side
	)
	left_hand_pos += toward_ladder * 0.08  # Move toward ladder surface

	var right_hand_pos = Vector3(
		ladder_pos.x + ladder_right.x * grip_spread * climb_side,
		right_hand_rung_y,
		ladder_pos.z + ladder_right.z * grip_spread * climb_side
	)
	right_hand_pos += toward_ladder * 0.08

	# Smoothly interpolate to target positions
	var delta = get_physics_process_delta_time()
	smooth_left_hand_pos = smooth_left_hand_pos.lerp(left_hand_pos, ik_lerp_speed * delta)
	smooth_right_hand_pos = smooth_right_hand_pos.lerp(right_hand_pos, ik_lerp_speed * delta)

	left_hand_target.global_position = smooth_left_hand_pos
	right_hand_target.global_position = smooth_right_hand_pos

	# Hand rotation for gripping horizontal rungs
	# Palms face inward toward ladder, fingers wrap around rung
	var hand_basis = Basis.looking_at(toward_ladder, Vector3.UP)
	# Rotate palms to face down/inward (positive rotation tilts palms down)
	hand_basis = hand_basis.rotated(ladder_right.normalized(), PI / 4.0)

	left_hand_target.global_transform.basis = hand_basis
	right_hand_target.global_transform.basis = hand_basis

	# Override arms IK targets while climbing
	if arms_ik_controller and arms_ik_controller.ik_ready:
		if arms_ik_controller.left_target:
			arms_ik_controller.left_target.global_transform = left_hand_target.global_transform
		if arms_ik_controller.right_target:
			arms_ik_controller.right_target.global_transform = right_hand_target.global_transform
		if arms_ik_controller.left_ik:
			arms_ik_controller.left_ik.interpolation = 1.0
		if arms_ik_controller.right_ik:
			arms_ik_controller.right_ik.interpolation = 1.0

	# FEET: Opposite pattern from hands (when left hand up, right foot up)
	var base_foot_rung = pelvis_rung_index
	var left_foot_rung_idx = base_foot_rung + (0 if left_hand_higher else 1)
	var right_foot_rung_idx = base_foot_rung + (1 if left_hand_higher else 0)

	var left_foot_rung_y = ladder_bottom + left_foot_rung_idx * rung_spacing
	var right_foot_rung_y = ladder_bottom + right_foot_rung_idx * rung_spacing

	# Feet positioned relative to ladder center, spread along ladder's X axis
	# Left foot on left side, right foot on right side (from player's view)
	var foot_spread := 0.1  # Distance from center to each foot
	var left_foot_pos = Vector3(
		ladder_pos.x - ladder_right.x * foot_spread * climb_side,
		left_foot_rung_y,
		ladder_pos.z - ladder_right.z * foot_spread * climb_side
	)
	left_foot_pos += toward_ladder * 0.05  # Toes on rung

	var right_foot_pos = Vector3(
		ladder_pos.x + ladder_right.x * foot_spread * climb_side,
		right_foot_rung_y,
		ladder_pos.z + ladder_right.z * foot_spread * climb_side
	)
	right_foot_pos += toward_ladder * 0.05

	# Smoothly interpolate feet
	smooth_left_foot_pos = smooth_left_foot_pos.lerp(left_foot_pos, ik_lerp_speed * delta)
	smooth_right_foot_pos = smooth_right_foot_pos.lerp(right_foot_pos, ik_lerp_speed * delta)

	left_foot_target.global_position = smooth_left_foot_pos
	right_foot_target.global_position = smooth_right_foot_pos

	# Foot rotation - toes pointing toward ladder
	var foot_basis = Basis.looking_at(toward_ladder, Vector3.UP)
	left_foot_target.global_transform.basis = foot_basis
	right_foot_target.global_transform.basis = foot_basis

	# Hip and knee adjustment for realistic pushing motion
	# The lower leg is the "pushing" leg - it should have bent knee and drive the body up
	var left_foot_lower = left_foot_rung_idx < right_foot_rung_idx
	var push_progress = fmod(climb_position / rung_spacing, 1.0)  # 0 to 1 within each rung

	# Hip bob: body rises as pushing leg extends, dips when switching legs
	var hip_bob = sin(push_progress * PI) * 0.08  # Bob up during push, settle between
	var target_hip_offset = hip_bob

	# Smoothly interpolate hip offset
	climb_hip_offset = lerpf(climb_hip_offset, target_hip_offset, 8.0 * delta)

	# Apply hip offset to skeleton if we have hips bone
	if hips_idx >= 0 and skeleton:
		var hip_pose = original_hips_pose
		hip_pose.origin.y += climb_hip_offset
		# Slight hip tilt toward the pushing leg
		var tilt_angle = 0.05 if left_foot_lower else -0.05
		hip_pose.basis = hip_pose.basis.rotated(Vector3.FORWARD, tilt_angle * push_progress)
		skeleton.set_bone_pose(hips_idx, hip_pose)

	# Update knee magnets - pushing leg has knee bent outward, rising leg straighter
	# Magnet points where the knee should bend toward
	var knee_out = toward_ladder * -0.5 + Vector3.DOWN * 0.3  # Knee bends away from ladder and down
	var knee_in = toward_ladder * 0.2 + Vector3.DOWN * 0.5   # Knee stays closer to ladder

	if left_leg_ik:
		left_leg_ik.magnet = knee_out if left_foot_lower else knee_in
	if right_leg_ik:
		right_leg_ik.magnet = knee_in if left_foot_lower else knee_out

func _update_wall_climbing_ik() -> void:
	if not current_ladder:
		return

	var wall_front = current_ladder.global_transform.basis.z
	var delta = get_physics_process_delta_time()

	# Holds are updated only when settling at a new position (not every frame)

	# Hand rotation for gripping wall holds
	# Palm faces toward wall, fingers curl around hold
	var toward_wall = -wall_front
	var wall_right = current_ladder.global_transform.basis.x

	# Hand rotation for gripping wall holds - fingers point toward wall, palms face down
	# Use wall_front (away from wall) so -Z points away, meaning hand faces toward wall
	var hand_basis = Basis.looking_at(wall_front, Vector3.UP)
	# Rotate to tilt palms down toward the hold
	hand_basis = hand_basis.rotated(wall_right.normalized(), -PI / 4.0)

	# Calculate default hand positions on wall surface (relative to player position)
	var hand_height = player.global_position.y + 1.0  # Hands at eye level
	var default_left_hand_pos = Vector3(player.global_position.x - wall_right.x * 0.3, hand_height, player.global_position.z) + toward_wall * 0.4
	var default_right_hand_pos = Vector3(player.global_position.x + wall_right.x * 0.3, hand_height, player.global_position.z) + toward_wall * 0.4

	# Left hand
	var left_hand_target_pos: Vector3
	if reach_phase == ReachPhase.REACHING and reaching_limb == "left_hand" and reach_target_hold:
		# Arc motion: lift away from wall during reach
		var t = _reach_ease(clampf(reach_timer / reach_duration, 0.0, 1.0))
		var lift = sin(t * PI) * 0.15
		left_hand_target_pos = reach_from_pos.lerp(reach_target_hold.global_position, t) + wall_front * lift
		smooth_left_hand_pos = left_hand_target_pos  # Direct position, no lerp lag
	elif reach_phase == ReachPhase.PULLING and reaching_limb == "left_hand" and reach_target_hold:
		left_hand_target_pos = reach_target_hold.global_position
		smooth_left_hand_pos = smooth_left_hand_pos.lerp(left_hand_target_pos, wall_ik_lerp_speed * 2.0 * delta)
	else:
		left_hand_target_pos = current_left_hand_hold.global_position if current_left_hand_hold != null else default_left_hand_pos
		smooth_left_hand_pos = smooth_left_hand_pos.lerp(left_hand_target_pos, wall_ik_lerp_speed * delta)
	left_hand_target.global_position = smooth_left_hand_pos
	left_hand_target.global_transform.basis = hand_basis

	# Right hand
	var right_hand_target_pos: Vector3
	if reach_phase == ReachPhase.REACHING and reaching_limb == "right_hand" and reach_target_hold:
		var t = _reach_ease(clampf(reach_timer / reach_duration, 0.0, 1.0))
		var lift = sin(t * PI) * 0.15
		right_hand_target_pos = reach_from_pos.lerp(reach_target_hold.global_position, t) + wall_front * lift
		smooth_right_hand_pos = right_hand_target_pos
	elif reach_phase == ReachPhase.PULLING and reaching_limb == "right_hand" and reach_target_hold:
		right_hand_target_pos = reach_target_hold.global_position
		smooth_right_hand_pos = smooth_right_hand_pos.lerp(right_hand_target_pos, wall_ik_lerp_speed * 2.0 * delta)
	else:
		right_hand_target_pos = current_right_hand_hold.global_position if current_right_hand_hold != null else default_right_hand_pos
		smooth_right_hand_pos = smooth_right_hand_pos.lerp(right_hand_target_pos, wall_ik_lerp_speed * delta)
	right_hand_target.global_position = smooth_right_hand_pos
	right_hand_target.global_transform.basis = hand_basis

	# Override arms IK - always active while wall climbing
	if arms_ik_controller and arms_ik_controller.ik_ready:
		if arms_ik_controller.left_target:
			arms_ik_controller.left_target.global_transform = left_hand_target.global_transform
		if arms_ik_controller.right_target:
			arms_ik_controller.right_target.global_transform = right_hand_target.global_transform
		if arms_ik_controller.left_ik:
			arms_ik_controller.left_ik.interpolation = 1.0
		if arms_ik_controller.right_ik:
			arms_ik_controller.right_ik.interpolation = 1.0

	# Calculate default foot positions on wall surface (relative to player position)
	var foot_height = player.global_position.y - 0.9  # Feet below player's center
	var default_left_foot_pos = Vector3(player.global_position.x - wall_right.x * 0.15, foot_height, player.global_position.z) + toward_wall * 0.4
	var default_right_foot_pos = Vector3(player.global_position.x + wall_right.x * 0.15, foot_height, player.global_position.z) + toward_wall * 0.4

	# Left foot
	var left_foot_target_pos: Vector3
	if reach_phase == ReachPhase.REACHING and reaching_limb == "left_foot" and reach_target_hold:
		var t = _reach_ease(clampf(reach_timer / reach_duration, 0.0, 1.0))
		var lift = sin(t * PI) * 0.12
		left_foot_target_pos = reach_from_pos.lerp(reach_target_hold.global_position, t) + wall_front * lift
		smooth_left_foot_pos = left_foot_target_pos
	elif reach_phase == ReachPhase.PULLING and reaching_limb == "left_foot" and reach_target_hold:
		left_foot_target_pos = reach_target_hold.global_position
		smooth_left_foot_pos = smooth_left_foot_pos.lerp(left_foot_target_pos, wall_ik_lerp_speed * 2.0 * delta)
	else:
		left_foot_target_pos = current_left_foot_hold.global_position if current_left_foot_hold != null else default_left_foot_pos
		smooth_left_foot_pos = smooth_left_foot_pos.lerp(left_foot_target_pos, wall_ik_lerp_speed * delta)
	left_foot_target.global_position = smooth_left_foot_pos
	left_foot_target.global_transform.basis = hand_basis

	# Right foot
	var right_foot_target_pos: Vector3
	if reach_phase == ReachPhase.REACHING and reaching_limb == "right_foot" and reach_target_hold:
		var t = _reach_ease(clampf(reach_timer / reach_duration, 0.0, 1.0))
		var lift = sin(t * PI) * 0.12
		right_foot_target_pos = reach_from_pos.lerp(reach_target_hold.global_position, t) + wall_front * lift
		smooth_right_foot_pos = right_foot_target_pos
	elif reach_phase == ReachPhase.PULLING and reaching_limb == "right_foot" and reach_target_hold:
		right_foot_target_pos = reach_target_hold.global_position
		smooth_right_foot_pos = smooth_right_foot_pos.lerp(right_foot_target_pos, wall_ik_lerp_speed * 2.0 * delta)
	else:
		right_foot_target_pos = current_right_foot_hold.global_position if current_right_foot_hold != null else default_right_foot_pos
		smooth_right_foot_pos = smooth_right_foot_pos.lerp(right_foot_target_pos, wall_ik_lerp_speed * delta)
	right_foot_target.global_position = smooth_right_foot_pos
	right_foot_target.global_transform.basis = hand_basis

	# Hip and knee adjustment for wall climbing
	# (toward_wall already defined above for hand orientation)

	# Determine which foot is lower (pushing leg)
	var left_foot_y = smooth_left_foot_pos.y if current_left_foot_hold != null else player.global_position.y
	var right_foot_y = smooth_right_foot_pos.y if current_right_foot_hold != null else player.global_position.y
	var left_foot_lower = left_foot_y < right_foot_y

	# Hip bob based on climbing motion
	var push_progress = fmod(climb_position / 0.5, 1.0)  # Approximate cycle
	var hip_bob = sin(push_progress * PI) * 0.06
	var target_hip_offset = hip_bob

	climb_hip_offset = lerpf(climb_hip_offset, target_hip_offset, 6.0 * delta)

	# Apply hip offset
	if hips_idx >= 0 and skeleton:
		var hip_pose = original_hips_pose
		hip_pose.origin.y += climb_hip_offset
		var tilt_angle = 0.04 if left_foot_lower else -0.04
		hip_pose.basis = hip_pose.basis.rotated(Vector3.FORWARD, tilt_angle)
		skeleton.set_bone_pose(hips_idx, hip_pose)

	# Knee magnets - pushing leg bends more
	var knee_out = toward_wall * -0.4 + Vector3.DOWN * 0.4
	var knee_in = toward_wall * 0.1 + Vector3.DOWN * 0.6

	if left_leg_ik:
		left_leg_ik.magnet = knee_out if left_foot_lower else knee_in
	if right_leg_ik:
		right_leg_ik.magnet = knee_in if left_foot_lower else knee_out

func _snap_to_rung(height: float, ladder_bottom: float) -> float:
	# Snap to nearest rung position
	var relative_height = height - ladder_bottom
	var rung_index = round(relative_height / rung_spacing)
	return ladder_bottom + rung_index * rung_spacing

func _reach_ease(t: float) -> float:
	return t * t * (3.0 - 2.0 * t)  # Smoothstep

func is_on_ladder() -> bool:
	return is_climbing
