extends Node3D
class_name MantleController

## Handles IK-based mantling/vaulting over hip-level obstacles

@export var grab_distance := 1.5  # Max distance to detect mantleable object
@export var max_mantle_height := 1.4  # Max height above feet that can be mantled
@export var min_mantle_height := 0.4  # Min height (below this is just a step)

enum MantleState { IDLE, REACHING, GRIPPING, VAULTING, LANDING }

var current_state := MantleState.IDLE
var state_progress := 0.0

# Timing for each phase
var reaching_duration := 0.33
var gripping_duration := 0.40
var vaulting_duration := 0.33
var landing_duration := 0.25

# References
var skeleton: Skeleton3D
var player: CharacterBody3D
var arms_ik_controller: Node
var ladder_controller: Node

# Leg IK
var left_leg_ik: SkeletonIK3D
var right_leg_ik: SkeletonIK3D
var left_foot_target: Marker3D
var right_foot_target: Marker3D

# Bone data
var left_leg_root := ""
var left_leg_tip := ""
var right_leg_root := ""
var right_leg_tip := ""
var hips_idx := -1
var original_hips_pose: Transform3D

# Target fence data
var target_fence: Node3D
var fence_top_y := 0.0
var fence_forward := Vector3.ZERO  # Direction player crosses the fence
var fence_right := Vector3.ZERO
var fence_center := Vector3.ZERO

# Positions captured at mantle start
var start_position := Vector3.ZERO
var land_position := Vector3.ZERO  # Where player ends up after vault

# Smoothed IK positions
var smooth_left_hand := Vector3.ZERO
var smooth_right_hand := Vector3.ZERO
var smooth_left_foot := Vector3.ZERO
var smooth_right_foot := Vector3.ZERO

# Hip offset during mantle
var mantle_hip_offset := 0.0
var mantle_hip_tilt := 0.0  # Forward lean angle (radians) applied to hips bone
var mantle_hip_roll := 0.0  # Sideways roll (radians) - body rolls over the fence

var setup_complete := false

func _ready() -> void:
	await get_tree().create_timer(0.65).timeout
	_setup()

func _setup() -> void:
	skeleton = _find_skeleton(get_parent())
	if not skeleton:
		push_error("MantleController: No skeleton found!")
		return

	player = _find_player()
	if not player:
		push_error("MantleController: No player found!")
		return

	arms_ik_controller = _find_arms_ik_controller()
	_find_leg_bones()
	_find_hips_bone()

	# Create foot IK targets
	left_foot_target = Marker3D.new()
	left_foot_target.name = "MantleLeftFoot"
	add_child(left_foot_target)

	right_foot_target = Marker3D.new()
	right_foot_target.name = "MantleRightFoot"
	add_child(right_foot_target)

	await get_tree().process_frame

	_setup_leg_ik()

	# Find ladder controller
	var parent = get_parent()
	for child in parent.get_children():
		if child is LadderClimbController:
			ladder_controller = child

	setup_complete = true
	print("MantleController: Setup complete!")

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

func _find_arms_ik_controller() -> Node:
	var parent = get_parent()
	for child in parent.get_children():
		if child is ArmsIKController:
			return child
	return null

func _find_leg_bones() -> void:
	if not skeleton:
		return
	for i in skeleton.get_bone_count():
		var bone_name = skeleton.get_bone_name(i)
		var lower = bone_name.to_lower()

		if "thigh" in lower or ("upper" in lower and "leg" in lower):
			if "l_" in lower or "left" in lower:
				left_leg_root = bone_name
			elif "r_" in lower or "right" in lower:
				right_leg_root = bone_name

		if "foot" in lower and not "toe" in lower:
			if "l_" in lower or "left" in lower:
				left_leg_tip = bone_name
			elif "r_" in lower or "right" in lower:
				right_leg_tip = bone_name

func _find_hips_bone() -> void:
	if not skeleton:
		return
	for i in skeleton.get_bone_count():
		var bone_name = skeleton.get_bone_name(i).to_lower()
		if "hips" in bone_name or "pelvis" in bone_name:
			hips_idx = i
			original_hips_pose = skeleton.get_bone_pose(i)
			break

