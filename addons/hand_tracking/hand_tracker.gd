@icon("res://addons/hand_tracking/icon.svg")
class_name HandTracker
extends Node
## Receives tracked hands in any scene, and can start and stop the tracker.
##
## Drop it in a scene. When the scene runs it starts the tracker picked in the
## Hand Tracking dock (unless one is already running, for example from the
## dock) and stops it again when the game closes. Read the hands with
## get_hand() or the hand_updated signal. Each hand is a Dictionary:
## {"handedness": "Left" or "Right", "position": [right, up, forward],
##  "points": 21 x [right, up, forward] joints, wrist first, relative to the wrist}
## in the user's own point of view. Press the overlay key (F3) in the game to
## see the tracker's status.

const Paths = preload("res://addons/hand_tracking/tracker_paths.gd")
const TrackerProcess = preload("res://addons/hand_tracking/tracker_process.gd")
const Overlay = preload("res://addons/hand_tracking/hand_tracking_overlay.gd")
const MAX_LOG_LINES := 60

## Every packet: the list of hands in it.
signal packet_received(hands: Array)
## A hand arrived (each packet, for each hand in it).
signal hand_updated(handedness: String, hand: Dictionary)
## No packet for this hand for hand_timeout seconds.
signal hand_lost(handedness: String)
signal tracker_started
signal tracker_stopped(exit_code: int)

enum TrackerChoice { FROM_DOCK, MEDIAPIPE, WILOR }

## Which tracker to start. FROM_DOCK uses the one picked in the dock.
@export var tracker := TrackerChoice.FROM_DOCK
## Camera to use: empty for the dock's choice, or auto, iphone, a camera name or an index.
@export var camera := ""
## Start the tracker when the scene starts, unless one is already running.
@export var auto_start := true
## Keep the tracker running after the game closes, so the next run does not
## wait for it to load (useful with WiLoR). Stop it from the dock.
@export var keep_running_after_exit := false
## UDP port to listen on; 0 uses the dock's port (5005 by default).
@export var port := 0
## Multiplies depth movement (toward or away from the camera): higher needs
## less real movement. 0 uses the Hand Tracking dock's setting.
@export_range(0.0, 10.0, 0.1) var depth_sensitivity := 0.0
## Multiplies the wrist's movement across the camera image (left, right and
## along the table): higher needs less real movement. 0 uses the dock's setting.
@export_range(0.0, 10.0, 0.1) var movement_sensitivity := 0.0
## Seconds without packets before a hand counts as lost.
@export var hand_timeout := 0.5

## Key that resets the depth baseline (hold your hands at their resting
## height), like K in the tracker's preview window. KEY_NONE turns it off.
@export var reset_depth_key: Key = KEY_K
## Key that sets the origin: where each tracked hand is now becomes its
## resting spot in the scene. Saved, so it is kept for the next runs.
@export var origin_key: Key = KEY_O
## Set a hand's origin by itself the first time it is seen, if none is saved yet.
@export var auto_origin := true

@export_group("Overlay")
## Key that shows or hides the status overlay in the game.
@export var overlay_key: Key = KEY_F3
@export var overlay_visible_at_start := false

var log_lines := PackedStringArray()
## Packets received in the last second.
var packets_per_second := 0.0
## "", "starting", "running", "external" (started elsewhere), "stopped", "error: ..."
var status := ""

## A tracker this node's scene was running when it was left (change_scene),
## kept for a few seconds so the next scene's HandTracker takes it over
## instead of restarting it.
static var _handoff: TrackerProcess
static var _handoff_status := ""
static var _handoff_log := PackedStringArray()
static var _handoff_id := 0
const HANDOFF_SECONDS := 3.0

var _udp := PacketPeerUDP.new()
var _proc: TrackerProcess
var _hands := {}  # handedness -> Dictionary
var _seen_at := {}  # handedness -> msec
var _packet_count := 0
var _rate_timer := 0.0
var _overlay: CanvasLayer
var _settings := {}
var _external_check := 0.0
var _settings_check := 0.0
var _origin := {}  # label -> Vector3, raw tracker position at rest
var _last_raw := {}  # label -> Vector3
var _auto_packets := {}  # label -> packets seen while auto-setting the origin
const AUTO_ORIGIN_PACKETS := 8
var _settings_time := 0


