extends CanvasLayer
## Air Canvas: a slider (bottom left) for how close thumb and index must be
## to start drawing. Sets every DrawingManager in the scene; the gap that ends
## a stroke stays RELEASE_MARGIN wider, so a stroke doesn't flicker on and off.
## Shows the hands' current pinch gap next to it, to see where to set it.

## Start a stroke at this thumb-index gap or less (palm lengths).
@export_range(0.03, 0.5, 0.01) var pinch_gap := 0.15
## The stroke ends once the gap is this much wider than pinch_gap.
const RELEASE_MARGIN := 0.12

@export var receiver_path: NodePath = ^"../UDPReceiver"

var _slider: HSlider
var _value: Label
var _live: Label
var _gaps := {}  # hand label -> [latest pinch gap, when]


func _ready() -> void:
	layer = 110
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
	add_child(panel)
	var box := VBoxContainer.new()
	panel.add_child(box)
	var row := HBoxContainer.new()
	var label := Label.new()
	label.text = "Pinch gap to draw"
	label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(label)
	_value = Label.new()
	row.add_child(_value)
	box.add_child(row)
	_slider = HSlider.new()
	_slider.min_value = 0.03
	_slider.max_value = 0.5
	_slider.step = 0.01
	_slider.custom_minimum_size.x = 280
	_slider.focus_mode = Control.FOCUS_NONE  # keep keys for the game
	_slider.value = pinch_gap
	_slider.value_changed.connect(_set_gap)
	box.add_child(_slider)
	_live = Label.new()
	_live.add_theme_font_size_override("font_size", 12)
	_live.modulate = Color(1, 1, 1, 0.7)
	box.add_child(_live)
	var receiver := get_node_or_null(receiver_path)
	if receiver and receiver.has_signal("pinch_updated"):
		receiver.pinch_updated.connect(func(hand, gap): _gaps[hand] = [gap, Time.get_ticks_msec()])
	_set_gap.call_deferred(pinch_gap)


func _process(_delta: float) -> void:
	var parts := []
	for hand in ["Left", "Right"]:
		if _gaps.has(hand) and Time.get_ticks_msec() - _gaps[hand][1] < 500:
			parts.append("%s %.2f" % [hand, _gaps[hand][0]])
	_live.text = ("Your pinch gap now: " + "   ".join(parts)) if parts else "Your pinch gap now: no hand"


func _set_gap(value: float) -> void:
	pinch_gap = value
	_value.text = "%.2f" % value
	for node in get_parent().find_children("*", "Node3D", true, false):
		if "pinch_threshold" in node and "release_threshold" in node:
			node.set("pinch_threshold", value)
			node.set("release_threshold", value + RELEASE_MARGIN)
