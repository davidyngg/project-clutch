extends CanvasLayer
## A dropdown in the top-right corner for switching between scenes, and a
## Reset button (C) that starts the current scene over. It lists
## the main scene and every scene in res://scenes (subfolders included), so a
## new scene saved there shows up by itself. It is an autoload (Project
## Settings > Globals), so it stays on screen across scene changes; it hides
## itself in scenes that are not in the list. The HandTracker hands its running
## tracker over to the next scene, so switching does not restart it.

## Key that resets (reloads) the current scene, like the Reset button.
const RESET_KEY := KEY_C
## Folder whose scenes are listed.
const SCENES_DIR := "res://scenes"
## Nicer names for some scenes; others are named after their file
## (air_canvas.tscn -> "Air Canvas").
const TITLES := {
	"res://testscene.tscn": "Hand test",
}

## Shown name -> scene file, main scene first, then the folder A to Z.
var scenes := {}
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
	scenes = find_scenes()
	for title in scenes:
		_picker.add_item(title)
	_picker.item_selected.connect(_on_selected)
	box.add_child(_picker)
	var reset := Button.new()
	reset.text = "Reset (%s)" % OS.get_keycode_string(RESET_KEY)
	reset.tooltip_text = "Start this scene over: cubes back on the table, drawings cleared."
	reset.focus_mode = Control.FOCUS_NONE
	reset.pressed.connect(reset_scene)
	box.add_child(reset)
	_sync()


func _unhandled_input(event: InputEvent) -> void:
	if visible and event is InputEventKey and event.pressed and not event.echo \
			and event.keycode == RESET_KEY:
		reset_scene()
		get_viewport().set_input_as_handled()


## Reload the current scene from its file. The hand tracker keeps running
## (the HandTracker hands it to the reloaded scene).
func reset_scene() -> void:
	if get_tree().current_scene:
		get_tree().reload_current_scene()


func _process(_delta: float) -> void:
	var scene := get_tree().current_scene
	var path := scene.scene_file_path if scene else ""
	if path != _shown_scene:
		_sync()


func _sync() -> void:
	var scene := get_tree().current_scene
	_shown_scene = scene.scene_file_path if scene else ""
	var paths := scenes.values()
	visible = _shown_scene in paths
	if visible:
		_picker.select(paths.find(_shown_scene))


func _on_selected(index: int) -> void:
	var path: String = scenes.values()[index]
	if path != _shown_scene:
		get_tree().change_scene_to_file(path)


## The main scene and every scene file under SCENES_DIR.
static func find_scenes() -> Dictionary:
	var found := {}
	var main := str(ProjectSettings.get_setting("application/run/main_scene", ""))
	if main.begins_with("uid://"):
		var id := ResourceUID.text_to_id(main)
		main = ResourceUID.get_id_path(id) if ResourceUID.has_id(id) else ""
	if main != "":
		found[_title(main)] = main
	var paths := _scene_files(SCENES_DIR)
	paths.sort()
	for path in paths:
		if path != main:
			var title := _title(path)
			if found.has(title):  # same file name in another subfolder
				title += " (%s)" % path.get_base_dir().get_file()
			found[title] = path
	return found


static func _scene_files(dir: String) -> PackedStringArray:
	var paths := PackedStringArray()
	if not DirAccess.dir_exists_absolute(dir):
		return paths
	# In an exported game scenes are stored as "name.tscn.remap" (pointing at
	# a converted copy); the original name still loads.
	for file in DirAccess.get_files_at(dir):
		var file_name := file.trim_suffix(".remap")
		if file_name.get_extension() in ["tscn", "scn"] and not paths.has(dir.path_join(file_name)):
			paths.append(dir.path_join(file_name))
	for sub in DirAccess.get_directories_at(dir):
		if not sub.begins_with("."):
			paths.append_array(_scene_files(dir.path_join(sub)))
	return paths


static func _title(path: String) -> String:
	return TITLES.get(path, path.get_file().get_basename().capitalize())
