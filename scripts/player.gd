extends CharacterBody3D
class_name Player

const SPEED := 5.0
const SPRINT_SPEED := 8.0
const JUMP_VELOCITY := 4.5
const MOUSE_SENSITIVITY := 0.002
const MAX_STEP_HEIGHT := 0.35  # Maximum height character can step up
const STEP_CLIMB_SPEED := 5.0  # Meters/second for smooth step climbing

# Body aim limits (where weapons point)
const BODY_PITCH_LIMIT_UP := deg_to_rad(60.0)
const BODY_PITCH_LIMIT_DOWN := deg_to_rad(-60.0)

# Head look limits relative to body
const HEAD_YAW_MAX := deg_to_rad(30.0)
const HEAD_PITCH_MAX := deg_to_rad(20.0)
const HEAD_RETURN_SPEED := 4.0

@onready var camera: Camera3D = $CameraPivot/Camera3D
@onready var camera_pivot: Node3D = $CameraPivot
@onready var body_aim_pivot: Node3D = $BodyAimPivot
@onready var arms_rig: Node3D = $CharacterArms
@onready var weapon_manager: WeaponManager = $BodyAimPivot/WeaponManager
@onready var interaction_ray: RayCast3D = $CameraPivot/Camera3D/InteractionRay
@onready var third_person_pivot: Node3D = $ThirdPersonPivot
@onready var third_person_camera: Camera3D = $ThirdPersonPivot/SpringArm3D/ThirdPersonCamera
@onready var full_body_model: Node3D = $FullBodyModel

var gravity: float = ProjectSettings.get_setting("physics/3d/default_gravity")
var is_third_person := false
var is_climbing := false
var is_ragdoll := false
var _step_climb_remaining := 0.0  # Pending step height to climb smoothly
var ragdoll_controller: RagdollController

# Separate body aim from head look
var body_pitch := 0.0
var head_yaw_offset := 0.0
var head_pitch_offset := 0.0

# Head bone tracking
var skeleton: Skeleton3D
var head_bone_idx := -1
const HEAD_BONE_NAMES := ["characters3d.com___Head", "Head", "head", "HEAD"]

func _ready() -> void:
	add_to_group("player")
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
	if third_person_camera:
		third_person_camera.current = false
	# Same character for both views — always show full body, hide arms rig
	if full_body_model:
		full_body_model.visible = true
	if arms_rig:
		arms_rig.visible = false
	_find_head_bone()
	_setup_ragdoll()

func _setup_ragdoll() -> void:
	if full_body_model:
		ragdoll_controller = RagdollController.new()
		ragdoll_controller.name = "RagdollController"
		full_body_model.add_child(ragdoll_controller)

func _find_head_bone() -> void:
	# Camera uses fixed position from scene (CameraPivot at y=1.7)
	# Don't track head bone — FullBodyModel's UpperBodyFollow applies head yaw
	# which conflicts with camera control, and the 180° rotation inverts offsets
	skeleton = null
	head_bone_idx = -1

func _find_skeleton(node: Node) -> Skeleton3D:
	if node is Skeleton3D:
		return node
	for child in node.get_children():
		var found = _find_skeleton(child)
		if found:
			return found
	return null

func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseMotion and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		var mouse_x = -event.relative.x * MOUSE_SENSITIVITY
		var mouse_y = -event.relative.y * MOUSE_SENSITIVITY

		if is_third_person:
			# Third person: orbit camera around player, don't rotate player body
			if third_person_pivot:
				third_person_pivot.rotate_y(mouse_x)
		else:
			# First person: rotate player body
			rotate_y(mouse_x)

		# Pitch: shared between both modes
		body_pitch += mouse_y
		body_pitch = clamp(body_pitch, BODY_PITCH_LIMIT_DOWN, BODY_PITCH_LIMIT_UP)

		# Head can look slightly beyond body limits (first person only)
		if not is_third_person:
			var desired_pitch = body_pitch + mouse_y
			if desired_pitch > BODY_PITCH_LIMIT_UP:
				head_pitch_offset = clamp(desired_pitch - BODY_PITCH_LIMIT_UP, 0, HEAD_PITCH_MAX)
			elif desired_pitch < BODY_PITCH_LIMIT_DOWN:
				head_pitch_offset = clamp(desired_pitch - BODY_PITCH_LIMIT_DOWN, -HEAD_PITCH_MAX, 0)

		if third_person_pivot:
			third_person_pivot.rotation.x = body_pitch

	if event.is_action_pressed("ui_cancel"):
		if Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
			Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
		else:
			Input.mouse_mode = Input.MOUSE_MODE_CAPTURED

	if event.is_action_pressed("interact"):
		_handle_interact()

	if event.is_action_pressed("toggle_camera"):
		_toggle_camera()

	if event.is_action_pressed("ragdoll"):
		_toggle_ragdoll()

