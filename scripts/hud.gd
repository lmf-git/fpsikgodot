extends CanvasLayer
class_name HUD

@onready var crosshair: Control = $Crosshair
@onready var ammo_label: Label = $AmmoLabel
@onready var weapon_name_label: Label = $WeaponNameLabel
@onready var interact_prompt: Label = $InteractPrompt

var weapon_manager: WeaponManager

func _ready() -> void:
	await get_tree().process_frame
	_find_weapon_manager()

func _find_weapon_manager() -> void:
	var player = get_tree().get_first_node_in_group("player")
	if player:
		weapon_manager = player.get_node_or_null("CameraPivot/WeaponManager")
		if weapon_manager:
			weapon_manager.weapon_equipped.connect(_on_weapon_equipped)
			weapon_manager.weapon_dropped.connect(_on_weapon_dropped)

func _process(_delta: float) -> void:
	_update_ammo()
	_update_interact_prompt()

func _update_ammo() -> void:
	if weapon_manager and weapon_manager.current_weapon:
		var weapon = weapon_manager.current_weapon
		ammo_label.text = "%d / %d" % [weapon.current_ammo, weapon.weapon_resource.magazine_size]
		ammo_label.visible = true
	else:
		ammo_label.visible = false

func _update_interact_prompt() -> void:
	var player = get_tree().get_first_node_in_group("player")
	if not player:
		interact_prompt.visible = false
		return

	var ray = player.get_node_or_null("CameraPivot/Camera3D/InteractionRay")
	if ray and ray.is_colliding():
		var collider = ray.get_collider()
		if collider is WeaponPickup:
			if weapon_manager and weapon_manager.has_weapon():
				interact_prompt.text = "[E] Swap Weapon"
			else:
				interact_prompt.text = "[E] Pick Up"
			interact_prompt.visible = true
			return

	if weapon_manager and weapon_manager.has_weapon():
		interact_prompt.text = "[E] Drop Weapon"
		interact_prompt.visible = true
	else:
		interact_prompt.visible = false

func _on_weapon_equipped(weapon: Weapon) -> void:
	weapon_name_label.text = weapon.weapon_resource.name
	weapon_name_label.visible = true

func _on_weapon_dropped() -> void:
	weapon_name_label.visible = false
