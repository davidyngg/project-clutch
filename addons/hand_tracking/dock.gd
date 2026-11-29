@tool
extends VBoxContainer
## The Hand Tracking editor dock: install trackers, pick tracker and camera,
## start and stop the tracker, and read its output.

const Paths = preload("res://addons/hand_tracking/tracker_paths.gd")
const TrackerProcess = preload("res://addons/hand_tracking/tracker_process.gd")
const SettingsPage = preload("res://addons/hand_tracking/settings_page.gd")
const MAX_LOG_LINES := 400
const STOP_TIMEOUT_MS := 12000

var settings := {}
var _proc: TrackerProcess  # the tracker or install this dock started
var _process_kind := ""  # "tracker" or "setup"
var _setup_queue: Array = []  # remaining [program, arguments] install steps
var _setup_tracker := ""
var _stop_requested_at := 0
var _log_lines := PackedStringArray()
var _tail_offset := 0  # reading tracker.log of a tracker another process started
var _tail_pid := 0
var _poll_timer := 0.0
var _cameras: Array = []

var _status: RichTextLabel
var _tracker_option: OptionButton
var _tracker_state: Label
var _camera_option: OptionButton
var _view_option: OptionButton
var _preview_check: CheckBox
var _rotate_check: CheckBox
var _move_spin: SpinBox
var _depth_spin: SpinBox
var _settings_time := 0
var _port_spin: SpinBox
var _start_button: Button
var _stop_button: Button
var _reset_button: Button
var _install_button: Button
var _cancel_button: Button
var _mano_box: VBoxContainer
var _camera_box: VBoxContainer
var _log: TextEdit
var _main: VBoxContainer
var _settings_page: Control
var _file_dialog: EditorFileDialog


func _ready() -> void:
	name = "Hand Tracking"
	settings = Paths.load_settings()
	_build()
	_refresh_cameras()
	_update_ui()