func _setup_leg_ik() -> void:
	if left_leg_root.is_empty() or left_leg_tip.is_empty():
		return
	if right_leg_root.is_empty() or right_leg_tip.is_empty():
		return

	left_leg_ik = SkeletonIK3D.new()
	left_leg_ik.name = "MantleLeftLegIK"
	left_leg_ik.root_bone = left_leg_root
	left_leg_ik.tip_bone = left_leg_tip
	left_leg_ik.use_magnet = true
	left_leg_ik.magnet = Vector3(0, 0, 1)
	left_leg_ik.override_tip_basis = false
	left_leg_ik.interpolation = 0.0
	skeleton.add_child(left_leg_ik)
	left_leg_ik.target_node = left_foot_target.get_path()
	left_leg_ik.start()

	right_leg_ik = SkeletonIK3D.new()
	right_leg_ik.name = "MantleRightLegIK"
	right_leg_ik.root_bone = right_leg_root
	right_leg_ik.tip_bone = right_leg_tip
	right_leg_ik.use_magnet = true
	right_leg_ik.magnet = Vector3(0, 0, 1)
	right_leg_ik.override_tip_basis = false
	right_leg_ik.interpolation = 0.0
	skeleton.add_child(right_leg_ik)
	right_leg_ik.target_node = right_foot_target.get_path()
	right_leg_ik.start()

func _try_mantle() -> bool:
	# Don't mantle while climbing
	if ladder_controller and ladder_controller is LadderClimbController:
		if ladder_controller.is_on_ladder():
			return false

	# Don't mantle while already mantling
	if current_state != MantleState.IDLE:
		return false

	# Find nearby mantleable objects
	var fences = get_tree().get_nodes_in_group("mantleable")
	var best_fence: Node3D = null
	var best_dist := grab_distance

	for fence in fences:
		if not fence is Node3D:
			continue

		var dist = player.global_position.distance_to(fence.global_position)
		if dist > grab_distance + 1.0:
			continue

		# Check if fence is at mantleable height
		var top_y := 0.0
		if fence.has_method("get_top_y"):
			top_y = fence.get_top_y()
		else:
			top_y = fence.global_position.y + 1.0

		var height_above_feet = top_y - player.global_position.y
		if height_above_feet < min_mantle_height or height_above_feet > max_mantle_height:
			continue

		# Check if player is facing the fence (within ~90 degrees)
		var player_forward = -player.global_transform.basis.z
		var to_fence = (fence.global_position - player.global_position).normalized()
		to_fence.y = 0
		to_fence = to_fence.normalized()
		var facing_dot = player_forward.dot(to_fence)
		if facing_dot < 0.3:
			continue

		# Check horizontal distance
		var horizontal_dist = Vector2(
			player.global_position.x - fence.global_position.x,
			player.global_position.z - fence.global_position.z
		).length()

		if horizontal_dist < best_dist:
			best_dist = horizontal_dist
			best_fence = fence

	if best_fence:
		_start_mantle(best_fence)
		return true

	return false

func _start_mantle(fence: Node3D) -> void:
	target_fence = fence
	current_state = MantleState.REACHING
	state_progress = 0.0

	# Get fence properties
	if fence.has_method("get_top_y"):
		fence_top_y = fence.get_top_y()
	else:
		fence_top_y = fence.global_position.y + 1.0

	if fence.has_method("get_forward"):
		fence_forward = fence.get_forward()
	else:
		fence_forward = fence.global_transform.basis.z

	fence_center = fence.global_position

	# Determine which direction the player is crossing
	var player_forward = -player.global_transform.basis.z
	var dot_forward = player_forward.dot(fence_forward)
	if dot_forward < 0:
		fence_forward = -fence_forward  # Player is crossing from the other side

	# Use the player's actual right direction so hands/feet never cross
	fence_right = player.global_transform.basis.x

	# Save start state
	start_position = player.global_position

	# Landing position: on the other side of the fence
	land_position = fence_center + fence_forward * 1.2
	land_position.y = player.global_position.y  # Same ground height

	# Lock player movement
	if player.has_method("set_climbing"):
		player.set_climbing(true)

	# Initialize smooth positions from current state (use player orientation)
	var player_fwd = -player.global_transform.basis.z
	smooth_left_hand = player.global_position - fence_right * 0.3 + Vector3(0, 1.0, 0) + player_fwd * 0.3
	smooth_right_hand = player.global_position + fence_right * 0.3 + Vector3(0, 1.0, 0) + player_fwd * 0.3
	smooth_left_foot = player.global_position - fence_right * 0.15
	smooth_right_foot = player.global_position + fence_right * 0.15

	print("Starting mantle over fence at height: ", fence_top_y)

