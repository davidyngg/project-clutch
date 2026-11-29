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


# --- Settings shared by the dock and HandTracker (per user, not committed) ---

static func settings_path() -> String:
	return runtime_dir().path_join("settings.cfg")


static func load_settings() -> Dictionary:
	var settings := {"tracker": "mediapipe", "camera": "auto", "view": "overhead",
		"preview": true, "port": DEFAULT_PORT}
	var config := ConfigFile.new()
	if config.load(settings_path()) == OK:
		for key in settings:
			settings[key] = config.get_value("tracker", key, settings[key])
	if not settings["tracker"] in TRACKERS:
		settings["tracker"] = "mediapipe"
	return settings


static func save_settings(settings: Dictionary) -> void:
	DirAccess.make_dir_recursive_absolute(runtime_dir())
	_ensure_gdignore()
	var config := ConfigFile.new()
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
