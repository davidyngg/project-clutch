@tool
extends VBoxContainer
## The dock's Settings page: every tweakable option of one tracker, built
## from tracker_paths.gd OPTIONS and saved in runtime/settings.cfg. The
## options apply the next time the tracker starts.

signal closed

const Paths = preload("res://addons/hand_tracking/tracker_paths.gd")

var _tracker := ""
var _values := {}
var _title: Label
var _note: Label
var _list: VBoxContainer


func _init() -> void:
	add_theme_constant_override("separation", 8)
	var header := HBoxContainer.new()
	var back := Button.new()
	back.text = "< Back"
	back.pressed.connect(func(): closed.emit())
	header.add_child(back)
	_title = Label.new()
	_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_title.add_theme_font_size_override("font_size", 16)
	header.add_child(_title)
	var reset := Button.new()
	reset.text = "Reset to defaults"
	reset.pressed.connect(_reset)
	header.add_child(reset)
	add_child(header)

	_note = Label.new()
	_note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_note.modulate = Color(1, 1, 1, 0.7)
	add_child(_note)

	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	add_child(scroll)
	_list = VBoxContainer.new()
	_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_list.add_theme_constant_override("separation", 10)
	scroll.add_child(_list)


func open(tracker: String, running: bool) -> void:
	_tracker = tracker
	_values = Paths.load_options(tracker)
	_title.text = "%s settings" % Paths.TRACKER_NAMES[tracker]
	_note.text = "Changes are saved right away and apply the next time the tracker starts." \
		+ ("\nThe tracker is running: stop and start it to use them." if running else "")
	_build_rows()


func _build_rows() -> void:
	for child in _list.get_children():
		child.queue_free()
	for option in Paths.OPTIONS[_tracker]:
		_list.add_child(_row(option))


func _row(option: Dictionary) -> Control:
	var box := VBoxContainer.new()
	var line := HBoxContainer.new()
	var label := Label.new()
	label.text = option["label"]
	label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	line.add_child(label)
	var key: String = option["key"]
	var value = _values[key]
	var control: Control
	match option["type"]:
		"bool":
			var check := CheckButton.new()
			check.button_pressed = bool(value)
			check.toggled.connect(func(on): _set_value(key, on))
			control = check
		"enum":
			var pick := OptionButton.new()
			var choices: Array = option["choices"]
			for choice in choices:
				pick.add_item(str(choice))
			pick.select(maxi(0, choices.find(value)))
			pick.item_selected.connect(func(i): _set_value(key, choices[i]))
			control = pick
		_:
			var spin := SpinBox.new()
			spin.min_value = option.get("min", 0)
			spin.max_value = option.get("max", 100)
			spin.step = option.get("step", 1 if option["type"] == "int" else 0.1)
			spin.value = value
			spin.custom_minimum_size.x = 90
			var is_int: bool = option["type"] == "int"
			spin.value_changed.connect(func(v): _set_value(key, int(v) if is_int else v))
			control = spin
	control.tooltip_text = option["help"]
	line.add_child(control)
	box.add_child(line)
	var help := Label.new()
	help.text = option["help"]
	help.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	help.modulate = Color(1, 1, 1, 0.7)
	box.add_child(help)
	return box


func _set_value(key: String, value) -> void:
	_values[key] = value
	Paths.save_options(_tracker, _values)


func _reset() -> void:
	for option in Paths.OPTIONS[_tracker]:
		_values[option["key"]] = option["default"]
	Paths.save_options(_tracker, _values)
	_build_rows()
