extends RigidBody3D
class_name RocketProjectile

@export var speed := 30.0
@export var damage := 150.0
@export var explosion_radius := 6.0
@export var explosion_force := 80.0

var direction := Vector3.FORWARD
var has_exploded := false

@onready var trail: GPUParticles3D = $Trail

func _ready() -> void:
	# Set initial velocity (direction and orientation set by spawner)
	linear_velocity = direction * speed

func _physics_process(_delta: float) -> void:
	# Keep rocket pointing in direction of travel
	if linear_velocity.length() > 1.0:
		look_at(global_position + linear_velocity.normalized(), Vector3.UP)

func _on_body_entered(_body: Node) -> void:
	if has_exploded:
		return
	explode()

func explode() -> void:
	if has_exploded:
		return
	has_exploded = true

	# Stop movement
	linear_velocity = Vector3.ZERO
	freeze = true

	# Hide rocket mesh
	if has_node("Mesh"):
		$Mesh.visible = false

	# Stop trail, let existing particles fade
	if trail:
		trail.emitting = false

	# Spawn explosion effect
	_spawn_explosion()

	# Apply explosion force and damage to nearby objects
	_apply_explosion_effects()

	# Queue free after explosion particles finish
	await get_tree().create_timer(1.0).timeout
	queue_free()

func _spawn_explosion() -> void:
	var explosion = preload("res://scenes/explosion.tscn").instantiate()
	get_tree().root.add_child(explosion)
	explosion.global_position = global_position

func _apply_explosion_effects() -> void:
	var space_state = get_world_3d().direct_space_state

	# Use sphere query to find bodies in explosion radius
	var shape = SphereShape3D.new()
	shape.radius = explosion_radius

	var query = PhysicsShapeQueryParameters3D.new()
	query.shape = shape
	query.transform = Transform3D(Basis.IDENTITY, global_position)
	query.collision_mask = 0xFFFFFFFF

	var results = space_state.intersect_shape(query, 32)

	for result in results:
		var body = result.collider
		if body == self:
			continue

		var direction_to_body = (body.global_position - global_position)
		var distance = direction_to_body.length()

		if distance < 0.1:
			distance = 0.1

		# Falloff based on distance
		var falloff = 1.0 - (distance / explosion_radius)
		falloff = clamp(falloff, 0.0, 1.0)

		# Apply damage
		if body.has_method("take_damage"):
			body.take_damage(damage * falloff)

		# Apply force to rigid bodies
		if body is RigidBody3D:
			var force_dir = direction_to_body.normalized()
			var force = force_dir * explosion_force * falloff
			body.apply_central_impulse(force)
