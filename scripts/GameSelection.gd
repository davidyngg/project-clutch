extends Control

@export var game_cards: Array[Button]
@export var start_button: Button
@export var back_button: Button
@export var calibration_scene: PackedScene

var selected_scene: PackedScene
var selection_group := ButtonGroup.new()
var selected_card: Button


func _ready() -> void:
	start_button.disabled = true

	# Allow only one game card to be selected at a time
	for card in game_cards:
		card.toggle_mode = true
		card.button_group = selection_group
		card.pressed.connect(_select_game.bind(card))

	start_button.pressed.connect(_start_game)
	back_button.pressed.connect(_go_back)


func _select_game(card: Button) -> void:
	if selected_card == card and selected_scene != null:
		_start_game()
		return
	selected_card = card
	selected_scene = card.get("game_scene")
	start_button.disabled = selected_scene == null


func _start_game() -> void:
	if selected_scene != null:
		SceneTransition.change_to(selected_scene)



func _go_back() -> void:
	if calibration_scene != null:
		SceneTransition.change_to(calibration_scene)