func _physics_process(delta: float) -> void:
	if not setup_complete or not player:
		return

	# Update leg IK interpolation
	var target_interp = 1.0 if (current_state != MantleState.IDLE and current_state != MantleState.LANDING) else 0.0
	if left_leg_ik:
		left_leg_ik.interpolation = lerpf(left_leg_ik.interpolation, target_interp, 10.0 * delta)
	if right_leg_ik:
		right_leg_ik.interpolation = lerpf(right_leg_ik.interpolation, target_interp, 10.0 * delta)

	if current_state == MantleState.IDLE:
		# Fade out hip offset, tilt, and roll
		if absf(mantle_hip_offset) > 0.001 or absf(mantle_hip_tilt) > 0.001 or absf(mantle_hip_roll) > 0.001:
			mantle_hip_offset = lerpf(mantle_hip_offset, 0.0, 8.0 * delta)
			mantle_hip_tilt = lerpf(mantle_hip_tilt, 0.0, 8.0 * delta)
			mantle_hip_roll = lerpf(mantle_hip_roll, 0.0, 8.0 * delta)
		return

	match current_state:
		MantleState.REACHING:
			_process_reaching(delta)
		MantleState.GRIPPING:
			_process_gripping(delta)
		MantleState.VAULTING:
			_process_vaulting(delta)
		MantleState.LANDING:
			_process_landing(delta)

	# Update hand IK
	_update_arm_ik()

	# Update foot IK targets
	left_foot_target.global_position = smooth_left_foot
	right_foot_target.global_position = smooth_right_foot

	# Apply hip offset, forward tilt, and sideways roll
	if hips_idx >= 0 and skeleton:
		var hip_pose = original_hips_pose
		hip_pose.origin.y += mantle_hip_offset
		# Forward lean: rotate hips on X axis so upper body tilts forward over fence
		if absf(mantle_hip_tilt) > 0.001:
			hip_pose.basis = hip_pose.basis * Basis(Vector3.RIGHT, mantle_hip_tilt)
		# Sideways roll: body rolls over the fence as legs swing
		if absf(mantle_hip_roll) > 0.001:
			hip_pose.basis = hip_pose.basis * Basis(Vector3.FORWARD, mantle_hip_roll)
		skeleton.set_bone_pose(hips_idx, hip_pose)

func _process_reaching(delta: float) -> void:
	# REACHING: Body approaches fence, hands reach up to fence top
	state_progress += delta / reaching_duration

	var t = clampf(state_progress, 0.0, 1.0)
	var ease_t = _ease_in_out(t)

	# Move player toward fence
	var approach_pos = start_position.lerp(
		Vector3(fence_center.x - fence_forward.x * 0.7, start_position.y, fence_center.z - fence_forward.z * 0.7),
		ease_t
	)
	player.global_position = approach_pos
	player.velocity = Vector3.ZERO

	# Hands reach up to fence top
	var hand_height = lerpf(start_position.y + 1.0, fence_top_y + 0.05, ease_t)
	var hand_forward_offset = lerpf(0.3, 0.15, ease_t)

	var target_left_hand = Vector3(
		fence_center.x - fence_right.x * 0.2,
		hand_height,
		fence_center.z - fence_right.z * 0.2
	) - fence_forward * hand_forward_offset
	var target_right_hand = Vector3(
		fence_center.x + fence_right.x * 0.2,
		hand_height,
		fence_center.z + fence_right.z * 0.2
	) - fence_forward * hand_forward_offset

	smooth_left_hand = smooth_left_hand.lerp(target_left_hand, 8.0 * delta)
	smooth_right_hand = smooth_right_hand.lerp(target_right_hand, 8.0 * delta)

	# Feet stay on ground
	smooth_left_foot = player.global_position - fence_right * 0.15
	smooth_right_foot = player.global_position + fence_right * 0.15

	# Slight hip raise as reaching
	mantle_hip_offset = lerpf(0.0, 0.05, ease_t)

	if state_progress >= 1.0:
		current_state = MantleState.GRIPPING
		state_progress = 0.0

