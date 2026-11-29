extends CanvasLayer
## In-game overlay for a HandTracker. Two buttons in the top-left corner:
## "Status" (or F3) shows the tracker state, packet rate, which hands are
## seen, a top-down sketch of each hand and the tracker's output; "Settings"
## holds origin calibration, the two sensitivities and the view zoom.

const Paths = preload("res://addons/hand_tracking/tracker_paths.gd")
const LOG_LINES := 8

var tracker  # HandTracker

var status_panel: PanelContainer
var settings_panel: PanelContainer
var _status: Label
var _hands_view: Control
var _log: Label
var _hint: Label
var _sliders := {}  # settings key -> [HSlider, value Label]


func _ready() -> void:
	layer = 128
	var column := VBoxContainer.new()
	column.position = Vector2(16, 16)
	column.add_theme_constant_override("separation", 8)
	column.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(column)

	var buttons := HBoxContainer.new()
	column.add_child(buttons)
	var status_button := _button("Status (%s)" % OS.get_keycode_string(tracker.overlay_key), buttons)
	status_button.pressed.connect(toggle_status)
	var settings_button := _button("Settings", buttons)
	settings_button.pressed.connect(func(): settings_panel.visible = not settings_panel.visible)

	status_panel = _panel(column)
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 6)
	status_panel.add_child(box)
	var title := Label.new()
	title.text = "Hand tracking"
	title.add_theme_font_size_override("font_size", 18)
	box.add_child(title)
	_status = Label.new()
	box.add_child(_status)
	_hands_view = Control.new()
	_hands_view.custom_minimum_size = Vector2(360, 150)
	_hands_view.draw.connect(_draw_hands)
	box.add_child(_hands_view)
	_log = Label.new()
	_log.add_theme_font_size_override("font_size", 12)
	_log.modulate = Color(1, 1, 1, 0.75)
	_log.custom_minimum_size = Vector2(360, 0)
	_log.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	box.add_child(_log)
	_hint = Label.new()
	_hint.add_theme_font_size_override("font_size", 11)
	_hint.modulate = Color(1, 1, 1, 0.5)
	box.add_child(_hint)

	settings_panel = _panel(column)
	settings_panel.visible = false
	var form := VBoxContainer.new()
	form.add_theme_constant_override("separation", 8)
	form.custom_minimum_size = Vector2(360, 0)
	settings_panel.add_child(form)
	var heading := Label.new()
	heading.text = "Hand tracking settings"
	heading.add_theme_font_size_override("font_size", 18)
	form.add_child(heading)
	var calibrate := _button("Calibrate: set origin here (%s)" % OS.get_keycode_string(tracker.origin_key), form)
	calibrate.tooltip_text = "Hold your hands where they should rest, then press this."
	calibrate.pressed.connect(func(): tracker.calibrate_origin())
	_slider(form, "movement_sensitivity", "Wrist movement sensitivity", 0.1, 5.0, 0.1, "x")
	_slider(form, "depth_sensitivity", "Depth sensitivity", 0.1, 5.0, 0.1, "x")
	_slider(form, "view_zoom", "Zoom (movement space on screen)", 0.5, 3.0, 0.05, "x")
	var note := Label.new()
	note.text = "Saved for this computer; the editor dock shows the same values."
	note.add_theme_font_size_override("font_size", 11)
	note.modulate = Color(1, 1, 1, 0.5)
	form.add_child(note)


func toggle_status() -> void:
	status_panel.visible = not status_panel.visible


func _button(text: String, parent: Control) -> Button:
	var button := Button.new()
	button.text = text
	button.focus_mode = Control.FOCUS_NONE  # keep keys for the game
	parent.add_child(button)
	return button


func _panel(parent: Control) -> PanelContainer:
	var panel := PanelContainer.new()
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.08, 0.09, 0.11, 0.85)
	style.set_corner_radius_all(8)
	style.set_content_margin_all(12)
	panel.add_theme_stylebox_override("panel", style)
	parent.add_child(panel)
	return panel


