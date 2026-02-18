extends Node3D
class_name RagdollController

## Active ragdoll system.
## Normal: Hips is kinematic anchor. Torso/head have cone joints + spring forces
##   that track animated pose. Collisions deflect, springs pull back.
## Limp (R key): All bones simulate, springs off, full ragdoll.

var skeleton: Skeleton3D
var player: CharacterBody3D
var simulator: PhysicalBoneSimulator3D
var is_limp := false
var collision_shape: CollisionShape3D
var sibling_controllers: Array[Node] = []
var upper_body_follow: UpperBodyFollow

const HIPS_BONE := "characters3d.com___Hips"

const TORSO_BONES := [
	"characters3d.com___Spine",
	"characters3d.com___Chest",
	"characters3d.com___Upper_Chest",
	"characters3d.com___Neck",
	"characters3d.com___Head",
]

const ARM_BONES := [
	"characters3d.com___L_Upper_Arm",
	"characters3d.com___R_Upper_Arm",
	"characters3d.com___L_Lower_Arm",
	"characters3d.com___R_Lower_Arm",
]

const LEG_BONES := [
	"characters3d.com___L_Upper_Leg",
	"characters3d.com___R_Upper_Leg",
	"characters3d.com___L_Lower_Leg",
	"characters3d.com___R_Lower_Leg",
]

# Spring parameters for normal (active) mode
# Proxy chain: target positions computed from kinematic hips + animated targets,
# applied to ALL simulated bones. Avoids cascading drift from physics-driven parents.
const POSITION_SPRING := 80.0

# Velocity matching: push all simulated bones to keep up with player movement.
# Without this, bones lag behind when the player accelerates.
const VELOCITY_MATCH := 25.0

var gravity: float = 0.0
var bone_idx_cache: Dictionary = {}
var simulated_bone_indices: Array[int] = []
var limp_bone_nodes: Array[PhysicalBone3D] = []
var arm_bone_nodes: Array[PhysicalBone3D] = []
var hips_pb: PhysicalBone3D
var arms_active := true

var arms_ik_controller: ArmsIKController
var ladder_controller: LadderClimbController
var saved_running_iks: Array[SkeletonIK3D] = []

func _ready() -> void:
	await get_tree().create_timer(0.7).timeout
	_setup()

func _setup() -> void:
	skeleton = _find_skeleton(get_parent())
	player = _find_player()
	if not skeleton:
		push_error("RagdollController: No skeleton found!")
		return
	if not player:
		push_error("RagdollController: No player found!")
		return

	gravity = ProjectSettings.get_setting("physics/3d/default_gravity")

	for child in get_parent().get_children():
		if child != self:
			if child is FootIKController or child is UpperBodyFollow or child is ArmsIKController or child.has_method("is_picking_up") or child is MantleController or child is LadderClimbController:
				sibling_controllers.append(child)
			if child is ArmsIKController:
				arms_ik_controller = child
			if child is LadderClimbController:
				ladder_controller = child
			if child is UpperBodyFollow:
				upper_body_follow = child

	collision_shape = player.get_node_or_null("CollisionShape3D")

	# Cache bone indices and tip offsets
	for bone_name in TORSO_BONES + ARM_BONES + LEG_BONES + [HIPS_BONE]:
		var idx = skeleton.find_bone(bone_name)
		if idx >= 0:
			bone_idx_cache[bone_name] = idx

	_create_simulator()
	_start_normal_simulation()
	print("RagdollController: Setup complete with ", simulator.get_child_count(), " physical bones")

func _create_simulator() -> void:
	simulator = PhysicalBoneSimulator3D.new()
	simulator.name = "RagdollSimulator"
	skeleton.add_child(simulator)

	# Hips = kinematic anchor (in simulator but NOT simulated in normal mode)
	var hips_idx = skeleton.find_bone(HIPS_BONE)
	if hips_idx >= 0:
		hips_pb = _make_physical_bone(HIPS_BONE, hips_idx)
		simulator.add_child(hips_pb)

	# Torso + head
	for bone_name in TORSO_BONES:
		var bone_idx = skeleton.find_bone(bone_name)
		if bone_idx < 0:
			continue
		var pb = _make_physical_bone(bone_name, bone_idx)
		simulator.add_child(pb)

	# Arm bones
	for bone_name in ARM_BONES:
		var bone_idx = skeleton.find_bone(bone_name)
		if bone_idx < 0:
			continue
		var pb = _make_physical_bone(bone_name, bone_idx)
		simulator.add_child(pb)
		arm_bone_nodes.append(pb)

