class_name PDController

## PD (Proportional-Derivative) torque controller for active ragdoll.
## Computes torque impulse to drive a bone toward a target rotation.

const MAX_TORQUE := 50.0

static func compute_torque(
	current_rot: Quaternion,
	target_rot: Quaternion,
	angular_velocity: Vector3,
	kp: float,
	kd: float,
	delta: float
) -> Vector3:
	# Guard against degenerate quaternions (NaN from corrupted physics state)
	if not _is_valid_quat(current_rot) or not _is_valid_quat(target_rot):
		return Vector3.ZERO
	if not _is_valid_vec(angular_velocity):
		return Vector3.ZERO

	var rot_diff = target_rot * current_rot.inverse()
	if rot_diff.w < 0:
		rot_diff = -rot_diff

	var angle = 2.0 * acos(clampf(rot_diff.w, -1.0, 1.0))
	if not is_finite(angle) or angle < 0.001:
		var d = -kd * angular_velocity * delta
		return d if _is_valid_vec(d) else Vector3.ZERO

	var axis = Vector3(rot_diff.x, rot_diff.y, rot_diff.z)
	var axis_len_sq = axis.length_squared()
	if not is_finite(axis_len_sq) or axis_len_sq < 0.0001:
		var d = -kd * angular_velocity * delta
		return d if _is_valid_vec(d) else Vector3.ZERO

	axis = axis.normalized()

	# P term: proportional to rotation error
	var p_torque = axis * angle * kp
	# D term: damps angular velocity
	var d_torque = -kd * angular_velocity

	var torque = (p_torque + d_torque) * delta
	if not _is_valid_vec(torque):
		return Vector3.ZERO

	var magnitude = torque.length()
	if magnitude > MAX_TORQUE:
		torque = torque / magnitude * MAX_TORQUE

	return torque

static func _is_valid_vec(v: Vector3) -> bool:
	return is_finite(v.x) and is_finite(v.y) and is_finite(v.z)

static func _is_valid_quat(q: Quaternion) -> bool:
	return is_finite(q.x) and is_finite(q.y) and is_finite(q.z) and is_finite(q.w) and q.length_squared() > 0.0001