func _process(delta: float) -> void:
	# Head offset gradually returns to center
	head_pitch_offset = lerp(head_pitch_offset, 0.0, HEAD_RETURN_SPEED * delta)
	head_yaw_offset = lerp(head_yaw_offset, 0.0, HEAD_RETURN_SPEED * delta)

	# Update body aim pivot (where weapon points)
	if body_aim_pivot:
		body_aim_pivot.rotation.x = body_pitch

	# Update camera to follow head bone position
	if camera_pivot and skeleton and head_bone_idx != -1:
		var head_global = skeleton.global_transform * skeleton.get_bone_global_pose(head_bone_idx)
		# Position camera at head bone, offset slightly forward
		camera_pivot.global_position = head_global.origin + head_global.basis.z * -0.1
		# Apply pitch rotation (head bone handles other rotations)
		camera_pivot.rotation.x = body_pitch + head_pitch_offset
		camera_pivot.rotation.y = head_yaw_offset
	elif camera_pivot:
		camera_pivot.rotation.x = body_pitch + head_pitch_offset
		camera_pivot.rotation.y = head_yaw_offset

func _physics_process(delta: float) -> void:
	# Skip normal movement while climbing or ragdolled
	if is_climbing or is_ragdoll:
		return

	# Smooth step climbing: direct Y modification (safe for horizontal step surfaces)
	if _step_climb_remaining > 0.01:
		var climb_this_frame = minf(STEP_CLIMB_SPEED * delta, _step_climb_remaining)
		global_position.y += climb_this_frame
		_step_climb_remaining -= climb_this_frame
		if _step_climb_remaining <= 0.0:
			_step_climb_remaining = 0.0
			velocity.y = 0.0  # Ensure no residual vertical velocity
	elif not is_on_floor():
		velocity.y -= gravity * delta

	if Input.is_action_just_pressed("jump") and is_on_floor():
		velocity.y = JUMP_VELOCITY

	var input_dir := Input.get_vector("move_left", "move_right", "move_forward", "move_back")
	var direction: Vector3

	if is_third_person and third_person_pivot:
		# Third person: movement relative to camera direction
		var cam_yaw = third_person_pivot.global_rotation.y
		direction = (Basis(Vector3.UP, cam_yaw) * Vector3(input_dir.x, 0, input_dir.y)).normalized()
		# Rotate player body to face movement direction
		if direction.length() > 0.1:
			var target_yaw = atan2(direction.x, direction.z)
			var old_yaw = rotation.y
			rotation.y = lerp_angle(rotation.y, target_yaw, 10.0 * delta)
			# Counter-rotate pivot so camera stays stable
			if third_person_pivot:
				third_person_pivot.rotation.y -= rotation.y - old_yaw
	else:
		# First person: movement relative to player facing
		direction = (transform.basis * Vector3(input_dir.x, 0, input_dir.y)).normalized()

	var current_speed := SPEED

	if direction:
		velocity.x = direction.x * current_speed
		velocity.z = direction.z * current_speed
	else:
		velocity.x = move_toward(velocity.x, 0, current_speed)
		velocity.z = move_toward(velocity.z, 0, current_speed)

	# Step climbing: detect steps while on floor or during active climb
	if (is_on_floor() or _step_climb_remaining > 0.01) and direction.length() > 0.1:
		_handle_step_climbing(direction)

	move_and_slide()

func _handle_step_climbing(direction: Vector3) -> void:
	var space_state = get_world_3d().direct_space_state

	# Cast forward from foot level to detect obstacle
	var foot_pos = global_position + Vector3(0, 0.1, 0)
	var forward_check = direction.normalized() * 0.5

	var foot_query = PhysicsRayQueryParameters3D.create(
		foot_pos,
		foot_pos + forward_check,
		collision_mask
	)
	foot_query.exclude = [self]

	var foot_result = space_state.intersect_ray(foot_query)

	if foot_result.is_empty():
		return  # No obstacle ahead

	# There's something at foot level - check if we can step over it
	var step_pos = global_position + Vector3(0, MAX_STEP_HEIGHT + 0.1, 0)

	var step_query = PhysicsRayQueryParameters3D.create(
		step_pos,
		step_pos + forward_check,
		collision_mask
	)
	step_query.exclude = [self]

	var step_result = space_state.intersect_ray(step_query)

	if not step_result.is_empty():
		return  # Obstacle too tall to step over

	# Check there's ground to step onto
	var above_obstacle = foot_result.position + Vector3(0, MAX_STEP_HEIGHT + 0.1, 0)

	var ground_query = PhysicsRayQueryParameters3D.create(
		above_obstacle,
		above_obstacle + Vector3(0, -MAX_STEP_HEIGHT - 0.2, 0),
		collision_mask
	)
	ground_query.exclude = [self]

	var ground_result = space_state.intersect_ray(ground_query)

	if ground_result.is_empty():
		return  # No ground to step onto

	# Calculate step height needed
	var step_height = ground_result.position.y - global_position.y

	if step_height > 0.02 and step_height <= MAX_STEP_HEIGHT:
		# Queue smooth step climb instead of instant snap
		_step_climb_remaining = maxf(_step_climb_remaining, step_height)