func _build() -> void:
	_main = VBoxContainer.new()
	_main.add_theme_constant_override("separation", 6)
	_main.size_flags_vertical = Control.SIZE_EXPAND_FILL
	add_child(_main)
	_settings_page = SettingsPage.new()
	_settings_page.visible = false
	_settings_page.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_settings_page.closed.connect(func(): _settings_page.visible = false; _main.visible = true)
	add_child(_settings_page)
	_status = RichTextLabel.new()
	_status.bbcode_enabled = true
	_status.fit_content = true
	_status.scroll_active = false
	_main.add_child(_status)

	var grid := GridContainer.new()
	grid.columns = 2
	_main.add_child(grid)

	_tracker_option = OptionButton.new()
	for tracker in Paths.TRACKERS:
		_tracker_option.add_item(Paths.TRACKER_NAMES[tracker])
	_tracker_option.select(Paths.TRACKERS.find(settings["tracker"]))
	_tracker_option.item_selected.connect(func(i): _change("tracker", Paths.TRACKERS[i]))
	_tracker_option.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var tracker_row := HBoxContainer.new()
	tracker_row.add_child(_tracker_option)
	var settings_button := Button.new()
	settings_button.text = "Settings..."
	settings_button.tooltip_text = "Tweak the selected tracker: hands to track, fast mode and more."
	settings_button.pressed.connect(_open_settings)
	tracker_row.add_child(settings_button)
	_add_row(grid, "Tracker", tracker_row)
	_tracker_state = Label.new()
	_add_row(grid, "", _tracker_state)

	var camera_row := HBoxContainer.new()
	_camera_option = OptionButton.new()
	_camera_option.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_camera_option.clip_text = true
	_camera_option.item_selected.connect(func(i): _change("camera", _camera_option.get_item_metadata(i)))
	camera_row.add_child(_camera_option)
	var refresh := Button.new()
	refresh.text = "Refresh"
	refresh.tooltip_text = "List the cameras again (plug in or wake the iPhone first)."
	refresh.pressed.connect(_refresh_cameras)
	camera_row.add_child(refresh)
	camera_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_add_row(grid, "Camera", camera_row)

	_view_option = OptionButton.new()
	_view_option.add_item("Overhead (camera looks down at the table)")
	_view_option.add_item("Front (camera faces you)")
	_view_option.select(maxi(0, Paths.VIEWS.find(settings["view"])))
	_view_option.item_selected.connect(func(i): _change("view", Paths.VIEWS[i]))
	_add_row(grid, "Camera view", _view_option)

	var move_spin := SpinBox.new()
	move_spin.min_value = 0.1
	move_spin.max_value = 10.0
	move_spin.step = 0.1
	move_spin.value = settings["movement_sensitivity"]
	move_spin.suffix = "x"
	move_spin.tooltip_text = ("Multiplies wrist movement across the camera image (sideways and along the "
		+ "table): higher means less real movement moves the hands in Godot. Applies right away.")
	move_spin.value_changed.connect(func(v): _change("movement_sensitivity", v))
	_add_row(grid, "Wrist movement sensitivity", move_spin)
	_move_spin = move_spin

	var depth_spin := SpinBox.new()
	depth_spin.min_value = 0.1
	depth_spin.max_value = 10.0
	depth_spin.step = 0.1
	depth_spin.value = settings["depth_sensitivity"]
	depth_spin.suffix = "x"
	depth_spin.tooltip_text = ("Multiplies depth movement (toward or away from the camera): higher means "
		+ "less real movement moves the hands in Godot. Applies right away, even while the game runs.")
	depth_spin.value_changed.connect(func(v): _change("depth_sensitivity", v))
	_add_row(grid, "Depth sensitivity", depth_spin)
	_depth_spin = depth_spin

	var rotate_check := CheckBox.new()
	rotate_check.text = "Rotate the camera image 180° (arms enter from the bottom)"
	rotate_check.tooltip_text = ("The trackers expect your arms to come in from the TOP of the camera image "
		+ "(camera across the table, looking down at you). Turn this on only if your arms come in from the "
		+ "bottom (camera behind you). Leave it off otherwise, or the hands turn around. The Godot view is "
		+ "first-person either way. Applies the next time the tracker starts.")
	rotate_check.button_pressed = settings["rotate_180"]
	rotate_check.toggled.connect(func(on): _change("rotate_180", on))
	_add_row(grid, "", rotate_check)
	_rotate_check = rotate_check

	_preview_check = CheckBox.new()
	_preview_check.text = "Show the camera preview window"
	_preview_check.button_pressed = settings["preview"]
	_preview_check.toggled.connect(func(on): _change("preview", on))
	_add_row(grid, "", _preview_check)

	_port_spin = SpinBox.new()
	_port_spin.min_value = 1024
	_port_spin.max_value = 65535
	_port_spin.value = settings["port"]
	_port_spin.tooltip_text = "UDP port the tracker sends to. HandTracker nodes left at port 0 use this one."
	_port_spin.value_changed.connect(func(v): _change("port", int(v)))
	_add_row(grid, "UDP port", _port_spin)

	var buttons := HBoxContainer.new()
	_start_button = Button.new()
	_start_button.text = "Start tracking"
	_start_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_start_button.pressed.connect(start_tracker)
	buttons.add_child(_start_button)
	_stop_button = Button.new()
	_stop_button.text = "Stop"
	_stop_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_stop_button.pressed.connect(stop_tracker)
	buttons.add_child(_stop_button)
	_reset_button = Button.new()
	_reset_button.text = "Reset depth"
	_reset_button.tooltip_text = "Hold your hands at their resting height, then press this (or K in the running game)."
	_reset_button.pressed.connect(func():
		Paths.send_command(int(settings["port"]), "reset_depth")
		_say("Depth reset sent: hold your hands at their resting height."))
	buttons.add_child(_reset_button)
	var origin_button := Button.new()
	origin_button.text = "Forget origin"
	origin_button.tooltip_text = ("Forget the saved hand origin. In the game each hand sets a new one where it is "
		+ "first seen; press O there to set it by hand.")
	origin_button.pressed.connect(func():
		Paths.save_origin({})
		_say("Saved origin forgotten: the next game run sets a new one when your hands appear."))
	buttons.add_child(origin_button)
	_main.add_child(buttons)

	_main.add_child(HSeparator.new())
	var setup := HBoxContainer.new()
	_install_button = Button.new()
	_install_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_install_button.pressed.connect(func(): install(settings["tracker"]))
	setup.add_child(_install_button)
	_cancel_button = Button.new()
	_cancel_button.text = "Cancel"
	_cancel_button.pressed.connect(_cancel_setup)
	setup.add_child(_cancel_button)
	_main.add_child(setup)

	_mano_box = VBoxContainer.new()
	var mano_text := Label.new()
	mano_text.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	mano_text.text = ("WiLoR needs the MANO hand model, which you download yourself (free sign-up, "
		+ "non-commercial licence): sign up, open Download and get \"Models & Code\" "
		+ "(mano_v1_2.zip). Then choose that zip or the MANO_RIGHT.pkl inside it.")
	_mano_box.add_child(mano_text)
	var mano_buttons := HBoxContainer.new()
	var website := Button.new()
	website.text = "1. Open the MANO website"
	website.pressed.connect(func(): OS.shell_open(Paths.MANO_WEBSITE))
	mano_buttons.add_child(website)
	var choose := Button.new()
	choose.text = "2. Choose MANO file..."
	choose.pressed.connect(_choose_mano)
	mano_buttons.add_child(choose)
	_mano_box.add_child(mano_buttons)
	_main.add_child(_mano_box)

	_camera_box = VBoxContainer.new()
	_camera_box.visible = false
	var camera_text := Label.new()
	camera_text.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	camera_text.text = Paths.CAMERA_DENIED_HELP
	camera_text.modulate = Color(0.95, 0.75, 0.4)
	_camera_box.add_child(camera_text)
	var privacy := Button.new()
	privacy.text = "Open Camera privacy settings"
	privacy.pressed.connect(func(): OS.shell_open(Paths.CAMERA_PRIVACY_URL); _camera_box.visible = false)
	_camera_box.add_child(privacy)
	_main.add_child(_camera_box)

	var log_header := HBoxContainer.new()
	var log_label := Label.new()
	log_label.text = "Output"
	log_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	log_header.add_child(log_label)
	var clear := Button.new()
	clear.text = "Clear"
	clear.flat = true
	clear.pressed.connect(func(): _log_lines.clear(); _log.text = "")
	log_header.add_child(clear)
	var folder := Button.new()
	folder.text = "Open folder"
	folder.flat = true
	folder.tooltip_text = "Open the folder with the environments, weights and tracker.log."
	folder.pressed.connect(func():
		DirAccess.make_dir_recursive_absolute(Paths.runtime_dir())
		OS.shell_open(Paths.runtime_dir()))
	log_header.add_child(folder)
	_main.add_child(log_header)

	_log = TextEdit.new()
	_log.editable = false
	_log.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
	_log.custom_minimum_size = Vector2(0, 220)
	_log.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_main.add_child(_log)

	_file_dialog = EditorFileDialog.new()
	_file_dialog.access = EditorFileDialog.ACCESS_FILESYSTEM
	_file_dialog.file_mode = EditorFileDialog.FILE_MODE_OPEN_FILE
	_file_dialog.title = "Choose mano_v1_2.zip or MANO_RIGHT.pkl"
	_file_dialog.filters = PackedStringArray(["*.zip, *.pkl ; MANO download"])
	_file_dialog.file_selected.connect(func(path): install("wilor", path))
	add_child(_file_dialog)