func _slider(parent: Control, key: String, text: String, low: float, high: float, step: float, suffix: String) -> void:
	var row := HBoxContainer.new()
	var label := Label.new()
	label.text = text
	label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(label)
	var value := Label.new()
	value.custom_minimum_size.x = 48
	value.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	row.add_child(value)
	parent.add_child(row)
	var slider := HSlider.new()
	slider.min_value = low
	slider.max_value = high
	slider.step = step
	slider.focus_mode = Control.FOCUS_NONE
	slider.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	slider.custom_minimum_size.x = 340
	slider.value = tracker.get_setting(key)
	value.text = "%.2f%s" % [slider.value, suffix]
	slider.value_changed.connect(func(v):
		value.text = "%.2f%s" % [v, suffix]
		tracker.set_setting(key, v))
	parent.add_child(slider)
	_sliders[key] = slider


func _process(_delta: float) -> void:
	if not status_panel.visible or tracker == null:
		return
	var state: String = tracker.status
	var line := ""
	match state:
		"starting":
			line = "Starting %s..." % Paths.TRACKER_NAMES[tracker.tracker_name()]
		"running", "external":
			line = "Receiving %.0f packets/s" % tracker.packets_per_second
			if state == "external":
				line += " (tracker started outside the game)"
		"stopped", "":
			line = "Not running"
		_:
			var problem := state.trim_prefix("error: ")
			line = problem.left(1).to_upper() + problem.substr(1)
	var seen := []
	for label in ["Left", "Right"]:
		seen.append("%s %s" % [label, "seen" if tracker.is_hand_tracked(label) else "-"])
	_status.text = line + "\n" + "   ".join(seen)
	var lines: PackedStringArray = tracker.log_lines
	_log.text = "\n".join(lines.slice(maxi(0, lines.size() - LOG_LINES)))
	_hint.text = "%s: show or hide   %s: reset depth   %s: set origin" % [
		OS.get_keycode_string(tracker.overlay_key), OS.get_keycode_string(tracker.reset_depth_key),
		OS.get_keycode_string(tracker.origin_key)]
	_hands_view.queue_redraw()


## Each hand seen from above: x is right, up the screen is forward.
func _draw_hands() -> void:
	var bones := [[0, 1, 2, 3, 4], [0, 5, 6, 7, 8], [5, 9, 10, 11, 12], [9, 13, 14, 15, 16],
		[13, 17, 18, 19, 20], [0, 17]]
	var size := _hands_view.size
	for i in 2:
		var label: String = ["Left", "Right"][i]
		var rect := Rect2(Vector2(size.x * 0.5 * i, 0), Vector2(size.x * 0.5 - 6, size.y))
		_hands_view.draw_rect(rect, Color(1, 1, 1, 0.06))
		_hands_view.draw_string(ThemeDB.fallback_font, rect.position + Vector2(6, 16), label,
			HORIZONTAL_ALIGNMENT_LEFT, -1, 12, Color(1, 1, 1, 0.6))
		var points: PackedVector3Array = tracker.get_points(label)
		if points.size() < 21:
			continue
		var flat := PackedVector2Array()
		var extent := 0.0001
		for p in points:
			var q := Vector2(p.x, -p.z)
			flat.append(q)
			extent = maxf(extent, q.length())
		var scale := rect.size.y * 0.42 / extent
		var center := rect.get_center() + Vector2(0, rect.size.y * 0.3)
		var color := Color(0.45, 0.85, 1.0) if label == "Left" else Color(1.0, 0.7, 0.4)
		for chain in bones:
			for k in range(chain.size() - 1):
				_hands_view.draw_line(center + flat[chain[k]] * scale, center + flat[chain[k + 1]] * scale, color, 2.0)
		for q in flat:
			_hands_view.draw_circle(center + q * scale, 2.5, Color.WHITE)
