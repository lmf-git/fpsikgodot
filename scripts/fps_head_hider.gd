extends Node3D
class_name FPSHeadHider

## Hides geometry near camera using a shader while preserving shadows
## Shadows render from light's POV so distance check doesn't affect them

const HEAD_HIDE_SHADER = preload("res://shaders/head_hide.gdshader")

@export var hide_distance := 0.35
@export var fade_range := 0.1

func _ready() -> void:
	await get_tree().create_timer(0.3).timeout
	_setup()

func _setup() -> void:
	var meshes: Array[MeshInstance3D] = []
	_find_meshes(get_parent(), meshes)

	for mesh in meshes:
		_apply_hide_shader(mesh)

	print("FPSHeadHider: Applied hide shader to ", meshes.size(), " meshes")

func _find_meshes(node: Node, result: Array[MeshInstance3D]) -> void:
	if node is MeshInstance3D:
		result.append(node)
	for child in node.get_children():
		_find_meshes(child, result)

func _apply_hide_shader(mesh: MeshInstance3D) -> void:
	if not mesh.mesh:
		return

	for i in mesh.mesh.get_surface_count():
		var original_mat = mesh.get_active_material(i)
		var shader_mat = ShaderMaterial.new()
		shader_mat.shader = HEAD_HIDE_SHADER

		shader_mat.set_shader_parameter("hide_distance", hide_distance)
		shader_mat.set_shader_parameter("fade_range", fade_range)

		# Copy properties from original material if it exists
		if original_mat is StandardMaterial3D:
			var std_mat := original_mat as StandardMaterial3D
			shader_mat.set_shader_parameter("albedo_color", std_mat.albedo_color)
			shader_mat.set_shader_parameter("metallic", std_mat.metallic)
			shader_mat.set_shader_parameter("roughness", std_mat.roughness)

			if std_mat.albedo_texture:
				shader_mat.set_shader_parameter("albedo_texture", std_mat.albedo_texture)

			if std_mat.normal_texture:
				shader_mat.set_shader_parameter("normal_texture", std_mat.normal_texture)
				shader_mat.set_shader_parameter("use_normal_map", true)

		mesh.set_surface_override_material(i, shader_mat)
