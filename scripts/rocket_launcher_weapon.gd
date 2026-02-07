extends Weapon
class_name RocketLauncherWeapon

const ROCKET_SCENE = preload("res://scenes/rocket_projectile.tscn")

func _fire_bullet() -> void:
	# Override to fire rocket projectile instead of hitscan
	var camera := get_viewport().get_camera_3d()
	if not camera:
		return

	# Get aim direction from camera center
	var cam_pos = camera.global_position
	var cam_forward = -camera.global_basis.z
	var aim_target = cam_pos + cam_forward * 100.0

	# Direction from muzzle to aim target
	var spawn_pos = muzzle.global_position
	var direction = (aim_target - spawn_pos).normalized()

	var rocket = ROCKET_SCENE.instantiate()
	rocket.direction = direction
	rocket.damage = weapon_resource.damage

	# Add to scene and position
	get_tree().root.add_child(rocket)
	rocket.global_position = spawn_pos

	# Orient rocket toward target
	rocket.look_at(spawn_pos + direction, Vector3.UP)

	# Play louder launch sound
	_play_launch_sound()

func _play_launch_sound() -> void:
	if audio_player:
		var sample_rate := 22050
		var duration := 0.4
		var num_samples := int(sample_rate * duration)

		var audio := AudioStreamWAV.new()
		audio.format = AudioStreamWAV.FORMAT_16_BITS
		audio.mix_rate = sample_rate
		audio.stereo = false

		var data := PackedByteArray()
		data.resize(num_samples * 2)

		for i in range(num_samples):
			var t := float(i) / sample_rate

			# Whoosh sound
			var whoosh = sin(t * 200.0 * TAU) * exp(-t * 8.0)

			# Low rumble
			var rumble = sin(t * 60.0 * TAU) * exp(-t * 5.0) * 0.5

			# Hiss
			var hiss = randf_range(-1.0, 1.0) * exp(-t * 10.0) * 0.3

			var sample: float = clamp((whoosh + rumble + hiss) * 0.8, -1.0, 1.0)

			var sample_int := int(sample * 32767)
			data[i * 2] = sample_int & 0xFF
			data[i * 2 + 1] = (sample_int >> 8) & 0xFF

		audio.data = data
		audio_player.stream = audio
		audio_player.volume_db = 6.0
		audio_player.play()

# Override the regular shoot sound since we use launch sound
func _play_shoot_sound() -> void:
	pass  # Handled by _play_launch_sound in _fire_bullet
