extends CanvasLayer
## A dropdown in the top-right corner for switching between the hand
## tracking scenes. It is an autoload (Project Settings > Globals), so it stays
## on screen across scene changes; it hides itself in scenes not listed here.
## The HandTracker hands its running tracker over to the next scene, so
## switching does not restart it.

## Shown name -> scene file. Add a scene here to make it switchable.
const SCENES := {
	"Hand test": "res://testscene.tscn",
	"Air Canvas": "res://scenes/air_canvas.tscn",
	"Build Lab": "res://scenes/build_lab.tscn",
	"Landscaper": "res://scenes/terrain.tscn",

}

var _picker: OptionButton
var _shown_scene := ""


func _ready() -> void:
	layer = 120
	var box := HBoxContainer.new()
	box.set_anchors_and_offsets_preset(Control.PRESET_TOP_RIGHT)
	box.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	box.offset_right = -16
	box.offset_top = 16
	add_child(box)
	var label := Label.new()
	label.text = "Scene"
	box.add_child(label)
	_picker = OptionButton.new()
	_picker.focus_mode = Control.FOCUS_NONE  # keep keys like K and F3 for the game
	for title in SCENES:
		_picker.add_item(title)
	_picker.item_selected.connect(_on_selected)
	box.add_child(_picker)
	_sync()


func _process(_delta: float) -> void:
	var scene := get_tree().current_scene
	var path := scene.scene_file_path if scene else ""
	if path != _shown_scene:
		_sync()


func _sync() -> void:
	var scene := get_tree().current_scene
	_shown_scene = scene.scene_file_path if scene else ""
	var paths := SCENES.values()
	visible = _shown_scene in paths
	if visible:
		_picker.select(paths.find(_shown_scene))


func _on_selected(index: int) -> void:
	var path: String = SCENES.values()[index]
	if path != _shown_scene:
		get_tree().change_scene_to_file(path)