func set_climbing(climbing: bool) -> void:
	is_climbing = climbing

func _handle_interact() -> void:
	# Check for mantling first (highest priority when near a fence)
	var mantle = _find_mantle_controller()
	if mantle and mantle.has_method("is_mantling") and not mantle.is_mantling():
		if mantle.has_method("_try_mantle") and mantle._try_mantle():
			return  # Started mantle

	if weapon_manager.has_weapon():
		weapon_manager.drop_weapon()
	else:
		# Try to use pickup IK controller for animated pickup (works in both views)
		var pickup_controller = _find_pickup_controller()
		if pickup_controller and pickup_controller.has_method("try_pickup_nearest"):
			if not pickup_controller.is_picking_up():
				if pickup_controller.try_pickup_nearest(2.5):
					return  # Started animated pickup

		# Fallback: check interaction ray (first person only)
		if interaction_ray and interaction_ray.is_colliding():
			var collider = interaction_ray.get_collider()
			if collider is WeaponPickup:
				weapon_manager.pickup_weapon(collider)
				return

		# Fallback: search for nearby pickups manually
		var nearest = _find_nearest_pickup(2.5)
		if nearest:
			weapon_manager.pickup_weapon(nearest)

func _find_nearest_pickup(max_range: float) -> WeaponPickup:
	var nearest: WeaponPickup = null
	var nearest_dist := max_range

	# Search all WeaponPickup nodes
	for node in get_tree().get_nodes_in_group("weapon_pickup"):
		if node is WeaponPickup:
			var dist = global_position.distance_to(node.global_position)
			if dist < nearest_dist:
				nearest_dist = dist
				nearest = node

	# Also search by class if not in group
	if nearest == null:
		for node in _find_all_nodes_of_type(get_tree().root, "WeaponPickup"):
			if node is WeaponPickup:
				var dist = global_position.distance_to(node.global_position)
				if dist < nearest_dist:
					nearest_dist = dist
					nearest = node

	return nearest

func _find_all_nodes_of_type(node: Node, type_name: String) -> Array:
	var result := []
	if node.get_class() == type_name or (node is WeaponPickup):
		result.append(node)
	for child in node.get_children():
		result.append_array(_find_all_nodes_of_type(child, type_name))
	return result

func _find_mantle_controller() -> Node:
	# Search based on current view mode
	var search_parent = full_body_model if is_third_person else arms_rig
	if search_parent:
		for child in search_parent.get_children():
			if child is MantleController:
				return child
	return null

func _find_pickup_controller() -> Node:
	# Search based on current view mode
	var search_parent = full_body_model if is_third_person else arms_rig

	if search_parent:
		for child in search_parent.get_children():
			if child.has_method("start_pickup") and child.has_method("try_pickup_nearest"):
				return child
			for subchild in child.get_children():
				if subchild.has_method("start_pickup") and subchild.has_method("try_pickup_nearest"):
					return subchild

	# Fallback: search both
	if arms_rig:
		for child in arms_rig.get_children():
			if child.has_method("try_pickup_nearest"):
				return child
	if full_body_model:
		for child in full_body_model.get_children():
			if child.has_method("try_pickup_nearest"):
				return child

	return null

func _toggle_camera() -> void:
	is_third_person = not is_third_person
	if is_third_person:
		camera.current = false
		if third_person_camera:
			third_person_camera.current = true
	else:
		if third_person_camera:
			third_person_camera.current = false
		camera.current = true

func _toggle_ragdoll() -> void:
	if not ragdoll_controller:
		return

	is_ragdoll = not is_ragdoll

	if is_ragdoll:
		# Switch to third person to see the ragdoll
		if not is_third_person:
			_toggle_camera()
		velocity = Vector3.ZERO
		ragdoll_controller.go_limp()
	else:
		ragdoll_controller.recover()

func get_camera() -> Camera3D:
	if is_third_person and third_person_camera:
		return third_person_camera
	return camera

func get_body_pitch() -> float:
	return body_pitch