func _ready() -> void:
	_settings = Paths.load_settings()
	_origin = Paths.load_origin()
	_settings_time = FileAccess.get_modified_time(Paths.settings_path())
	var listen_port := port if port > 0 else int(_settings["port"])
	var error := _udp.bind(listen_port, "127.0.0.1")
	if error != OK:
		_log("Could not listen on UDP port %d (error %d). Is another scene or program using it?" % [listen_port, error])
		push_warning("HandTracker: could not listen on UDP port %d." % listen_port)
	_overlay = Overlay.new()
	_overlay.tracker = self
	add_child(_overlay)
	_overlay.status_panel.visible = overlay_visible_at_start
	if _handoff and _handoff.is_running():
		_proc = _handoff
		status = _handoff_status
		log_lines = _handoff_log
		_handoff = null
		_log("Kept the tracker from the previous scene running.")
	elif auto_start:
		start_tracker()
	_apply_zoom.call_deferred()


func _unhandled_input(event: InputEvent) -> void:
	if not (event is InputEventKey and event.pressed and not event.echo):
		return
	if event.keycode == overlay_key:
		_overlay.toggle_status()
		get_viewport().set_input_as_handled()
	elif reset_depth_key != KEY_NONE and event.keycode == reset_depth_key:
		reset_depth()
		get_viewport().set_input_as_handled()
	elif origin_key != KEY_NONE and event.keycode == origin_key:
		calibrate_origin()  # not marked handled: scenes may also react (recenter)


## Where each tracked hand is now becomes its resting spot (the scene's
## starting position for that hand). Hold your hands where they should rest.
func calibrate_origin() -> void:
	var set_hands := []
	for label in _last_raw:
		if is_hand_tracked(label):
			_origin[label] = _last_raw[label]
			set_hands.append(label)
	if set_hands.is_empty():
		_log("Origin not set: no hand is tracked. Put your hands in view and press %s again." %
			OS.get_keycode_string(origin_key))
		return
	Paths.save_origin(_origin)
	_log("Origin set for %s hand." % " and ".join(set_hands).to_lower())


## A shared setting (tracker_paths.gd load_settings), as currently in use.
func get_setting(key: String):
	match key:
		"depth_sensitivity":
			if depth_sensitivity > 0.0:
				return depth_sensitivity
		"movement_sensitivity":
			if movement_sensitivity > 0.0:
				return movement_sensitivity
	return _settings.get(key)


## Change a shared setting from the game (the in-game Settings panel) and
## save it, so the dock and the next runs use it too.
func set_setting(key: String, value) -> void:
	if key == "depth_sensitivity":
		depth_sensitivity = 0.0  # the saved value applies from now on
	elif key == "movement_sensitivity":
		movement_sensitivity = 0.0
	_settings[key] = value
	var saved := Paths.load_settings()
	saved[key] = value
	Paths.save_settings(saved)
	_settings_time = FileAccess.get_modified_time(Paths.settings_path())
	if key == "view_zoom":
		_apply_zoom()


## Zoom the scene's camera in or out (narrower or wider field of view), so
## more or less of the space the hands move in fits on screen.
func _apply_zoom() -> void:
	var camera := get_viewport().get_camera_3d()
	if camera == null:
		return
	if not camera.has_meta("hand_tracking_base_fov"):
		camera.set_meta("hand_tracking_base_fov", camera.fov)
	var zoom := maxf(0.1, float(_settings.get("view_zoom", 1.0)))
	var base: float = camera.get_meta("hand_tracking_base_fov")
	camera.fov = clampf(rad_to_deg(2.0 * atan(tan(deg_to_rad(base) * 0.5) / zoom)), 1.0, 170.0)