func _start_normal_simulation() -> void:
	# Simulate torso + arms only. Hips stays kinematic (follows animation).
	var sim_bones: Array[StringName] = []
	for bn in TORSO_BONES:
		sim_bones.append(StringName(bn))
	if arms_active:
		for bn in ARM_BONES:
			sim_bones.append(StringName(bn))
	simulator.physical_bones_start_simulation(sim_bones)
	_rebuild_simulated_indices()

func _make_physical_bone(bone_name: String, bone_idx: int) -> PhysicalBone3D:
	var pb = PhysicalBone3D.new()
	pb.bone_name = bone_name
	pb.name = "PB_" + bone_name.get_slice("___", 1)

	pb.collision_layer = 4
	pb.collision_mask = 1
	pb.friction = 1.0
	pb.bounce = 0.0

	var lower = bone_name.to_lower()
	var bone_length = _get_bone_length(bone_idx)

	if "hips" in lower:
		pb.joint_type = PhysicalBone3D.JOINT_TYPE_NONE
		pb.mass = 10.0
		pb.angular_damp = 5.0
		pb.linear_damp = 2.0
	else:
		pb.joint_type = PhysicalBone3D.JOINT_TYPE_CONE
		var config = _get_joint_config(lower)
		pb.mass = config.mass
		pb.angular_damp = 30.0
		pb.linear_damp = 3.0
		pb.set("joint_constraint/swing_span", config.swing)
		pb.set("joint_constraint/twist_span", config.twist)
		pb.set("joint_constraint/relaxation", 0.5)

	# Center collision shape along bone length (prevents clipping at joint origin)
	var bone_dir := Vector3.UP  # Default along Y
	for child_idx in skeleton.get_bone_count():
		if skeleton.get_bone_parent(child_idx) == bone_idx:
			bone_dir = skeleton.get_bone_rest(child_idx).origin.normalized()
			break
	pb.body_offset = Transform3D(Basis.IDENTITY, bone_dir * bone_length * 0.4)

	var col = CollisionShape3D.new()
	if "head" in lower:
		var sphere = SphereShape3D.new()
		sphere.radius = 0.1
		col.shape = sphere
	else:
		var capsule = CapsuleShape3D.new()
		capsule.radius = _get_radius(lower)
		capsule.height = maxf(bone_length * 0.8, capsule.radius * 2.5)
		col.shape = capsule

	pb.add_child(col)
	return pb

func _get_joint_config(lower_name: String) -> Dictionary:
	if "spine" in lower_name:
		return {"mass": 3.0, "swing": 20.0, "twist": 15.0}
	elif "upper_chest" in lower_name:
		return {"mass": 3.0, "swing": 15.0, "twist": 10.0}
	elif "chest" in lower_name:
		return {"mass": 3.0, "swing": 15.0, "twist": 10.0}
	elif "neck" in lower_name:
		return {"mass": 2.0, "swing": 30.0, "twist": 25.0}
	elif "head" in lower_name:
		return {"mass": 2.0, "swing": 45.0, "twist": 30.0}
	elif "upper_arm" in lower_name:
		return {"mass": 1.5, "swing": 70.0, "twist": 45.0}
	elif "lower_arm" in lower_name:
		return {"mass": 1.0, "swing": 100.0, "twist": 10.0}
	elif "upper_leg" in lower_name:
		return {"mass": 5.0, "swing": 60.0, "twist": 30.0}
	elif "lower_leg" in lower_name:
		return {"mass": 3.0, "swing": 100.0, "twist": 10.0}
	return {"mass": 2.0, "swing": 30.0, "twist": 20.0}