func _add_row(grid: GridContainer, label_text: String, control: Control) -> void:
	var label := Label.new()
	label.text = label_text
	grid.add_child(label)
	control.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	grid.add_child(control)


func _change(key: String, value) -> void:
	# Start from the file: the running game may have changed other settings.
	settings = Paths.load_settings()
	settings[key] = value
	Paths.save_settings(settings)
	_settings_time = FileAccess.get_modified_time(Paths.settings_path())
	_update_ui()


## Show settings changed from the game's Settings panel.
func _reload_settings_if_changed() -> void:
	var changed := FileAccess.get_modified_time(Paths.settings_path())
	if changed == _settings_time:
		return
	_settings_time = changed
	settings = Paths.load_settings()
	_sync_controls()


## Make every control show the current settings.
func _sync_controls() -> void:
	_tracker_option.select(Paths.TRACKERS.find(settings["tracker"]))
	for i in _camera_option.item_count:
		if _camera_option.get_item_metadata(i) == settings["camera"]:
			_camera_option.select(i)
	_view_option.select(maxi(0, Paths.VIEWS.find(settings["view"])))
	_preview_check.set_pressed_no_signal(settings["preview"])
	_rotate_check.set_pressed_no_signal(settings["rotate_180"])
	_port_spin.set_value_no_signal(settings["port"])
	_move_spin.set_value_no_signal(settings["movement_sensitivity"])
	_depth_spin.set_value_no_signal(settings["depth_sensitivity"])