## Forget the saved origin; each hand sets a new one when next seen.
func clear_origin() -> void:
	_origin.clear()
	_auto_packets.clear()
	Paths.save_origin(_origin)


## Reset the tracker's depth baseline: the hands' current height becomes the
## resting height. With MediaPipe this starts its 3-second calibration.
func reset_depth() -> void:
	Paths.send_command(port if port > 0 else int(_settings["port"]), "reset_depth")
	_log("Depth reset sent: hold your hands at their resting height.")


## The tracker this node would start: "mediapipe" or "wilor".
func tracker_name() -> String:
	match tracker:
		TrackerChoice.MEDIAPIPE:
			return "mediapipe"
		TrackerChoice.WILOR:
			return "wilor"
	return _settings.get("tracker", "mediapipe")


func start_tracker() -> void:
	if is_running():
		return
	var running := Paths.running_tracker()
	if not running.is_empty():
		status = "external"
		_log("Using the %s tracker already running (started by the %s)." % [running.get("label", ""),
			running.get("owner", "editor")])
		return
	var tracker_id := tracker_name()
	var state := Paths.install_state(tracker_id)
	if state != Paths.READY:
		status = "error: %s is not installed" % Paths.TRACKER_NAMES[tracker_id]
		_log("%s: %s. Open the Hand Tracking dock in the editor and press Install." % [
			Paths.TRACKER_NAMES[tracker_id], Paths.state_text(state)])
		push_warning("HandTracker: %s is not installed; use the Hand Tracking dock." % Paths.TRACKER_NAMES[tracker_id])
		return
	var cam := camera if camera != "" else str(_settings["camera"])
	var command := Paths.tracker_command(tracker_id, cam, _settings["view"], _settings["preview"],
		port if port > 0 else int(_settings["port"]), "game", keep_running_after_exit)
	_proc = TrackerProcess.new()
	if _proc.start(command[0], command[1]) != OK:
		status = "error: could not start the tracker"
		_log("Could not start %s." % command[0])
		_proc = null
		return
	status = "starting"
	_log("Starting %s (camera: %s)..." % [Paths.TRACKER_NAMES[tracker_id], cam])
	tracker_started.emit()


## Stops the tracker this node started (a tracker started by the dock keeps running).
func stop_tracker() -> void:
	if _proc and _proc.is_running():
		_proc.request_stop()
		_log("Stopping the tracker...")


## True while a tracker is running, whoever started it.
func is_running() -> bool:
	return (_proc != null and _proc.is_running()) or status == "external"


## The newest data for "Left" or "Right", or {} if that hand is not tracked now.
func get_hand(handedness: String) -> Dictionary:
	return _hands.get(handedness, {}) if is_hand_tracked(handedness) else {}


func is_hand_tracked(handedness: String) -> bool:
	return _seen_at.has(handedness) and Time.get_ticks_msec() - _seen_at[handedness] < hand_timeout * 1000.0


## A hand's 21 points as Vector3s (x right, y up, z forward), or [] if not tracked.
func get_points(handedness: String) -> PackedVector3Array:
	var points := PackedVector3Array()
	for p in get_hand(handedness).get("points", []):
		points.append(Vector3(p[0], p[1], p[2]))
	return points


