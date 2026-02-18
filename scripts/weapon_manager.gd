extends Node3D
class_name WeaponManager

signal weapon_equipped(weapon: Weapon)
signal weapon_dropped()

@export var drop_force := 5.0

var current_weapon: Weapon = null
var is_aiming := false

@onready var weapon_holder: Node3D = $WeaponHolder
@onready var hip_position: Node3D = $HipPosition
@onready var ads_position: Node3D = $ADSPosition
@onready var left_hand_target: Node3D = $LeftHandTarget
@onready var right_hand_target: Node3D = $RightHandTarget

var aim_lerp := 0.0
const AIM_SPEED := 10.0

# Weapon sway
var sway_offset := Vector3.ZERO
var sway_rotation := Vector3.ZERO
var target_sway_offset := Vector3.ZERO
var target_sway_rotation := Vector3.ZERO
var last_mouse_delta := Vector2.ZERO

const SWAY_AMOUNT := 0.004
const SWAY_MAX_OFFSET := 0.05
const SWAY_MAX_ROTATION := 0.08
const SWAY_SMOOTH := 6.0
const SWAY_RETURN := 4.0

# Idle sway (gentle movement when holding weapon)
var idle_time := 0.0
const IDLE_SWAY_SPEED := 1.5
const IDLE_SWAY_AMOUNT := 0.003

# Movement bob
var bob_time := 0.0
var bob_offset := Vector3.ZERO
const BOB_SPEED := 12.0
const BOB_AMOUNT := 0.012

func _ready() -> void:
	pass

func _input(event: InputEvent) -> void:
	if event is InputEventMouseMotion:
		last_mouse_delta = event.relative

func _process(delta: float) -> void:
	is_aiming = Input.is_action_pressed("aim") and current_weapon != null

	var target_aim := 1.0 if is_aiming else 0.0
	aim_lerp = lerp(aim_lerp, target_aim, AIM_SPEED * delta)

	# Calculate sway from mouse movement
	target_sway_offset.x = clamp(-last_mouse_delta.x * SWAY_AMOUNT, -SWAY_MAX_OFFSET, SWAY_MAX_OFFSET)
	target_sway_offset.y = clamp(-last_mouse_delta.y * SWAY_AMOUNT, -SWAY_MAX_OFFSET, SWAY_MAX_OFFSET)
	target_sway_rotation.y = clamp(-last_mouse_delta.x * SWAY_AMOUNT * 2.0, -SWAY_MAX_ROTATION, SWAY_MAX_ROTATION)
	target_sway_rotation.x = clamp(last_mouse_delta.y * SWAY_AMOUNT * 2.0, -SWAY_MAX_ROTATION, SWAY_MAX_ROTATION)

	# Reduce sway when aiming
	var sway_mult = 1.0 - aim_lerp * 0.7

	# Smooth sway
	sway_offset = sway_offset.lerp(target_sway_offset * sway_mult, SWAY_SMOOTH * delta)
	sway_rotation = sway_rotation.lerp(target_sway_rotation * sway_mult, SWAY_SMOOTH * delta)

	# Return sway to zero
	target_sway_offset = target_sway_offset.lerp(Vector3.ZERO, SWAY_RETURN * delta)
	target_sway_rotation = target_sway_rotation.lerp(Vector3.ZERO, SWAY_RETURN * delta)

	# Movement bob
	var player = get_tree().get_first_node_in_group("player")
	if player and player is CharacterBody3D:
		var vel = player.velocity
		var speed = Vector2(vel.x, vel.z).length()
		if speed > 0.5 and (player.is_grounded() if player.has_method("is_grounded") else player.is_on_floor()):
			bob_time += delta * BOB_SPEED
			var bob_mult = 1.0 - aim_lerp * 0.5
			bob_offset.x = sin(bob_time) * BOB_AMOUNT * bob_mult
			bob_offset.y = abs(cos(bob_time)) * BOB_AMOUNT * bob_mult
		else:
			bob_offset = bob_offset.lerp(Vector3.ZERO, 5.0 * delta)

	last_mouse_delta = Vector2.ZERO

	# Idle sway (gentle breathing motion)
	idle_time += delta * IDLE_SWAY_SPEED
	var idle_sway := Vector3.ZERO
	var idle_sway_mult = 1.0 - aim_lerp * 0.8
	idle_sway.x = sin(idle_time * 1.1) * IDLE_SWAY_AMOUNT * idle_sway_mult
	idle_sway.y = sin(idle_time * 0.9) * IDLE_SWAY_AMOUNT * 0.7 * idle_sway_mult

	if current_weapon:
		# Weapon stays relative to body - use hip and ADS positions as defined
		# This keeps the weapon where arms can naturally reach
		var base_transform = hip_position.global_transform.interpolate_with(
			ads_position.global_transform, aim_lerp
		)

		# Apply base transform
		weapon_holder.global_transform = base_transform

		# Apply sway, bob, and idle sway in local space (reduced when aiming)
		var total_offset = sway_offset + bob_offset + idle_sway
		weapon_holder.translate_object_local(total_offset)
		weapon_holder.rotate_object_local(Vector3.RIGHT, sway_rotation.x)
		weapon_holder.rotate_object_local(Vector3.UP, sway_rotation.y)

		_update_hand_targets()

func _unhandled_input(event: InputEvent) -> void:
	if current_weapon == null:
		return

	if event.is_action_pressed("shoot"):
		current_weapon.shoot()

	if InputMap.has_action("reload") and event.is_action_pressed("reload"):
		current_weapon.reload()

func has_weapon() -> bool:
	return current_weapon != null

func pickup_weapon(pickup: WeaponPickup) -> void:
	if current_weapon:
		drop_weapon()

	var weapon_resource = pickup.weapon_resource
	var weapon_scene = weapon_resource.weapon_scene
	pickup.queue_free()

	current_weapon = weapon_scene.instantiate()
	current_weapon.weapon_resource = weapon_resource
	weapon_holder.add_child(current_weapon)
	current_weapon.transform = Transform3D.IDENTITY
	current_weapon.equip()

	_update_hand_targets()
	weapon_equipped.emit(current_weapon)

func drop_weapon() -> void:
	if current_weapon == null:
		return

	var weapon_data = current_weapon.weapon_resource
	var drop_pos = weapon_holder.global_position + get_viewport().get_camera_3d().global_basis.z * -1.0

	current_weapon.queue_free()
	current_weapon = null

	var pickup = preload("res://weapons/weapon_pickup.tscn").instantiate()
	get_tree().root.add_child(pickup)
	pickup.global_position = drop_pos
	pickup.setup(weapon_data)

	var direction = -get_viewport().get_camera_3d().global_basis.z
	pickup.apply_impulse(direction * drop_force)

	weapon_dropped.emit()

func _update_hand_targets() -> void:
	if current_weapon == null:
		return

	if current_weapon.left_grip:
		left_hand_target.global_transform = current_weapon.left_grip.global_transform
	if current_weapon.right_grip:
		right_hand_target.global_transform = current_weapon.right_grip.global_transform

func get_left_hand_target() -> Node3D:
	return left_hand_target

func get_right_hand_target() -> Node3D:
	return right_hand_target

func is_weapon_aiming() -> bool:
	return is_aiming
