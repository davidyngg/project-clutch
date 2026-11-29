extends Node
## Thumb-index gap in palm lengths for each packet (see HandGesture.pinch_distance).
signal pinch_updated(hand_label: String, distance: float)
## How curled each finger is, 0 (straight) to 1 (see HandGesture.calculate_curls).
signal curl_updated(hand_label: String, curls: Dictionary)
## Whether the hand is a fist (all five fingers curled, see HandGesture.detect_grasp).
signal grasp_updated(hand_label: String, is_grasping: bool)
## Drives the MANO hands from the tracked hands: from a HandTracker node
## (addons/hand_tracking) when hand_tracker is set, otherwise by listening
## for the tracker's UDP packets itself.
## Each packet: {"hands": [{"handedness", "position", "points"}]}.
## Position and the 21 hand points arrive egocentric ([right, up, forward]
## from the user's point of view) and are mapped onto the camera's level
## heading, so the hands move as the user sees their own hands. Each hand
## model turns its palm to match the tracked palm and aims its fingers along
## the tracked finger segments (see ManoHand.gd).
## Press O to recenter: each hand's current pose becomes its resting pose.
## With fit_to_view on, the hands' sideways movement is scaled so the whole
## area the real camera sees fits in the Godot camera's view (at any window
## size), so the hands can't leave the screen. The camera itself is not moved,
## and depth (toward or away from the real camera) is not scaled: set its
## sensitivity in the Hand Tracking dock.

const PORT = 5005
## Smooth hand movement; higher follows the tracker more tightly.
const SMOOTH_SPEED = 20.0
## Godot units per sender unit.
const POSITION_SCALE = 1.0
## Sender units the real camera's image spans, from the image centre to its
## edges (IMAGE_SCALE_X / 2 and IMAGE_SCALE_Y / 2 in udp_sender.py).
const IMAGE_HALF_WIDTH = 4.0
const IMAGE_HALF_HEIGHT = 3.0
const TrackerPaths = preload("res://addons/hand_tracking/tracker_paths.gd")

@export var left_hand_path: NodePath = ^"../MANO_LEFT"
@export var right_hand_path: NodePath = ^"../MANO_RIGHT"
## Enable if each model follows your other hand.
@export var swap_handedness := false
## A HandTracker to take the hands from (it also starts and stops the tracker).
@export var hand_tracker: Node
## Show each hand model only while that hand is tracked, so a scene shows
## whichever hands the tracker is set to follow (one, the other, or both).
@export var hide_untracked_hands := false
## Seconds without data before an untracked hand is hidden.
@export var untracked_timeout := 0.5

@export_group("Fit to view")
## Scale the hands' sideways movement down so the real camera's whole view
## fits on screen (off by default: it makes the hands move much less).
@export var fit_to_view := false
## Screen space kept free around the edges, as a fraction of the view
## (room for the hand models themselves).
@export_range(0.0, 0.4) var fit_margin := 0.12
## How far the hands may move toward or away from the real camera (depth),
## in Godot units, kept in view as well.
@export var fit_depth_range := 0.5
## Must match the tracker's camera view. "From dock" uses the Hand Tracking dock's.
@export_enum("From dock", "overhead", "front") var camera_view: String = "From dock"

var udp := PacketPeerUDP.new()
var _hands := {}
var _camera: Camera3D
## Godot units per sender unit for sideways hand movement (set by fit_to_view).
var position_scale := POSITION_SCALE
var _view_name := "overhead"


class HandState:
	var node  # ManoHand.gd instance
	var starting_position: Vector3
	var starting_rotation: Quaternion
	var target_position: Vector3
	var target_rotation: Quaternion
	## Applied after tracking; set by recentering (O).
	var offset := Quaternion.IDENTITY
	var last_tracked_rotation := Quaternion.IDENTITY
	var has_tracked_rotation := false
	var last_seen_ms := -100000

	func _init(hand: Node3D) -> void:
		node = hand
		starting_position = hand.position
		starting_rotation = hand.quaternion
		target_position = starting_position
		target_rotation = starting_rotation

	func recenter() -> void:
		target_position = starting_position
		if has_tracked_rotation:
			offset = last_tracked_rotation.inverse() * starting_rotation
		target_rotation = starting_rotation


func _ready() -> void:
	_camera = get_viewport().get_camera_3d()
	for label in ["Left", "Right"]:
		var path: NodePath = left_hand_path if label == "Left" else right_hand_path
		if path.is_empty():
			continue  # this scene uses only the other hand
		var hand := get_node_or_null(path) as Node3D
		if hand == null:
			push_warning("No %s hand at %s; its packets will be ignored." % [label, path])
			continue
		_hands[label] = HandState.new(hand)
		print("Controlling ", label, " hand: ", hand.name)

	_view_name = camera_view
	if _view_name == "From dock":
		_view_name = str(TrackerPaths.load_settings().get("view", "overhead"))
	if fit_to_view and _camera:
		fit_to_camera_view()
		get_viewport().size_changed.connect(fit_to_camera_view)

	if hand_tracker:
		hand_tracker.packet_received.connect(_on_hands)
		print("Taking hands from ", hand_tracker.name)
		return
	var error = udp.bind(PORT)
	if error == OK:
		print("Godot UDP receiver listening on port ", PORT)
	else:
		push_error("Failed to bind UDP port: " + str(error))


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo and event.keycode == KEY_O:
		for state in _hands.values():
			state.recenter()
		print("Hands recentered")