func _process(delta: float) -> void:
	if _proc:
		for line in _proc.poll():
			_log(line)
			if line.contains(Paths.CAMERA_DENIED_TEXT):
				status = "error: camera not allowed"
				_log(Paths.CAMERA_DENIED_HELP)
				push_warning("HandTracker: " + Paths.CAMERA_DENIED_HELP)
		if not _proc.is_running():
			var code := _proc.exit_code
			_proc = null
			if code == 0:
				status = "stopped"
			elif status != "error: camera not allowed":
				status = "error: the tracker exited (code %d)" % code
			tracker_stopped.emit(code)
	elif status == "external":
		_external_check -= delta
		if _external_check <= 0.0:
			_external_check = 1.0
			if Paths.running_tracker().is_empty():
				status = "stopped"
				_log("The tracker was stopped.")

	# Pick up changes made in the dock while the game runs (depth sensitivity).
	_settings_check -= delta
	if _settings_check <= 0.0:
		_settings_check = 1.0
		var changed := FileAccess.get_modified_time(Paths.settings_path())
		if changed != _settings_time:
			_settings_time = changed
			_settings = Paths.load_settings()
			_apply_zoom()

	while _udp.get_available_packet_count() > 0:
		var data = JSON.parse_string(_udp.get_packet().get_string_from_utf8())
		if typeof(data) != TYPE_DICTIONARY or not (data.get("hands") is Array):
			continue
		_packet_count += 1
		if status == "starting":
			status = "running"
		var now := Time.get_ticks_msec()
		for hand in data["hands"]:
			if hand is Dictionary and hand.has("handedness"):
				var label := str(hand["handedness"])
				_apply_calibration(label, hand)
				_hands[label] = hand
				_seen_at[label] = now
				hand_updated.emit(label, hand)
		packet_received.emit(data["hands"])

	for label in _seen_at.keys():
		if Time.get_ticks_msec() - _seen_at[label] >= hand_timeout * 1000.0:
			_seen_at.erase(label)
			hand_lost.emit(label)

	_rate_timer += delta
	if _rate_timer >= 1.0:
		packets_per_second = _packet_count / _rate_timer
		_packet_count = 0
		_rate_timer = 0.0


## Applies the sensitivities to the wrist position. The depth part is [up]
## for an overhead camera and [forward] for one that faces the user; the other
## two are movement across the camera image.
func _apply_calibration(label: String, hand: Dictionary) -> void:
	var pos = hand.get("position")
	if not (pos is Array and pos.size() == 3):
		return
	var raw := Vector3(float(pos[0]), float(pos[1]), float(pos[2]))
	_last_raw[label] = raw
	if not _origin.has(label) or _auto_packets.has(label):
		if auto_origin:
			# Follow the hand for its first few packets (the first can be
			# noisy), then keep where it settled as its origin.
			_origin[label] = raw
			_auto_packets[label] = int(_auto_packets.get(label, 0)) + 1
			if _auto_packets[label] >= AUTO_ORIGIN_PACKETS:
				_auto_packets.erase(label)
				Paths.save_origin(_origin)
				_log("Origin set for %s hand where it was first seen (press %s to set it again)." % [
					label.to_lower(), OS.get_keycode_string(origin_key)])
	var origin: Vector3 = _origin.get(label, Vector3.ZERO)
	pos[0] = raw.x - origin.x
	pos[1] = raw.y - origin.y
	pos[2] = raw.z - origin.z
	var depth := depth_sensitivity if depth_sensitivity > 0.0 else float(_settings.get("depth_sensitivity", 1.0))
	var movement := movement_sensitivity if movement_sensitivity > 0.0 \
		else float(_settings.get("movement_sensitivity", 1.0))
	var depth_axis := 1 if str(_settings.get("view", "overhead")) == "overhead" else 2
	for i in 3:
		pos[i] = float(pos[i]) * (depth if i == depth_axis else movement)


func _log(line: String) -> void:
	log_lines.append(line)
	if log_lines.size() > MAX_LOG_LINES:
		log_lines = log_lines.slice(log_lines.size() - MAX_LOG_LINES)


func _exit_tree() -> void:
	_udp.close()
	if not (_proc and _proc.is_running()) or keep_running_after_exit:
		return
	var tree := get_tree()
	if tree == null:
		_proc.request_stop()  # the launcher stops the tracker cleanly
		return
	# Maybe a scene change: let the next scene's HandTracker take it over, and
	# stop it if none does. (When the game quits, the launcher stops it.)
	_handoff = _proc
	_handoff_status = status
	_handoff_log = log_lines
	_handoff_id += 1
	var id := _handoff_id
	tree.create_timer(HANDOFF_SECONDS).timeout.connect(func():
		if _handoff and _handoff_id == id:
			_handoff.request_stop()
			_handoff = null)
