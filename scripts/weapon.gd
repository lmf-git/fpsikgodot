extends Node3D
class_name Weapon

@export var weapon_resource: WeaponResource

@onready var left_grip: Node3D = $LeftGrip
@onready var right_grip: Node3D = $RightGrip
@onready var muzzle: Node3D = $Muzzle
@onready var muzzle_flash: GPUParticles3D = $Muzzle/MuzzleFlash

var can_shoot := true
var current_ammo: int
var is_reloading := false

var recoil_offset := Vector3.ZERO
var recoil_rotation := Vector3.ZERO

const RECOIL_RECOVERY_SPEED := 12.0

# Spread accumulation
var current_spread := 0.0
const SPREAD_RECOVERY_SPEED := 5.0

# Audio
var audio_player: AudioStreamPlayer3D

func _ready() -> void:
	_init_ammo()
	_setup_audio()

func _init_ammo() -> void:
	if weapon_resource:
		current_ammo = weapon_resource.magazine_size

func _setup_audio() -> void:
	audio_player = AudioStreamPlayer3D.new()
	audio_player.max_distance = 50.0
	audio_player.unit_size = 5.0
	add_child(audio_player)

var base_position := Vector3.ZERO
var base_rotation := Vector3.ZERO

func _process(delta: float) -> void:
	recoil_offset = recoil_offset.lerp(Vector3.ZERO, RECOIL_RECOVERY_SPEED * delta)
	recoil_rotation = recoil_rotation.lerp(Vector3.ZERO, RECOIL_RECOVERY_SPEED * delta)

	# Apply recoil as additive offset from base transform
	position = base_position + recoil_offset
	rotation = base_rotation + recoil_rotation

	# Recover spread
	current_spread = lerp(current_spread, 0.0, SPREAD_RECOVERY_SPEED * delta)

	# Auto fire for automatic weapons
	if weapon_resource and weapon_resource.automatic:
		if Input.is_action_pressed("shoot") and can_shoot and not is_reloading and current_ammo > 0:
			shoot()

func equip() -> void:
	can_shoot = true
	is_reloading = false
	current_spread = 0.0
	_init_ammo()

func shoot() -> void:
	if not can_shoot or is_reloading or current_ammo <= 0:
		return

	can_shoot = false
	current_ammo -= 1

	_apply_recoil()
	_add_spread()
	_fire_bullet()
	_play_shoot_sound()

	if muzzle_flash:
		muzzle_flash.restart()

	await get_tree().create_timer(weapon_resource.fire_rate).timeout
	can_shoot = true

	if current_ammo <= 0 and weapon_resource.auto_reload:
		reload()

func reload() -> void:
	if is_reloading or current_ammo >= weapon_resource.magazine_size:
		return

	is_reloading = true
	_play_reload_sound()
	await get_tree().create_timer(weapon_resource.reload_time).timeout
	current_ammo = weapon_resource.magazine_size
	is_reloading = false

func _apply_recoil() -> void:
	var kick_back := weapon_resource.recoil_kick_back
	var kick_up := weapon_resource.recoil_kick_up
	var kick_side := randf_range(-weapon_resource.recoil_kick_side, weapon_resource.recoil_kick_side)

	# Weapon visual recoil - muzzle rises (positive X in weapon's inverted space)
	recoil_offset = Vector3(0, 0, kick_back)
	recoil_rotation = Vector3(kick_up, kick_side, 0)

	# Add body aim recoil (positive = looking up due to inverted character)
	var player = get_tree().get_first_node_in_group("player")
	if player and player.has_method("get_body_pitch"):
		player.body_pitch += kick_up * 0.5

func _add_spread() -> void:
	current_spread += weapon_resource.spread_increase
	current_spread = min(current_spread, weapon_resource.max_spread)

func _fire_bullet() -> void:
	var camera := get_viewport().get_camera_3d()
	var space_state := get_world_3d().direct_space_state

	var from := camera.global_position

	# Apply spread
	var spread_angle = current_spread
	var spread_x = randf_range(-spread_angle, spread_angle)
	var spread_y = randf_range(-spread_angle, spread_angle)

	var direction: Vector3 = -camera.global_basis.z
	direction = direction.rotated(camera.global_basis.x, spread_y)
	direction = direction.rotated(camera.global_basis.y, spread_x)

	var to: Vector3 = from + direction * weapon_resource.weapon_range

	var query := PhysicsRayQueryParameters3D.create(from, to)
	query.collision_mask = 1  # World layer

	var result := space_state.intersect_ray(query)

	if result:
		_spawn_impact(result.position, result.normal)

		if result.collider.has_method("take_damage"):
			result.collider.take_damage(weapon_resource.damage)

		# Apply impulse to rigid bodies
		if result.collider is RigidBody3D:
			var impulse_strength = weapon_resource.damage * 0.15
			var impulse = direction * impulse_strength
			result.collider.apply_impulse(impulse, result.position - result.collider.global_position)

func _spawn_impact(pos: Vector3, normal: Vector3) -> void:
	var impact = preload("res://scenes/impact.tscn").instantiate()
	get_tree().root.add_child(impact)
	impact.global_position = pos
	var up = Vector3.UP if abs(normal.dot(Vector3.UP)) < 0.99 else Vector3.FORWARD
	impact.look_at(pos + normal, up)

func _play_shoot_sound() -> void:
	if audio_player:
		var sample_rate := 22050
		var duration := 0.15
		var num_samples := int(sample_rate * duration)

		var audio := AudioStreamWAV.new()
		audio.format = AudioStreamWAV.FORMAT_16_BITS
		audio.mix_rate = sample_rate
		audio.stereo = false

		var data := PackedByteArray()
		data.resize(num_samples * 2)

		for i in range(num_samples):
			var t := float(i) / sample_rate
			var envelope := exp(-t * 30.0)

			# Mix noise with low frequency punch
			var noise := randf_range(-1.0, 1.0)
			var punch := sin(t * 150.0 * TAU) * exp(-t * 50.0)
			var crack := sin(t * 800.0 * TAU) * exp(-t * 80.0) * 0.3

			var sample := (noise * 0.4 + punch * 0.8 + crack) * envelope
			sample = clamp(sample, -1.0, 1.0)

			var sample_int := int(sample * 32767)
			data[i * 2] = sample_int & 0xFF
			data[i * 2 + 1] = (sample_int >> 8) & 0xFF

		audio.data = data
		audio_player.stream = audio
		audio_player.volume_db = 3.0
		audio_player.play()

func _play_reload_sound() -> void:
	if audio_player:
		var sample_rate := 22050
		var duration := 0.3
		var num_samples := int(sample_rate * duration)

		var audio := AudioStreamWAV.new()
		audio.format = AudioStreamWAV.FORMAT_16_BITS
		audio.mix_rate = sample_rate
		audio.stereo = false

		var data := PackedByteArray()
		data.resize(num_samples * 2)

		for i in range(num_samples):
			var t := float(i) / sample_rate
			# Metallic click sounds
			var click1 := sin(t * 400.0 * TAU) * exp(-t * 20.0) if t < 0.1 else 0.0
			var click2 := sin((t - 0.15) * 600.0 * TAU) * exp(-(t - 0.15) * 25.0) if t > 0.15 else 0.0

			var sample := (click1 + click2) * 0.5
			sample = clamp(sample, -1.0, 1.0)

			var sample_int := int(sample * 32767)
			data[i * 2] = sample_int & 0xFF
			data[i * 2 + 1] = (sample_int >> 8) & 0xFF

		audio.data = data
		audio_player.stream = audio
		audio_player.volume_db = -3.0
		audio_player.play()