func _process_gripping(delta: float) -> void:
	# GRIPPING: Hands grip fence top, body pulls up, legs start lifting early
	state_progress += delta / gripping_duration

	var t = clampf(state_progress, 0.0, 1.0)
	var ease_t = _ease_in_out(t)

	# Pull body up modestly - roll handles getting over, not height
	var grip_y = lerpf(start_position.y, fence_top_y - 0.65, ease_t)
	var grip_forward = lerpf(0.0, 0.35, ease_t)
	player.global_position = Vector3(
		fence_center.x - fence_forward.x * (0.7 - grip_forward),
		grip_y,
		fence_center.z - fence_forward.z * (0.7 - grip_forward)
	)
	player.velocity = Vector3.ZERO

	# Forward lean: upper body starts tilting over the fence
	mantle_hip_tilt = lerpf(0.0, 0.3, ease_t)  # ~17 degrees forward lean
	# Begin slight roll as body prepares to swing legs over
	mantle_hip_roll = lerpf(0.0, 0.5, ease_t)  # ~29 degrees starting roll

	# Hands grip firmly on fence top
	var grip_left = Vector3(
		fence_center.x - fence_right.x * 0.25,
		fence_top_y + 0.05,
		fence_center.z - fence_right.z * 0.25
	)
	var grip_right_pos = Vector3(
		fence_center.x + fence_right.x * 0.25,
		fence_top_y + 0.05,
		fence_center.z + fence_right.z * 0.25
	)

	smooth_left_hand = smooth_left_hand.lerp(grip_left, 10.0 * delta)
	smooth_right_hand = smooth_right_hand.lerp(grip_right_pos, 10.0 * delta)

	# Legs start lifting EARLY - begin sideways arc during grip phase
	# In second half of grip, feet begin to rise and swing right
	var leg_early_t = clampf((t - 0.3) * 1.43, 0.0, 1.0)  # Starts at 30% of grip
	var foot_height = lerpf(start_position.y, fence_top_y - 0.2, leg_early_t)
	var foot_side = lerpf(0.0, 0.3, leg_early_t)  # Swing right

	smooth_right_foot = player.global_position + fence_right * (foot_side + 0.1) - fence_forward * 0.1
	smooth_right_foot.y = foot_height
	smooth_left_foot = player.global_position + fence_right * foot_side - fence_forward * 0.1
	smooth_left_foot.y = lerpf(start_position.y, fence_top_y - 0.3, leg_early_t)

	# Hip rises during pull up
	mantle_hip_offset = lerpf(0.05, 0.1, ease_t)

	# Knees start forward, shift right as legs begin lifting
	var knee_target = Vector3(0.3, 0.2, -0.5).lerp(Vector3(0.5, 0.3, 0.0), leg_early_t)
	if left_leg_ik:
		left_leg_ik.magnet = Vector3(0, 0.5, -0.5).lerp(knee_target, ease_t)
	if right_leg_ik:
		right_leg_ik.magnet = Vector3(0, 0.5, -0.5).lerp(knee_target, ease_t)

	if state_progress >= 1.0:
		current_state = MantleState.VAULTING
		state_progress = 0.0