# --- Tracker ---

func start_tracker() -> void:
	var tracker: String = settings["tracker"]
	if Paths.install_state(tracker) != Paths.READY:
		_say("%s is not ready yet: press Install first." % Paths.TRACKER_NAMES[tracker])
		return
	if not Paths.running_tracker().is_empty() or _busy():
		_say("A tracker is already running.")
		return
	var command := Paths.tracker_command(tracker, settings["camera"], settings["view"],
		settings["preview"], settings["port"], "editor")
	_proc = TrackerProcess.new()
	if _proc.start(command[0], command[1]) != OK:
		_say("Could not start %s." % command[0])
		_proc = null
		return
	_process_kind = "tracker"
	_stop_requested_at = 0
	_camera_box.visible = false
	_say("Starting %s with camera %s..." % [Paths.TRACKER_NAMES[tracker], settings["camera"]])
	if tracker == "wilor":
		_say("WiLoR takes about 15 seconds to load (a minute the first time).")
	_update_ui()


func stop_tracker() -> void:
	if _process_kind == "tracker" and _proc and _proc.is_running():
		_proc.request_stop()
		_stop_requested_at = Time.get_ticks_msec()
		_say("Stopping...")
	else:
		var running := Paths.running_tracker()
		if not running.is_empty():
			Paths.stop_pid(int(running["pid"]))
			_say("Stopping the tracker started by the %s..." % running.get("owner", "game"))
	_update_ui()


func _busy() -> bool:
	return _proc != null and _proc.is_running()


# --- Install ---

func install(tracker: String, mano := "") -> void:
	if _busy():
		_say("Wait for the current task to finish, or stop it first.")
		return
	_setup_tracker = tracker
	_setup_queue.clear()
	var uv := Paths.find_uv()
	if uv == "":
		_say("Downloading uv (it installs Python and the packages) into the runtime folder...")
		DirAccess.make_dir_recursive_absolute(Paths.runtime_dir())
		_setup_queue.append(Paths.install_uv_command())
		_setup_queue.append(["@setup", mano])  # needs uv's path, known after the download
	else:
		_setup_queue.append(Paths.setup_command(uv, tracker, mano))
	_say("Installing %s. This downloads %s; keep the editor open." % [Paths.TRACKER_NAMES[tracker],
		"about 500 MB" if tracker == "mediapipe" else "about 4.5 GB (you can keep working meanwhile)"])
	_next_setup_step()


