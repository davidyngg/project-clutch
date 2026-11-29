extends CanvasLayer
## In-game status panel for a HandTracker: tracker state, packet rate, which
## hands are seen, a top-down sketch of each hand and the tracker's output.
## Toggle it with the HandTracker's overlay key (F3).

const Paths = preload("res://addons/hand_tracking/tracker_paths.gd")
const LOG_LINES := 8

var tracker  # HandTracker

var _status: Label
var _hands_view: Control
var _log: Label
var _hint: Label


func _ready() -> void:
	layer = 128
	var panel := PanelContainer.new()
	panel.position = Vector2(16, 16)
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.08, 0.09, 0.11, 0.85)
	style.set_corner_radius_all(8)
	style.set_content_margin_all(12)
	panel.add_theme_stylebox_override("panel", style)
	add_child(panel)

	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 6)
	panel.add_child(box)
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


func _process(_delta: float) -> void:
	if not visible or tracker == null:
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
	_hint.text = "%s: show or hide   %s: reset depth" % [OS.get_keycode_string(tracker.overlay_key),
		OS.get_keycode_string(tracker.reset_depth_key)]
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
