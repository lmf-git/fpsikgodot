extends StaticBody3D
class_name Ladder

## A climbable ladder

@export var ladder_height := 4.0

func _ready() -> void:
	add_to_group("ladder")

func get_bottom_y() -> float:
	return global_position.y - ladder_height * 0.5

func get_top_y() -> float:
	return global_position.y + ladder_height * 0.5

func get_rung_spacing() -> float:
	return 0.35