func _process_vaulting(delta: float) -> void:
	# VAULTING: Side vault - body tilts forward over fence, legs swing sideways
	state_progress += delta / vaulting_duration

	var t = clampf(state_progress, 0.0, 1.0)
	var ease_t = _ease_in_out(t)

	# Forward tilt: peaks at mid-vault (~45 deg lean), then recovers
	var tilt_curve = sin(t * PI)  # Peaks at 0.5
	mantle_hip_tilt = 0.3 + tilt_curve * 0.5  # 0.3 from grip -> peaks at 0.8 rad (~46 deg)

	# Body moves forward over fence - start from where gripping ended (0.35m behind)
	var over_forward = lerpf(0.0, 1.55, ease_t)
	# Upper body dips slightly as legs go over
	var body_dip = sin(t * PI) * 0.15
	var body_y = lerpf(fence_top_y - 0.65, land_position.y + 0.2, ease_t) - body_dip
	player.global_position = Vector3(
		fence_center.x + fence_forward.x * (over_forward - 0.35),
		body_y,
		fence_center.z + fence_forward.z * (over_forward - 0.35)
	)
	player.velocity = Vector3.ZERO

	# Left hand anchors on fence top, right hand pushes off
	var anchor_left = Vector3(
		fence_center.x - fence_right.x * 0.25,
		fence_top_y + 0.05,
		fence_center.z - fence_right.z * 0.25
	)
	# Right hand pushes down on fence then releases
	var push_right = Vector3(
		fence_center.x + fence_right.x * 0.15,
		fence_top_y + 0.05,
		fence_center.z + fence_right.z * 0.15
	)
	var released_right = player.global_position + fence_forward * 0.3 + Vector3(0, 0.5, 0)

	if t < 0.4:
		# Both hands on fence, pushing body over
		smooth_left_hand = smooth_left_hand.lerp(anchor_left, 10.0 * delta)
		smooth_right_hand = smooth_right_hand.lerp(push_right, 10.0 * delta)
	elif t < 0.7:
		# Left anchors, right starts releasing
		smooth_left_hand = smooth_left_hand.lerp(anchor_left, 10.0 * delta)
		smooth_right_hand = smooth_right_hand.lerp(released_right, 8.0 * delta)
	else:
		# Both hands release as landing approaches
		var final_left = player.global_position - fence_right * 0.3 + Vector3(0, 0.5, 0)
		smooth_left_hand = smooth_left_hand.lerp(final_left, 6.0 * delta)
		smooth_right_hand = smooth_right_hand.lerp(released_right, 8.0 * delta)

	# SIDE VAULT: Legs are already partially lifted from grip phase
	# Now they arc over the fence top and come down on the other side
	# Legs started rising at grip phase 30%, so by vault start they're ~70% of the way up
	var leg_lead_t = clampf(t * 1.5 + 0.3, 0.0, 1.0)    # Right leg already ahead
	var leg_follow_t = clampf(t * 1.4 + 0.15, 0.0, 1.0)  # Left leg close behind

	# Sideways swing: peaks in first half then comes back as legs land
	var side_swing = sin(leg_lead_t * PI) * 0.55
	var side_swing_follow = sin(leg_follow_t * PI) * 0.45

	# Height: arc over fence top, then descend to landing
	var lead_arc = lerpf(fence_top_y + 0.2, land_position.y, clampf(leg_lead_t * 1.3 - 0.3, 0.0, 1.0))
	lead_arc += sin(leg_lead_t * PI) * 0.2  # Extra arc clearance
	var follow_arc = lerpf(fence_top_y + 0.15, land_position.y, clampf(leg_follow_t * 1.3 - 0.3, 0.0, 1.0))
	follow_arc += sin(leg_follow_t * PI) * 0.15

	# Forward progress: legs move from behind fence to in front
	var lead_fwd = lerpf(0.0, 1.0, leg_lead_t)
	var follow_fwd = lerpf(-0.1, 0.9, leg_follow_t)

	# Right foot (leads)
	smooth_right_foot = Vector3(
		fence_center.x + fence_right.x * side_swing + fence_forward.x * lead_fwd,
		maxf(lead_arc, land_position.y),
		fence_center.z + fence_right.z * side_swing + fence_forward.z * lead_fwd
	)

	# Left foot (follows)
	smooth_left_foot = Vector3(
		fence_center.x + fence_right.x * side_swing_follow + fence_forward.x * follow_fwd,
		maxf(follow_arc, land_position.y),
		fence_center.z + fence_right.z * side_swing_follow + fence_forward.z * follow_fwd
	)

	# Knees point right during swing, then forward as landing
	var knee_swing = sin(t * PI)
	if left_leg_ik:
		left_leg_ik.magnet = Vector3(0.4 * knee_swing, 0.3, 0.2 * (1.0 - knee_swing))
	if right_leg_ik:
		right_leg_ik.magnet = Vector3(0.5 * knee_swing, 0.3, 0.2 * (1.0 - knee_swing))

	# Hip lowers as upper body dips
	mantle_hip_offset = -body_dip * 0.5

	# Body roll: torso rolls sideways as legs swing over (like rolling over the fence)
	# Peaks at mid-vault, rolls toward the leg swing side (positive = right roll)
	# Continue from gripping roll (0.5) + sin arc, smooth transition
	mantle_hip_roll = 0.5 + sin(t * PI) * 0.8  # 0.5 → peaks at 1.3 rad (~75°) → back to 0.5

	if state_progress >= 1.0:
		current_state = MantleState.LANDING
		state_progress = 0.0

