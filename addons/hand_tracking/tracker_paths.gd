extends RefCounted
## Where the Hand Tracking plugin's files are, what is installed, which tracker
## is running, and the commands that start and install trackers. Shared by the
## editor dock and the HandTracker node.

const ADDON_RES := "res://addons/hand_tracking"
const TRACKERS := ["mediapipe", "wilor"]
const TRACKER_NAMES := {"mediapipe": "MediaPipe", "wilor": "WiLoR"}
const SENDERS := {"mediapipe": "udp_sender.py", "wilor": "wilor_sender.py"}
const VENVS := {"mediapipe": "mediapipe-venv", "wilor": "wilor-venv"}
const REQUIREMENTS := {"mediapipe": "requirements-mediapipe.txt", "wilor": "requirements-wilor.txt"}
const PYTHON_VERSIONS := {"mediapipe": "3.11", "wilor": "3.10"}
const READY_MARKER := ".hand-tracking-ready"
const MANO_WEBSITE := "https://mano.is.tue.mpg.de"
const DEFAULT_PORT := 5005
const VIEWS := ["overhead", "front"]
## Printed by OpenCV when macOS has not allowed this app to use the camera.
const CAMERA_DENIED_TEXT := "not authorized to capture video"
const CAMERA_PRIVACY_URL := "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera"
const CAMERA_DENIED_HELP := ("macOS has not let Godot use the camera. Allow Godot in System Settings > "
	+ "Privacy & Security > Camera (a prompt may also have appeared), then quit and reopen Godot and start again.")

## Install states.
const READY := "ready"
const MISSING := "missing"
const OUTDATED := "outdated"
const NEEDS_MANO := "needs_mano"


static func is_windows() -> bool:
	return OS.get_name() == "Windows"


## The addon folder on disk. HAND_TRACKING_HOME overrides it (needed in an
## exported game, where res:// is packed and has no real folder).
static func addon_dir() -> String:
	var home := OS.get_environment("HAND_TRACKING_HOME")
	if home != "":
		return home
	return ProjectSettings.globalize_path(ADDON_RES)


static func python_dir() -> String:
	return addon_dir().path_join("python")


static func runtime_dir() -> String:
	return addon_dir().path_join("runtime")


static func venv_python(tracker: String) -> String:
	var venv := runtime_dir().path_join(VENVS[tracker])
	return venv.path_join("Scripts/python.exe") if is_windows() else venv.path_join("bin/python")


static func mano_file() -> String:
	return runtime_dir().path_join("WiLoR/mano_data/MANO_RIGHT.pkl")


static func install_state(tracker: String) -> String:
	var marker := runtime_dir().path_join(VENVS[tracker]).path_join(READY_MARKER)
	if not FileAccess.file_exists(venv_python(tracker)) or not FileAccess.file_exists(marker):
		return MISSING
	var wanted := FileAccess.get_md5(python_dir().path_join(REQUIREMENTS[tracker]))
	if FileAccess.get_file_as_string(marker).strip_edges() != wanted:
		return OUTDATED
	if tracker == "wilor":
		if not FileAccess.file_exists(runtime_dir().path_join("WiLoR/pretrained_models/wilor_final.ckpt")):
			return MISSING
		if not FileAccess.file_exists(mano_file()):
			return NEEDS_MANO
	return READY


static func state_text(state: String) -> String:
	return {READY: "Ready", MISSING: "Not installed", OUTDATED: "Update needed (press Install)",
		NEEDS_MANO: "Needs the MANO file"}.get(state, state)



