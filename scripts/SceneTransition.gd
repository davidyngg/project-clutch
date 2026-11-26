extends CanvasLayer

@export var fade_duration: float = 0.4

@onready var overlay: ColorRect = $FadeOverlay

var is_transitioning := false


func _ready() -> void:
	overlay.modulate.a = 0.0
	overlay.hide()


func change_to(scene: PackedScene) -> void:
	if is_transitioning:
		return

	if scene == null:
		push_error("No destination scene assigned")
		return

	is_transitioning = true
	overlay.show()

	await fade_to(1.0)

	var error := get_tree().change_scene_to_packed(scene)

	if error == OK:
		await get_tree().scene_changed
	else:
		push_error("Failed to change scene")

	await fade_to(0.0)

	overlay.hide()
	is_transitioning = false


func fade_to(alpha: float) -> void:
	var tween := create_tween()

	tween.tween_property(
		overlay,
		"modulate:a",
		alpha,
		fade_duration
	)

	await tween.finished


func _input(_event: InputEvent) -> void:
	if is_transitioning:
		get_viewport().set_input_as_handled()
