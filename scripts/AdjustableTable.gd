extends AnimatableBody3D
## A table whose height can be changed while the game runs, with a slider in
## the bottom-left corner. It is an AnimatableBody3D moved in the physics
## step, so raising it lifts whatever rests on it instead of passing through.

## Height of the table's top surface (world Y).
@export var top_height := 5.85:
	set(value):
		top_height = clampf(value, min_height, max_height)
		if _slider and not is_equal_approx(_slider.value, top_height):
			_slider.set_value_no_signal(top_height)
@export var min_height := 5.0
@export var max_height := 6.6
## Show the height slider in the game.
@export var show_slider := true
## How fast the table moves to a new height (units per second), so things
## on it are carried along instead of being flung off.
@export var move_speed := 0.6

var _slider: HSlider
var _half_thickness := 0.0


func _ready() -> void:
	sync_to_physics = true
	var shape := get_node_or_null("CollisionShape3D") as CollisionShape3D
	if shape and shape.shape is BoxShape3D:
		_half_thickness = (shape.shape as BoxShape3D).size.y * 0.5 * global_basis.get_scale().y
	global_position.y = top_height - _half_thickness
	if show_slider:
		_build_slider()


func _physics_process(delta: float) -> void:
	var y := top_height - _half_thickness
	if not is_equal_approx(global_position.y, y):
		global_position.y = move_toward(global_position.y, y, move_speed * delta)


func _build_slider() -> void:
	var layer := CanvasLayer.new()
	layer.layer = 110
	add_child(layer)
	var panel := PanelContainer.new()
	panel.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_LEFT)
	panel.grow_vertical = Control.GROW_DIRECTION_BEGIN
	panel.offset_left = 16
	panel.offset_bottom = -16
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.08, 0.09, 0.11, 0.85)
	style.set_corner_radius_all(8)
	style.set_content_margin_all(10)
	panel.add_theme_stylebox_override("panel", style)
	layer.add_child(panel)
	var box := VBoxContainer.new()
	panel.add_child(box)
	var label := Label.new()
	label.text = "Table height"
	box.add_child(label)
	_slider = HSlider.new()
	_slider.min_value = min_height
	_slider.max_value = max_height
	_slider.step = 0.01
	_slider.value = top_height
	_slider.custom_minimum_size.x = 260
	_slider.focus_mode = Control.FOCUS_NONE  # keep keys for the game
	_slider.value_changed.connect(func(v): top_height = v)
	box.add_child(_slider)
