extends Resource
class_name WeaponResource

@export var name: String = "Weapon"
@export var weapon_scene: PackedScene

@export_group("Stats")
@export var damage: float = 10.0
@export var fire_rate: float = 0.1
@export var weapon_range: float = 100.0
@export var magazine_size: int = 30
@export var reload_time: float = 1.5
@export var auto_reload: bool = true
@export var automatic: bool = false

@export_group("Recoil")
@export var recoil_kick_back: float = 0.05
@export var recoil_kick_up: float = 0.02
@export var recoil_kick_side: float = 0.01

@export_group("Spread")
@export var base_spread: float = 0.0
@export var spread_increase: float = 0.01
@export var max_spread: float = 0.1
