extends Node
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
## With fit_camera on, the camera moves (keeping its angle) so the whole area
## the real camera sees fits on screen and the hands can't leave the view.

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

@export_group("Camera fit")
## Move the camera so the real camera's whole view fits on screen.
@export var fit_camera := true
## Extra room around the tracked area, in Godot units (about a hand's length).
@export var fit_margin := 1.0
## How far the hands may move toward or away from the real camera (depth),
## in Godot units, kept in view as well.
@export var fit_depth_range := 1.5
## Must match the tracker's camera view. "From dock" uses the Hand Tracking dock's.
@export_enum("From dock", "overhead", "front") var camera_view: String = "From dock"

var udp := PacketPeerUDP.new()
var _hands := {}
var _camera: Camera3D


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
		var hand := get_node_or_null(path) as Node3D
		if hand == null:
			push_warning("No %s hand at %s; its packets will be ignored." % [label, path])
			continue
		_hands[label] = HandState.new(hand)
		print("Controlling ", label, " hand: ", hand.name)

	if fit_camera and _camera:
		fit_camera_to_tracking()
		get_viewport().size_changed.connect(fit_camera_to_tracking)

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
	for state in _hands.values():
		state.node.position = state.node.position.lerp(state.target_position, weight)
		state.node.quaternion = state.node.quaternion.slerp(state.target_rotation, weight)


## The corners of the space the hands can reach: the real camera's image
## mapped around each hand's resting position, plus the depth range.
func tracking_corners() -> PackedVector3Array:
	var view_name := camera_view
	if view_name == "From dock":
		view_name = str(TrackerPaths.load_settings().get("view", "overhead"))
	var view := _view_basis()
	var corners := PackedVector3Array()
	for state in _hands.values():
		var parent := (state.node as Node3D).get_parent_node_3d()
		var to_global := parent.global_transform if parent else Transform3D.IDENTITY
		var rest: Vector3 = to_global * state.starting_position
		for sx in [-1.0, 1.0]:
			for sy in [-1.0, 1.0]:
				for depth in [-0.5 * fit_depth_range, fit_depth_range]:
					var right: float = sx * (IMAGE_HALF_WIDTH + fit_margin)
					var across: float = sy * (IMAGE_HALF_HEIGHT + fit_margin)
					# [right, up, forward] as the sender maps the image (see VIEWS in udp_sender.py).
					var user := [right, depth, across] if view_name == "overhead" else [right, across, -depth]
					corners.append(rest + _to_world(view, user) * POSITION_SCALE)
	return corners


## Moves the camera along its view direction, keeping its angle, until all
## tracking corners are on screen, centred on them.
func fit_camera_to_tracking() -> void:
	var corners := tracking_corners()
	if corners.is_empty() or _camera == null:
		return
	var center := Vector3.ZERO
	for c in corners:
		center += c
	center /= corners.size()
	var basis := _camera.global_basis.orthonormalized()
	var size := get_viewport().get_visible_rect().size
	var aspect := size.x / maxf(size.y, 1.0)
	var tan_v := tan(deg_to_rad(_camera.fov) * 0.5)
	var tan_h := tan_v * aspect
	if _camera.keep_aspect == Camera3D.KEEP_WIDTH:
		tan_h = tan_v
		tan_v = tan_h / aspect
	var distance := 0.0
	for c in corners:
		var q := c - center
		var ahead := q.dot(-basis.z)  # farther from the camera than the centre
		distance = maxf(distance, absf(q.dot(basis.x)) / tan_h - ahead)
		distance = maxf(distance, absf(q.dot(basis.y)) / tan_v - ahead)
	_camera.global_position = center + basis.z * distance
	_camera.far = maxf(_camera.far, distance * 3.0)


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

	var pos = data.get("position")
	if pos is Array and pos.size() == 3:
		state.target_position = state.starting_position + _to_world(view, pos) * POSITION_SCALE

	var raw_points = data.get("points")
	if not (raw_points is Array and raw_points.size() == 21):
		return
	var points := PackedVector3Array()
	for p in raw_points:
		if not (p is Array and p.size() == 3):
			return
		points.append(_to_world(view, p))
	var tracked: Basis = state.node.set_tracked_points(points)
	var parent := state.node.get_parent_node_3d() as Node3D
	if parent:
		tracked = parent.global_basis.orthonormalized().inverse() * tracked
	var rotation := Quaternion(tracked.orthonormalized())
	state.last_tracked_rotation = rotation
	state.has_tracked_rotation = true
	state.target_rotation = (rotation * state.offset).normalized()
