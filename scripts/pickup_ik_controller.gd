extends Node3D
class_name PickupIKController

## Handles IK-based pickup animations with crouching and reaching

@export var reach_speed := 3.0
@export var crouch_speed := 4.0
@export var crouch_amount := 0.3  # How much to lower hips
@export var reach_distance := 0.8  # Max reach distance

signal pickup_started(pickup: WeaponPickup)
signal pickup_completed(pickup: WeaponPickup)

enum PickupState { IDLE, CROUCHING, REACHING, GRABBING, RETURNING, EQUIPPING }

var current_state := PickupState.IDLE
var target_pickup: WeaponPickup = null
var pickup_progress := 0.0

# References
var player: CharacterBody3D
var skeleton: Skeleton3D
var arms_ik_controller: Node  # ArmsIKController
var foot_ik_controller: Node  # FootIKController
var weapon_manager: WeaponManager

# IK targets
var reach_hand_target := Vector3.ZERO
var original_hand_pos := Vector3.ZERO

# Crouch state
var crouch_progress := 0.0
var hips_idx := -1
var original_hips_pose: Transform3D

# Smooth hand position
var smooth_hand_pos := Vector3.ZERO

var setup_complete := false

func _ready() -> void:
	await get_tree().create_timer(0.7).timeout
	_setup()

func _setup() -> void:
	player = _find_player()
	if not player:
		push_error("PickupIKController: No player found!")
		return

	skeleton = _find_skeleton(get_parent())
	arms_ik_controller = _find_arms_ik_controller()
	foot_ik_controller = _find_foot_ik_controller()
	weapon_manager = _find_weapon_manager()

	if skeleton:
		_find_hips_bone()

	setup_complete = true
	print("PickupIKController: Setup complete!")

func _find_player() -> CharacterBody3D:
	var current = get_parent()
	while current:
		if current is CharacterBody3D:
			return current
		current = current.get_parent()
	return null

func _find_skeleton(node: Node) -> Skeleton3D:
	if node is Skeleton3D:
		return node
	for child in node.get_children():
		var found = _find_skeleton(child)
		if found:
			return found
	return null

func _find_arms_ik_controller() -> Node:
	var parent = get_parent()
	for child in parent.get_children():
		if child.get_class() == "ArmsIKController" or child.name == "ArmsIKController" or (child.has_method("get") and child.get("ik_ready") != null):
			return child
	# Try class name check
	for child in parent.get_children():
		if "ArmsIK" in child.name:
			return child
	return null

func _find_foot_ik_controller() -> Node:
	var parent = get_parent()
	for child in parent.get_children():
		if "FootIK" in child.name:
			return child
	return null

func _find_weapon_manager() -> WeaponManager:
	var managers = get_tree().get_nodes_in_group("weapon_manager")
	if managers.size() > 0:
		return managers[0]
	# Search in player
	if player:
		for child in player.get_all_children() if player.has_method("get_all_children") else _get_all_children(player):
			if child is WeaponManager:
				return child
	return null

func _get_all_children(node: Node) -> Array:
	var children := []
	for child in node.get_children():
		children.append(child)
		children.append_array(_get_all_children(child))
	return children

func _find_hips_bone() -> void:
	for i in skeleton.get_bone_count():
		var bone_name = skeleton.get_bone_name(i).to_lower()
		if "hips" in bone_name or "pelvis" in bone_name:
			hips_idx = i
			original_hips_pose = skeleton.get_bone_pose(i)
			break

func _physics_process(delta: float) -> void:
	if not setup_complete:
		return

	match current_state:
		PickupState.IDLE:
			pass  # Don't reset crouch here - let it stay where it is
		PickupState.CROUCHING:
			_process_crouching(delta)
		PickupState.REACHING:
			_process_reaching(delta)
			_apply_crouch(crouch_progress)  # Maintain crouch
		PickupState.GRABBING:
			_process_grabbing(delta)
			_apply_crouch(crouch_progress)  # Maintain crouch
		PickupState.RETURNING:
			_process_returning(delta)
		PickupState.EQUIPPING:
			_process_equipping(delta)

func start_pickup(pickup: WeaponPickup) -> void:
	if current_state != PickupState.IDLE:
		return

	target_pickup = pickup
	pickup_progress = 0.0
	crouch_progress = 0.0

	# Store original hand position
	if arms_ik_controller and arms_ik_controller.get("right_target"):
		original_hand_pos = arms_ik_controller.right_target.global_position
	else:
		original_hand_pos = player.global_position + Vector3(0.3, 0.8, -0.3)

	smooth_hand_pos = original_hand_pos
	reach_hand_target = pickup.global_position

	current_state = PickupState.CROUCHING
	pickup_started.emit(pickup)
	print("Starting pickup animation")

## Find nearest weapon pickup within range
func find_nearest_pickup(max_range: float = 2.0) -> WeaponPickup:
	if not player:
		return null

	var pickups = get_tree().get_nodes_in_group("weapon_pickup")
	# Also search by class
	if pickups.size() == 0:
		for node in get_tree().get_nodes_in_group(""):
			if node is WeaponPickup:
				pickups.append(node)

	# Search all nodes if no groups found
	if pickups.size() == 0:
		pickups = _find_all_pickups(get_tree().root)

	var nearest: WeaponPickup = null
	var nearest_dist := max_range

	for pickup in pickups:
		if not pickup is WeaponPickup:
			continue
		var dist = player.global_position.distance_to(pickup.global_position)
		if dist < nearest_dist:
			nearest_dist = dist
			nearest = pickup

	return nearest