## Tweakable options of each tracker, shown on the dock's Settings page and
## passed to the tracker as command-line flags. "flag" is used when a bool is
## on ("flag_off" when it is off); other types add "flag value" when the value
## differs from the default.
const OPTIONS := {
	"mediapipe": [
		{"key": "num_hands", "label": "Hands to track", "type": "int", "default": 2, "min": 1, "max": 2,
			"flag": "--num-hands", "help": "1 is a little faster and never confuses your hands."},
		{"key": "fit", "label": "Finger fitting", "type": "enum", "default": "hybrid",
			"choices": ["hybrid", "direct", "model"], "flag": "--fit",
			"help": "hybrid: MediaPipe palm with fitted fingers (default). direct: MediaPipe's raw points. model: palm and fingers both fitted to the image."},
		{"key": "palm_refine", "label": "Palm refine (degrees)", "type": "float", "default": 15.0, "min": 0.0, "max": 45.0, "step": 1.0,
			"flag": "--palm-refine", "help": "hybrid: how far the image may fine-tune MediaPipe's palm rotation. 0 turns it off."},
		{"key": "mirror", "label": "Mirror the camera image", "type": "bool", "default": false, "flag": "--mirror",
			"help": "Flip the image before tracking, for a camera that mirrors."},
		{"key": "hand_profile", "label": "Remember my hand's proportions", "type": "bool", "default": true,
			"flag_off": "--no-hand-profile", "help": "Save your measured hand (runtime/hand_profile.json) and load it at the next start."},
		{"key": "calibrate", "label": "Calibrate depth at start", "type": "bool", "default": false, "flag": "--calibrate",
			"help": "Start the 3-second depth calibration as soon as the tracker starts (K does it later)."},
		{"key": "verbose", "label": "Log hand positions", "type": "bool", "default": false, "flag": "--verbose",
			"help": "Print each hand's position to the output (for debugging)."},
	],
	"wilor": [
		{"key": "max_hands", "label": "Hands to track", "type": "int", "default": 2, "min": 1, "max": 2,
			"flag": "--max-hands", "help": "1 is much faster"},
		{"key": "only_hand", "label": "Which hand", "type": "enum", "default": "any",
			"choices": ["any", "left", "right"], "flag": "--only-hand", "help": "Track only your left or right hand."},
		{"key": "fast", "label": "Fast mode", "type": "bool", "default": false, "flag": "--fast",
			"help": "Skip five of the model's 32 blocks: about 10% faster, slightly less accurate. The first start converts the model again (about a minute)."},
		{"key": "neural_engine", "label": "Use the Neural Engine (Core ML)", "type": "bool", "default": true,
			"flag_off": "--no-coreml", "help": "Run the model on the Mac's Neural Engine (about 1.5x faster than the GPU). macOS only."},
		{"key": "fp32", "label": "Full precision", "type": "bool", "default": false, "flag": "--fp32",
			"help": "32-bit instead of 16-bit maths: slower, rarely more accurate."},
		{"key": "device", "label": "Device for the rest", "type": "enum", "default": "auto",
			"choices": ["auto", "mps", "cpu"], "flag": "--device",
			"help": "Where the parts outside the Neural Engine run: auto, mps (GPU) or cpu."},
		{"key": "detect_every", "label": "Detect hands every N frames", "type": "int", "default": 3, "min": 1, "max": 10,
			"flag": "--detect-every", "help": "Higher is faster but notices new or lost hands later."},
		{"key": "detect_size", "label": "Detector image size", "type": "int", "default": 640, "min": 256, "max": 1280, "step": 32,
			"flag": "--detect-size", "help": "Smaller is faster but misses small or distant hands."},
	],
}


# --- Settings shared by the dock and HandTracker (per user, not committed) ---

static func settings_path() -> String:
	return runtime_dir().path_join("settings.cfg")


static func load_settings() -> Dictionary:
	var settings := {"tracker": "mediapipe", "camera": "auto", "view": "overhead",
		"preview": true, "port": DEFAULT_PORT, "rotate_180": false, "depth_sensitivity": 1.0, "view_zoom": 1.0,
		"movement_sensitivity": 1.0}
	var config := ConfigFile.new()
	if config.load(settings_path()) == OK:
		for key in settings:
			settings[key] = config.get_value("tracker", key, settings[key])
	if not settings["tracker"] in TRACKERS:
		settings["tracker"] = "mediapipe"
	return settings


## The tracker's options from the Settings page, with defaults filled in.
static func load_options(tracker: String) -> Dictionary:
	var values := {}
	var config := ConfigFile.new()
	var loaded := config.load(settings_path()) == OK
	for option in OPTIONS[tracker]:
		values[option["key"]] = config.get_value(tracker, option["key"], option["default"]) if loaded else option["default"]
	return values


static func save_options(tracker: String, values: Dictionary) -> void:
	DirAccess.make_dir_recursive_absolute(runtime_dir())
	_ensure_gdignore()
	var config := ConfigFile.new()
	config.load(settings_path())
	if config.has_section(tracker):
		config.erase_section(tracker)
	for key in values:
		config.set_value(tracker, key, values[key])
	config.save(settings_path())


## Command-line flags for the tracker's options.
static func option_args(tracker: String) -> PackedStringArray:
	var args := PackedStringArray()
	var values := load_options(tracker)
	for option in OPTIONS[tracker]:
		var value = values[option["key"]]
		if option["type"] == "bool":
			if value and option.has("flag"):
				args.append(option["flag"])
			elif not value and option.has("flag_off"):
				args.append(option["flag_off"])
		elif value != option["default"]:
			args.append_array([option["flag"], str(value)])
	return args


## Each hand's origin: the raw tracker position that counts as "at rest"
## (label -> Vector3). Saved per computer, so it survives restarts.
static func load_origin() -> Dictionary:
	var config := ConfigFile.new()
	var origin := {}
	if config.load(settings_path()) == OK and config.has_section("origin"):
		for label in config.get_section_keys("origin"):
			origin[label] = config.get_value("origin", label)
	return origin


static func save_origin(origin: Dictionary) -> void:
	DirAccess.make_dir_recursive_absolute(runtime_dir())
	_ensure_gdignore()
	var config := ConfigFile.new()
	config.load(settings_path())
	if config.has_section("origin"):
		config.erase_section("origin")
	for label in origin:
		config.set_value("origin", label, origin[label])
	config.save(settings_path())