func _rebuild_simulated_indices() -> void:
	simulated_bone_indices.clear()
	for i in simulator.get_child_count():
		var pb = simulator.get_child(i) as PhysicalBone3D
		if pb and pb.is_simulating_physics():
			var idx = skeleton.find_bone(pb.bone_name)
			if idx >= 0:
				simulated_bone_indices.append(idx)

func _process(_delta: float) -> void:
	if is_limp or not simulator:
		return

	var weapon_active = arms_ik_controller and arms_ik_controller.ik_ready and arms_ik_controller.weapon_manager and arms_ik_controller.weapon_manager.has_weapon()
	var climbing = ladder_controller and ladder_controller.is_on_ladder()
	var want_arms = not weapon_active and not climbing

	if want_arms != arms_active:
		arms_active = want_arms
		simulator.physical_bones_stop_simulation()
		for pb in arm_bone_nodes:
			if want_arms and pb.get_parent() != simulator:
				simulator.add_child(pb)
			elif not want_arms and pb.get_parent() == simulator:
				simulator.remove_child(pb)
		_start_normal_simulation()

func _physics_process(delta: float) -> void:
	if is_limp or not simulator:
		return
	_apply_spring_forces(delta)

func _apply_spring_forces(delta: float) -> void:
	# Build proxy chain: walk all bones in skeleton order (parents always before
	# children in Godot). For simulated bones, compute target global transform from
	# animated local targets rather than physics-driven parent poses — avoids
	# cascading drift down the chain.
	var proxy: Dictionary = {}  # bone_idx -> global Transform3D
	for bone_idx in skeleton.get_bone_count():
		if bone_idx not in simulated_bone_indices:
			continue
		var parent_idx = skeleton.get_bone_parent(bone_idx)
		var parent_global: Transform3D
		if parent_idx >= 0 and proxy.has(parent_idx):
			parent_global = proxy[parent_idx]
		elif parent_idx >= 0:
			# Kinematic parent: skeleton pose is animation-driven, use it directly
			parent_global = skeleton.global_transform * skeleton.get_bone_global_pose(parent_idx)
		else:
			parent_global = skeleton.global_transform
		var target_local: Transform3D
		if upper_body_follow and bone_idx in upper_body_follow.target_bone_poses:
			target_local = upper_body_follow.target_bone_poses[bone_idx]
		else:
			target_local = skeleton.get_bone_rest(bone_idx)
		proxy[bone_idx] = parent_global * target_local

	for i in simulator.get_child_count():
		var pb = simulator.get_child(i) as PhysicalBone3D
		if not pb or not pb.is_simulating_physics():
			continue

		var bone_idx = bone_idx_cache.get(pb.bone_name, -1)
		if bone_idx < 0:
			continue

		# 1. Counteract gravity so bones don't sag
		pb.apply_central_impulse(Vector3(0, gravity * pb.mass * delta, 0))

		# 2. Velocity matching — push each bone to keep up with the player's
		#    horizontal velocity so the upper body doesn't fall behind when moving.
		var player_hvel = Vector3(player.velocity.x, 0.0, player.velocity.z)
		if player_hvel.length_squared() > 0.01:
			var bone_hvel = Vector3(pb.linear_velocity.x, 0.0, pb.linear_velocity.z)
			var vel_diff = player_hvel - bone_hvel
			pb.apply_central_impulse(vel_diff * VELOCITY_MATCH * pb.mass * delta)

		# 3. Position spring toward proxy target for ALL simulated bones.
		#    The proxy chain ensures targets are animation-driven, not physics-driven,
		#    so corrections are always toward the correct animated position.
		if proxy.has(bone_idx):
			var pos_diff = proxy[bone_idx].origin - pb.global_transform.origin
			var diff_len = pos_diff.length()
			if diff_len > 0.3:
				pos_diff = pos_diff / diff_len * 0.3
			pb.apply_central_impulse(pos_diff * POSITION_SPRING * delta)

func is_bone_simulated(bone_idx: int) -> bool:
	return bone_idx in simulated_bone_indices