func _find_all_pickups(node: Node) -> Array:
	var result := []
	if node is WeaponPickup:
		result.append(node)
	for child in node.get_children():
		result.append_array(_find_all_pickups(child))
	return result

## Try to start pickup of nearest weapon in range
func try_pickup_nearest(max_range: float = 2.0) -> bool:
	var pickup = find_nearest_pickup(max_range)
	if pickup:
		start_pickup(pickup)
		return true
	return false

func _process_crouching(delta: float) -> void:
	crouch_progress += crouch_speed * delta

	# Apply crouch to hips
	_apply_crouch(crouch_progress)

	if crouch_progress >= 1.0:
		crouch_progress = 1.0
		current_state = PickupState.REACHING
		pickup_progress = 0.0

func _process_reaching(delta: float) -> void:
	pickup_progress += reach_speed * delta

	# Move hand toward pickup
	var target_pos = reach_hand_target
	smooth_hand_pos = smooth_hand_pos.lerp(target_pos, reach_speed * delta)

	# Override arm IK target
	_set_right_hand_target(smooth_hand_pos)

	if pickup_progress >= 1.0:
		current_state = PickupState.GRABBING
		pickup_progress = 0.0

func _process_grabbing(delta: float) -> void:
	pickup_progress += reach_speed * 2.0 * delta

	# Brief pause at grab point
	_set_right_hand_target(reach_hand_target)

	if pickup_progress >= 0.3:
		current_state = PickupState.RETURNING
		pickup_progress = 0.0

func _process_returning(delta: float) -> void:
	pickup_progress += reach_speed * delta

	# Get player's forward direction (negative Z in player space)
	var player_forward = -player.global_transform.basis.z
	var player_right = player.global_transform.basis.x

	# Return position: in front of player, adjusted for crouch
	# Height lowered during crouch to keep weapon visible and not through body
	var crouch_height_offset = crouch_progress * crouch_amount
	var return_height = 1.0 - crouch_height_offset  # Lower when crouched
	var return_pos = player.global_position + player_forward * 0.5 + player_right * 0.2 + Vector3(0, return_height, 0)

	smooth_hand_pos = smooth_hand_pos.lerp(return_pos, reach_speed * delta)
	_set_right_hand_target(smooth_hand_pos)

	# Stay crouched while returning - don't start rising yet
	_apply_crouch(crouch_progress)

	if pickup_progress >= 1.0:
		current_state = PickupState.EQUIPPING
		pickup_progress = 0.0

func _process_equipping(delta: float) -> void:
	pickup_progress += reach_speed * 1.2 * delta

	# Get player directions for proper positioning
	var player_forward = -player.global_transform.basis.z
	var player_right = player.global_transform.basis.x

	# Smoothly uncrouch based on pickup_progress (0 to 1)
	var uncrouch_amount = clampf(pickup_progress * 1.5, 0.0, 1.0)
	crouch_progress = 1.0 - uncrouch_amount
	_apply_crouch(crouch_progress)

	# Move hand toward final weapon hold position as we stand up
	var crouch_height_offset = crouch_progress * crouch_amount
	var equip_height = 1.2 - crouch_height_offset
	var equip_pos = player.global_position + player_forward * 0.4 + player_right * 0.15 + Vector3(0, equip_height, 0)
	smooth_hand_pos = smooth_hand_pos.lerp(equip_pos, reach_speed * 1.5 * delta)
	_set_right_hand_target(smooth_hand_pos)

	if pickup_progress >= 0.7:
		# Actually equip the weapon when mostly standing
		if target_pickup and is_instance_valid(target_pickup):
			if weapon_manager:
				weapon_manager.pickup_weapon(target_pickup)
			else:
				# Fallback: find weapon manager on player
				var wm = _find_weapon_manager_on_player()
				if wm:
					wm.pickup_weapon(target_pickup)
				else:
					target_pickup.queue_free()

			pickup_completed.emit(target_pickup)
			target_pickup = null

		# Finish standing up
		crouch_progress = 0.0
		_apply_crouch(0.0)
		current_state = PickupState.IDLE
		print("Pickup animation complete")

func _find_weapon_manager_on_player() -> WeaponManager:
	if not player:
		return null
	for child in _get_all_children(player):
		if child is WeaponManager:
			return child
	return null

func _apply_crouch(amount: float) -> void:
	if hips_idx < 0 or not skeleton:
		return

	var crouch_offset = -crouch_amount * amount
	var hip_pose = original_hips_pose
	hip_pose.origin.y += crouch_offset

	# Slight forward lean when crouching
	hip_pose.basis = hip_pose.basis.rotated(Vector3.RIGHT, amount * 0.1)

	skeleton.set_bone_pose(hips_idx, hip_pose)

func _reset_crouch(delta: float) -> void:
	if hips_idx < 0 or not skeleton:
		return

	if crouch_progress > 0.01:
		crouch_progress = lerpf(crouch_progress, 0.0, crouch_speed * delta)
		_apply_crouch(crouch_progress)

func _set_right_hand_target(pos: Vector3) -> void:
	if not arms_ik_controller:
		return

	if arms_ik_controller.get("right_target"):
		arms_ik_controller.right_target.global_position = pos

		# Rotate hand to grab
		var to_pickup = (reach_hand_target - player.global_position).normalized()
		var grab_basis = Basis.looking_at(to_pickup, Vector3.UP)
		arms_ik_controller.right_target.global_transform.basis = grab_basis

	if arms_ik_controller.get("right_ik"):
		arms_ik_controller.right_ik.interpolation = 1.0

func is_picking_up() -> bool:
	return current_state != PickupState.IDLE

func cancel_pickup() -> void:
	current_state = PickupState.IDLE
	target_pickup = null
	pickup_progress = 0.0
