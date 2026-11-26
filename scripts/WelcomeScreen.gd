extends Control

@export var calibration_scene: PackedScene

@onready var start_button: Button = $CenterContainer/VBoxContainer/Button


func _ready() -> void:
	start_button.pressed.connect(_on_start_pressed)


func _on_start_pressed() -> void:
	SceneTransition.change_to(calibration_scene)
