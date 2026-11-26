extends Button

@export var game_name: String
@export_multiline var description: String
@export var game_image: Texture2D
@export var game_scene: PackedScene

func _ready() -> void:
	$VBoxContainer/GameTitle.text = game_name
	$VBoxContainer/Description.text = description
	$VBoxContainer/GameImage.texture = game_image