func go_limp() -> void:
	if not simulator or is_limp:
		return
	is_limp = true

	_stop_all_skeleton_ik()

	for ctrl in sibling_controllers:
		ctrl.set_process(false)
		ctrl.set_physics_process(false)

	if collision_shape:
		collision_shape.disabled = true

	# Add arm bones back if removed
	for pb in arm_bone_nodes:
		if pb.get_parent() != simulator:
			simulator.add_child(pb)

	simulator.physical_bones_stop_simulation()

	# Add leg bones
	for bone_name in LEG_BONES:
		var bone_idx = skeleton.find_bone(bone_name)
		if bone_idx < 0:
			continue
		var pb = _make_physical_bone(bone_name, bone_idx)
		simulator.add_child(pb)
		limp_bone_nodes.append(pb)

	# Low damping for floppy ragdoll
	_set_all_damping(3.0, 1.0)

	# Simulate ALL bones including hips (no args = all)
	simulator.physical_bones_start_simulation()
	_rebuild_simulated_indices()

func recover() -> void:
	if not simulator or not is_limp:
		return
	is_limp = false

	# Capture hips world position BEFORE stopping simulation
	var recover_pos := player.global_position
	var hips_idx = bone_idx_cache.get(HIPS_BONE, -1)
	if hips_idx >= 0:
		recover_pos = (skeleton.global_transform * skeleton.get_bone_global_pose(hips_idx)).origin

	# Destroy old simulator completely — stale physics state on reused
	# PhysicalBone3D objects causes mesh distortion after limp ragdoll.
	simulator.physical_bones_stop_simulation()
	skeleton.remove_child(simulator)
	simulator.free()
	limp_bone_nodes.clear()
	arm_bone_nodes.clear()
	hips_pb = null

	# Reset ALL bone poses to rest before recreating
	for i in skeleton.get_bone_count():
		skeleton.set_bone_pose(i, skeleton.get_bone_rest(i))

	# Fresh simulator — no stale physics state
	_create_simulator()
	arms_active = true

	# Teleport player to where ragdoll landed
	player.global_position = recover_pos
	player.global_position.y += 0.9
	player.velocity = Vector3.ZERO

	if collision_shape:
		collision_shape.disabled = false

	# Reset sibling controller state — their cached positions are stale
	for ctrl in sibling_controllers:
		if ctrl is FootIKController:
			ctrl.reset_positions()
		elif ctrl is UpperBodyFollow:
			ctrl.reset_walk_state()

	for ctrl in sibling_controllers:
		ctrl.set_process(true)
		ctrl.set_physics_process(true)

	_restart_saved_skeleton_ik()
	_start_normal_simulation()

func _stop_all_skeleton_ik() -> void:
	saved_running_iks.clear()
	for child in skeleton.get_children():
		if child is SkeletonIK3D and child.is_running():
			saved_running_iks.append(child)
			child.stop()

func _restart_saved_skeleton_ik() -> void:
	for ik in saved_running_iks:
		if is_instance_valid(ik):
			ik.start()
	saved_running_iks.clear()

func _set_all_damping(angular: float, linear: float) -> void:
	for i in simulator.get_child_count():
		var pb = simulator.get_child(i) as PhysicalBone3D
		if pb:
			pb.angular_damp = angular
			pb.linear_damp = linear

func _get_radius(lower_name: String) -> float:
	if "hips" in lower_name:
		return 0.12
	elif "chest" in lower_name or "spine" in lower_name:
		return 0.1
	elif "neck" in lower_name:
		return 0.06
	elif "upper_leg" in lower_name:
		return 0.06
	elif "lower_leg" in lower_name:
		return 0.05
	elif "upper_arm" in lower_name:
		return 0.04
	elif "lower_arm" in lower_name:
		return 0.035
	return 0.05

func _get_bone_length(bone_idx: int) -> float:
	for i in skeleton.get_bone_count():
		if skeleton.get_bone_parent(i) == bone_idx:
			return skeleton.get_bone_rest(i).origin.length()
	return 0.15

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