func _process(delta: float) -> void:
	while udp.get_available_packet_count() > 0:
		var data = JSON.parse_string(udp.get_packet().get_string_from_utf8())
		if typeof(data) == TYPE_DICTIONARY and data.get("hands") is Array:
			_on_hands(data["hands"])

	var weight = 1.0 - exp(-SMOOTH_SPEED * delta)
	if hide_untracked_hands:
		var now := Time.get_ticks_msec()
		for state in _hands.values():
			state.node.visible = now - state.last_seen_ms < untracked_timeout * 1000.0
	for state in _hands.values():
		state.node.position = state.node.position.lerp(state.target_position, weight)
		state.node.quaternion = state.node.quaternion.slerp(state.target_rotation, weight)


## The corners of the space the hands can reach at a given position scale:
## the real camera's image mapped around each hand's resting position, plus
## the depth range.
func tracking_corners(scale: float, with_depth := true) -> PackedVector3Array:
	var view := _view_basis()
	var corners := PackedVector3Array()
	for state in _hands.values():
		var parent := (state.node as Node3D).get_parent_node_3d()
		var to_global := parent.global_transform if parent else Transform3D.IDENTITY
		var rest: Vector3 = to_global * state.starting_position
		for sx in [-1.0, 1.0]:
			for sy in [-1.0, 1.0]:
				for depth in ([-0.5 * fit_depth_range, fit_depth_range] if with_depth else [0.0]):
					var right: float = sx * IMAGE_HALF_WIDTH * scale
					var across: float = sy * IMAGE_HALF_HEIGHT * scale
					# [right, up, forward] as the sender maps the image (see VIEWS in udp_sender.py).
					var user := [right, depth, across] if _view_name == "overhead" else [right, across, -depth]
					corners.append(rest + _to_world(view, user))
	return corners


func _corners_fit(scale: float, screen: Rect2, with_depth := true) -> bool:
	for c in tracking_corners(scale, with_depth):
		if _camera.is_position_behind(c) or not screen.has_point(_camera.unproject_position(c)):
			return false
	return true


## Picks the largest position scale at which every corner of the tracked
## area is on screen. Uses the current window size, so it is redone whenever
## the window is resized.
func fit_to_camera_view() -> void:
	if _camera == null or _hands.is_empty():
		return
	var size := get_viewport().get_visible_rect().size
	var screen := Rect2(Vector2.ZERO, size).grow_individual(
		-size.x * fit_margin, -size.y * fit_margin, -size.x * fit_margin, -size.y * fit_margin)
	var with_depth := _corners_fit(0.001, screen, true)
	if not with_depth:
		push_warning("Fit Depth Range does not fit on screen; fitting the sideways movement only.")
	var low := 0.0
	var high := POSITION_SCALE * 4.0
	if _corners_fit(high, screen, with_depth):
		low = high
	else:
		for i in 30:
			var mid := (low + high) * 0.5
			if _corners_fit(mid, screen, with_depth):
				low = mid
			else:
				high = mid
	if low <= 0.0:
		push_warning("The hands' resting positions are off screen; not scaling their movement.")
		return
	position_scale = low
	print("Hand movement scaled to %.3f so the camera view fits on screen (%dx%d)." % [low, size.x, size.y])


func _emit_gestures(label: String, points: PackedVector3Array) -> void:
	pinch_updated.emit(label, HandGesture.pinch_distance(points))
	var curls := HandGesture.calculate_curls(points)
	if not curls.is_empty():
		curl_updated.emit(label, curls)
		grasp_updated.emit(label, HandGesture.detect_grasp(curls))


func _on_hands(hands: Array) -> void:
	var view := _view_basis()
	for hand_data in hands:
		if hand_data is Dictionary:
			_apply_hand(hand_data, view)


## Columns: the camera's level right, world up and level forward.
func _view_basis() -> Basis:
	var right := Vector3.RIGHT
	if _camera:
		right = _camera.global_basis.x
		right.y = 0.0
		right = right.normalized() if right.length() > 0.001 else Vector3.RIGHT
	var up := Vector3.UP
	return Basis(right, up, up.cross(right))


## [right, up, forward] components to a world-space vector.
static func _to_world(view: Basis, v: Array) -> Vector3:
	return view.x * float(v[0]) + view.y * float(v[1]) + view.z * float(v[2])


func _apply_hand(data: Dictionary, view: Basis) -> void:
	var label = str(data.get("handedness", ""))
	if swap_handedness:
		label = {"Left": "Right", "Right": "Left"}.get(label, label)
	if not _hands.has(label):
		return
	var state: HandState = _hands[label]
	state.last_seen_ms = Time.get_ticks_msec()

	var pos = data.get("position")
	if pos is Array and pos.size() == 3:
		# Depth is [up] seen from overhead and [forward] seen from the front;
		# only the other two follow the fit-to-view scale.
		var depth_axis := 1 if _view_name == "overhead" else 2
		var scaled := []
		for i in 3:
			scaled.append(float(pos[i]) * (POSITION_SCALE if i == depth_axis else position_scale))
		state.target_position = state.starting_position + _to_world(view, scaled)

	var raw_points = data.get("points")
	if not (raw_points is Array and raw_points.size() == 21):
		return
	var points := PackedVector3Array()
	var user_points := PackedVector3Array()
	for p in raw_points:
		if not (p is Array and p.size() == 3):
			return
		points.append(_to_world(view, p))
		user_points.append(Vector3(float(p[0]), float(p[1]), float(p[2])))
	_emit_gestures(label, user_points)
	var tracked: Basis = state.node.set_tracked_points(points)
	var parent := state.node.get_parent_node_3d() as Node3D
	if parent:
		tracked = parent.global_basis.orthonormalized().inverse() * tracked
	var rotation := Quaternion(tracked.orthonormalized())
	state.last_tracked_rotation = rotation
	state.has_tracked_rotation = true
	state.target_rotation = (rotation * state.offset).normalized()