static func save_settings(settings: Dictionary) -> void:
	DirAccess.make_dir_recursive_absolute(runtime_dir())
	_ensure_gdignore()
	var config := ConfigFile.new()
	config.load(settings_path())  # keep each tracker's options
	for key in settings:
		config.set_value("tracker", key, settings[key])
	config.save(settings_path())


static func _ensure_gdignore() -> void:
	var path := runtime_dir().path_join(".gdignore")
	if not FileAccess.file_exists(path):
		FileAccess.open(path, FileAccess.WRITE)


# --- The running tracker (written by python/launcher.py) ---

static func state_file() -> String:
	return runtime_dir().path_join("tracker.json")


static func log_file() -> String:
	return runtime_dir().path_join("tracker.log")


## The running tracker's launcher info ({pid, label, owner, ...}), or {}.
static func running_tracker() -> Dictionary:
	if not FileAccess.file_exists(state_file()):
		return {}
	var data = JSON.parse_string(FileAccess.get_file_as_string(state_file()))
	if typeof(data) != TYPE_DICTIONARY or not data.has("pid"):
		return {}
	if not pid_alive(int(data["pid"])):
		DirAccess.remove_absolute(state_file())  # left behind by a crash
		return {}
	return data


## Works for any process, not only ones this Godot started.
static func pid_alive(pid: int) -> bool:
	if pid <= 0:
		return false
	if is_windows():
		var out := []
		OS.execute("tasklist", ["/FI", "PID eq %d" % pid, "/NH"], out)
		return out.size() > 0 and str(out[0]).contains(str(pid))
	return OS.execute("/bin/kill", ["-0", str(pid)]) == 0


## Ask a tracker that another Godot process started to stop cleanly.
static func stop_pid(pid: int) -> void:
	if is_windows():
		OS.kill(pid)
	else:
		OS.execute("/bin/kill", ["-TERM", str(pid)])


## Ask the running tracker to reset its depth baseline (what K does in its
## preview window). The trackers listen for commands on their port + 1.
static func send_command(port: int, command: String) -> void:
	var peer := PacketPeerUDP.new()
	peer.connect_to_host("127.0.0.1", port + 1)
	peer.put_packet(command.to_utf8_buffer())
	peer.close()


# --- Commands ---

## [program, arguments] that start a tracker through python/launcher.py.
static func tracker_command(tracker: String, camera: String, view: String, preview: bool,
		port: int, owner: String, detach := false) -> Array:
	var args := PackedStringArray([python_dir().path_join("launcher.py"),
		"--label", TRACKER_NAMES[tracker], "--owner", owner])
	if detach:
		args.append("--detach")
	args.append_array(["--", SENDERS[tracker], "--camera", camera if camera != "" else "auto",
		"--view", view, "--port", str(port)])
	if not preview:
		args.append("--no-preview")
	if load_settings().get("rotate_180", false):
		args.append("--rotate-180")
	args.append_array(option_args(tracker))
	return [venv_python(tracker), args]


## [program, arguments] that print the cameras as JSON, or [] when no
## tracker environment is installed yet.
static func list_cameras_command() -> Array:
	for tracker in TRACKERS:
		if FileAccess.file_exists(venv_python(tracker)):
			return [venv_python(tracker), PackedStringArray([python_dir().path_join("list_cameras.py")])]
	return []


## uv, the tool that installs Python and the packages, or "" if not found.
## The editor started from Finder has almost no PATH, so look in the usual places.
static func find_uv() -> String:
	var exe := "uv.exe" if is_windows() else "uv"
	var home := OS.get_environment("USERPROFILE" if is_windows() else "HOME")
	var places := [runtime_dir().path_join("bin"), home.path_join(".local/bin"),
		home.path_join(".cargo/bin"), "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"]
	for dir in OS.get_environment("PATH").split(";" if is_windows() else ":", false):
		places.append(dir)
	for dir in places:
		var path: String = dir.path_join(exe)
		if FileAccess.file_exists(path):
			return path
	return ""


## [program, arguments] that download uv into runtime/bin.
static func install_uv_command() -> Array:
	var bin := runtime_dir().path_join("bin")
	if is_windows():
		return ["powershell", PackedStringArray(["-NoProfile", "-ExecutionPolicy", "ByPass", "-Command",
			"$env:UV_INSTALL_DIR='%s'; $env:UV_NO_MODIFY_PATH='1'; irm https://astral.sh/uv/install.ps1 | iex" % bin])]
	return ["/bin/sh", PackedStringArray(["-c",
		"curl -LsSf https://astral.sh/uv/install.sh | env UV_INSTALL_DIR='%s' UV_NO_MODIFY_PATH=1 sh" % bin])]


## [program, arguments] that install a tracker (python/setup_env.py).
static func setup_command(uv: String, tracker: String, mano := "") -> Array:
	var args := PackedStringArray(["run", "--no-project", "--python", "3.11",
		python_dir().path_join("setup_env.py"), tracker, "--uv", uv, "--stdin-control"])
	if mano != "":
		args.append_array(["--mano", mano])
	return [uv, args]