func _process_landing(delta: float) -> void:
	# LANDING: Body settles, rotation returns, IK fades, movement unlocked
	state_progress += delta / landing_duration

	var _t = clampf(state_progress, 0.0, 1.0)

	# Settle to landing position
	player.global_position = player.global_position.lerp(land_position, 6.0 * delta)
	player.velocity = Vector3.ZERO

	# Recover forward tilt and roll back to upright
	mantle_hip_tilt = lerpf(mantle_hip_tilt, 0.0, 8.0 * delta)
	mantle_hip_roll = lerpf(mantle_hip_roll, 0.0, 8.0 * delta)

	# Hands return to natural position
	var natural_left = player.global_position - fence_right * 0.3 + Vector3(0, 1.0, 0) + fence_forward * 0.3
	var natural_right = player.global_position + fence_right * 0.3 + Vector3(0, 1.0, 0) + fence_forward * 0.3
	smooth_left_hand = smooth_left_hand.lerp(natural_left, 6.0 * delta)
	smooth_right_hand = smooth_right_hand.lerp(natural_right, 6.0 * delta)

	# Feet settle to ground
	smooth_left_foot = smooth_left_foot.lerp(land_position - fence_right * 0.15, 8.0 * delta)
	smooth_right_foot = smooth_right_foot.lerp(land_position + fence_right * 0.15, 8.0 * delta)

	# Fade out hip offset
	mantle_hip_offset = lerpf(mantle_hip_offset, 0.0, 6.0 * delta)

	# Fade out arm IK
	if arms_ik_controller:
		if arms_ik_controller.get("left_ik"):
			arms_ik_controller.left_ik.interpolation = lerpf(arms_ik_controller.left_ik.interpolation, 0.0, 6.0 * delta)
		if arms_ik_controller.get("right_ik"):
			arms_ik_controller.right_ik.interpolation = lerpf(arms_ik_controller.right_ik.interpolation, 0.0, 6.0 * delta)

	# Reset knee magnets
	if left_leg_ik:
		left_leg_ik.magnet = left_leg_ik.magnet.lerp(Vector3(0, 0, 1), 6.0 * delta)
	if right_leg_ik:
		right_leg_ik.magnet = right_leg_ik.magnet.lerp(Vector3(0, 0, 1), 6.0 * delta)

	if state_progress >= 1.0:
		_finish_mantle()

func _finish_mantle() -> void:
	current_state = MantleState.IDLE
	state_progress = 0.0
	target_fence = null
	mantle_hip_offset = 0.0
	mantle_hip_tilt = 0.0
	mantle_hip_roll = 0.0

	# Zero out all IK immediately for clean transition
	if left_leg_ik:
		left_leg_ik.interpolation = 0.0
	if right_leg_ik:
		right_leg_ik.interpolation = 0.0
	if arms_ik_controller:
		if arms_ik_controller.get("left_ik"):
			arms_ik_controller.left_ik.interpolation = 0.0
		if arms_ik_controller.get("right_ik"):
			arms_ik_controller.right_ik.interpolation = 0.0

	# Unlock player movement
	if player.has_method("set_climbing"):
		player.set_climbing(false)

	# Ensure player is on the landing side
	player.global_position = land_position
	player.velocity = Vector3.ZERO

	print("Mantle complete")

func _update_arm_ik() -> void:
	if not arms_ik_controller:
		return
	if not arms_ik_controller.get("ik_ready"):
		return

	# During landing, we fade out above instead
	if current_state == MantleState.LANDING:
		return

	if arms_ik_controller.get("left_target"):
		arms_ik_controller.left_target.global_position = smooth_left_hand
		# Hand orientation: grip the fence top
		var grip_dir = fence_forward
		var hand_basis = Basis.looking_at(grip_dir, Vector3.UP)
		arms_ik_controller.left_target.global_transform.basis = hand_basis

	if arms_ik_controller.get("right_target"):
		arms_ik_controller.right_target.global_position = smooth_right_hand
		var grip_dir = fence_forward
		var hand_basis = Basis.looking_at(grip_dir, Vector3.UP)
		arms_ik_controller.right_target.global_transform.basis = hand_basis

	if arms_ik_controller.get("left_ik"):
		arms_ik_controller.left_ik.interpolation = 1.0
	if arms_ik_controller.get("right_ik"):
		arms_ik_controller.right_ik.interpolation = 1.0

func is_mantling() -> bool:
	return current_state != MantleState.IDLE

func _ease_in_out(t: float) -> float:
	return t * t * (3.0 - 2.0 * t)

func _ease_out(t: float) -> float:
	return 1.0 - (1.0 - t) * (1.0 - t)
