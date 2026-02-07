extends Node3D
class_name ClimbingWall

## A wall with climbable handholds and footholds

@export var wall_width := 3.0
@export var wall_height := 5.0  # Total height of wall mesh

var handholds: Array[Node3D] = []
var footholds: Array[Node3D] = []

func _ready() -> void:
	add_to_group("climbing_wall")
	_collect_holds()
	print("ClimbingWall: Found ", handholds.size(), " handholds and ", footholds.size(), " footholds")

func _collect_holds() -> void:
	# Find all handhold and foothold markers
	for child in get_children():
		if child.is_in_group("handhold"):
			handholds.append(child)
		elif child.is_in_group("foothold"):
			footholds.append(child)
		# Recursively check children
		for subchild in child.get_children():
			if subchild.is_in_group("handhold"):
				handholds.append(subchild)
			elif subchild.is_in_group("foothold"):
				footholds.append(subchild)

func get_nearest_handhold(pos: Vector3, max_distance: float = 1.0) -> Node3D:
	var nearest: Node3D = null
	var nearest_dist := max_distance
	for hold in handholds:
		var dist = pos.distance_to(hold.global_position)
		if dist < nearest_dist:
			nearest_dist = dist
			nearest = hold
	return nearest

func get_nearest_foothold(pos: Vector3, max_distance: float = 1.0) -> Node3D:
	var nearest: Node3D = null
	var nearest_dist := max_distance
	for hold in footholds:
		var dist = pos.distance_to(hold.global_position)
		if dist < nearest_dist:
			nearest_dist = dist
			nearest = hold
	return nearest

func get_handholds_in_range(pos: Vector3, max_distance: float = 1.5) -> Array[Node3D]:
	var result: Array[Node3D] = []
	for hold in handholds:
		var dist = pos.distance_to(hold.global_position)
		if dist < max_distance:
			result.append(hold)
	if result.size() == 0 and handholds.size() > 0:
		# Debug: show closest handhold distance
		var closest_dist := 999.0
		for hold in handholds:
			var dist = pos.distance_to(hold.global_position)
			if dist < closest_dist:
				closest_dist = dist
		print("No handholds in range. Search pos: ", pos, " max_dist: ", max_distance, " closest: ", closest_dist)
	return result

func get_footholds_in_range(pos: Vector3, max_distance: float = 1.0) -> Array[Node3D]:
	var result: Array[Node3D] = []
	for hold in footholds:
		var dist = pos.distance_to(hold.global_position)
		if dist < max_distance:
			result.append(hold)
	if result.size() == 0 and footholds.size() > 0:
		# Debug: show closest foothold distance
		var closest_dist := 999.0
		for hold in footholds:
			var dist = pos.distance_to(hold.global_position)
			if dist < closest_dist:
				closest_dist = dist
		print("No footholds in range. Search pos: ", pos, " max_dist: ", max_distance, " closest: ", closest_dist)
	return result

func get_bottom_y() -> float:
	# Wall mesh is centered at origin, so bottom is half height below global_position
	return global_position.y - wall_height / 2.0

func get_top_y() -> float:
	# Wall mesh is centered at origin, so top is half height above global_position
	return global_position.y + wall_height / 2.0