func _next_setup_step() -> void:
	if _setup_queue.is_empty():
		_proc = null
		_process_kind = ""
		_update_ui()
		return
	var command: Array = _setup_queue.pop_front()
	if command[0] == "@setup":
		var uv := Paths.find_uv()
		if uv == "":
			_say("ERROR: uv was not installed. See the output above.")
			_setup_queue.clear()
			_next_setup_step()
			return
		command = Paths.setup_command(uv, _setup_tracker, command[1])
	_proc = TrackerProcess.new()
	if _proc.start(command[0], command[1]) != OK:
		_say("ERROR: could not run %s." % command[0])
		_setup_queue.clear()
		_proc = null
		_process_kind = ""
		_update_ui()
		return
	_process_kind = "setup"
	_update_ui()


func _cancel_setup() -> void:
	if _process_kind == "setup" and _busy():
		_setup_queue.clear()
		_proc.request_stop()
		_stop_requested_at = Time.get_ticks_msec()
		_say("Cancelling...")


func _open_settings() -> void:
	var running := _process_kind == "tracker" and _busy() or not Paths.running_tracker().is_empty()
	_settings_page.open(settings["tracker"], running)
	_main.visible = false
	_settings_page.visible = true


func _choose_mano() -> void:
	_file_dialog.current_dir = OS.get_environment("HOME").path_join("Downloads")
	_file_dialog.popup_file_dialog()


# --- Cameras ---

func _refresh_cameras() -> void:
	_cameras.clear()
	var command := Paths.list_cameras_command()
	if not command.is_empty():
		var output := []
		OS.execute(command[0], command[1], output, true)
		for chunk in output:
			for line in str(chunk).split("\n"):
				if not line.begins_with("{"):
					continue
				var data = JSON.parse_string(line)
				if typeof(data) == TYPE_DICTIONARY:
					_cameras = data.get("cameras", [])
					if data.get("error"):
						_say("Camera list: %s" % data["error"])
	_camera_option.clear()
	_add_camera("Auto (prefers the iPhone)", "auto")
	_add_camera("iPhone (Continuity Camera)", "iphone")
	for camera in _cameras:
		if not camera.get("is_desk_view", false):
			_add_camera("%s (#%d)" % [camera["name"], camera["index"]], camera["name"])
	if command.is_empty():
		_camera_option.tooltip_text = "Install a tracker to list the cameras by name."
	var found := false
	for i in _camera_option.item_count:
		if _camera_option.get_item_metadata(i) == settings["camera"]:
			_camera_option.select(i)
			found = true
	if not found:
		_add_camera("%s (not connected)" % settings["camera"], settings["camera"])
		_camera_option.select(_camera_option.item_count - 1)


func _add_camera(text: String, value: String) -> void:
	_camera_option.add_item(text)
	_camera_option.set_item_metadata(_camera_option.item_count - 1, value)


# --- Updates ---

func _process(delta: float) -> void:
	if _proc:
		for line in _proc.poll():
			_say(line)
		if _stop_requested_at and _proc.is_running() \
				and Time.get_ticks_msec() - _stop_requested_at > STOP_TIMEOUT_MS:
			_say("It did not stop in time; killing it.")
			_proc.kill()
			_stop_requested_at = 0
		if not _proc.is_running():
			_finished(_proc.exit_code)
	_poll_timer -= delta
	if _poll_timer <= 0.0:
		_poll_timer = 1.0
		_tail_foreign_log()
		_reload_settings_if_changed()
		_update_ui()


func _finished(code: int) -> void:
	var kind := _process_kind
	_stop_requested_at = 0
	if kind == "setup":
		if code == 0 and not _setup_queue.is_empty():
			_next_setup_step()
			return
		_setup_queue.clear()
		if code == 0:
			_say("Install finished.")
			_refresh_cameras()
		elif code == 3:
			_say("Almost done: WiLoR needs the MANO file (see the buttons above the output).")
			_refresh_cameras()
		elif code == 130:
			_say("Install cancelled.")
		else:
			_say("Install failed (exit code %d). Press Install to try again; finished steps are kept." % code)
	elif kind == "tracker" and code != 0:
		_say("The tracker exited with code %d. See the output above." % code)
	_proc = null
	_process_kind = ""
	_update_ui()


## Show the output of a tracker that a running game started.
func _tail_foreign_log() -> void:
	if _process_kind == "tracker":
		return
	var running := Paths.running_tracker()
	if running.is_empty():
		_tail_pid = 0
		return
	var file := FileAccess.open(Paths.log_file(), FileAccess.READ)
	if file == null:
		return
	if _tail_pid != int(running["pid"]):
		_tail_pid = int(running["pid"])
		_tail_offset = 0
	if file.get_length() < _tail_offset:
		_tail_offset = 0
	file.seek(_tail_offset)
	var text := file.get_buffer(file.get_length() - _tail_offset).get_string_from_utf8()
	var end := text.rfind("\n")
	if end >= 0:
		for line in text.substr(0, end).split("\n"):
			_say(line)
		_tail_offset += text.substr(0, end + 1).to_utf8_buffer().size()


func _update_ui() -> void:
	if _status == null:
		return
	var tracker: String = settings["tracker"]
	var state := Paths.install_state(tracker)
	var running := Paths.running_tracker()
	var installing := _process_kind == "setup" and _busy()
	var mine := _process_kind == "tracker" and _busy()

	var text := ""
	if installing:
		text = "[color=#e0b050]●[/color] Installing %s..." % Paths.TRACKER_NAMES[_setup_tracker]
	elif not running.is_empty():
		var owner := "this editor" if running.get("owner") == "editor" else "the running game"
		text = "[color=#60d080]●[/color] %s is running (started by %s)" % [running.get("label", "Tracker"), owner]
	elif mine:
		text = "[color=#e0b050]●[/color] Starting..."
	else:
		text = "[color=#909090]●[/color] Not running"
	if _status.text != text:
		_status.text = text

	_tracker_state.text = Paths.state_text(state)
	_tracker_state.modulate = Color(0.55, 0.85, 0.6) if state == Paths.READY else Color(0.95, 0.75, 0.4)
	var tracking := mine or not running.is_empty()
	_start_button.disabled = tracking or installing or state != Paths.READY
	_stop_button.disabled = not tracking
	_reset_button.disabled = not tracking
	_tracker_option.disabled = tracking or installing
	_camera_option.disabled = tracking
	_view_option.disabled = tracking
	_preview_check.disabled = tracking
	_rotate_check.disabled = tracking
	_port_spin.editable = not tracking
	_install_button.disabled = installing or tracking
	_install_button.text = ("Install %s" if state != Paths.READY else "Reinstall / repair %s") \
		% Paths.TRACKER_NAMES[tracker]
	_cancel_button.visible = installing
	_mano_box.visible = tracker == "wilor" and state == Paths.NEEDS_MANO and not installing


func _say(line: String) -> void:
	if line.contains(Paths.CAMERA_DENIED_TEXT):
		_camera_box.visible = true
	_log_lines.append(line)
	if _log_lines.size() > MAX_LOG_LINES:
		_log_lines = _log_lines.slice(_log_lines.size() - MAX_LOG_LINES)
		_log.text = "\n".join(_log_lines)
	else:
		_log.text = line if _log.text == "" else _log.text + "\n" + line
	_log.scroll_vertical = _log.get_line_count()


## The editor is closing or the plugin was turned off.
func shutdown() -> void:
	if _busy():
		_setup_queue.clear()
		_proc.request_stop()
		var waited := Time.get_ticks_msec()
		# If it is still stopping, it finishes by itself: the launcher stops
		# the tracker when the editor's end of the pipe closes.
		while _proc.is_running() and Time.get_ticks_msec() - waited < 3000:
			_proc.poll()
			OS.delay_msec(50)
