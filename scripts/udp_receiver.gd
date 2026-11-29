extends Node
signal pinch_updated(hand_label: String, distance: float)
signal curl_updated(hand_label: String, curls: Dictionary)
signal grasp_updated(hand_label: String, is_grasping: bool)

## Receives hand packets from python/udp_sender.py and drives the MANO hands.
## Each packet: {"hands": [{"handedness", "position", "orientation", "landmarks"}]}.
## Position and palm axes arrive egocentric ([right, up, forward] from the
## user's point of view) and are mapped onto the camera's level heading, so
## the hands move as the user sees their own hands.
## Press O to recenter: each hand's current pose becomes its resting pose.

const PORT = 5005
## Smooth hand movement; higher follows the tracker more tightly.
const SMOOTH_SPEED = 20.0
## Godot units per sender unit.
const POSITION_SCALE = 1.0

@export var left_hand_path: NodePath = ^"../MANO_LEFT"
@export var right_hand_path: NodePath = ^"../MANO_RIGHT"
## Enable if each model follows your other hand.
@export var swap_handedness := false
@export var base_depth: float = 4.694
@export var depth_scale: float = 1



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
	var last_valid_depth: float 

	func _init(hand: Node3D, base_depth: float) -> void:
		node = hand
		starting_position = hand.position
		starting_rotation = hand.quaternion
		target_position = starting_position
		target_rotation = starting_rotation
		last_valid_depth = base_depth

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
		_hands[label] = HandState.new(hand, base_depth)
		print("Controlling ", label, " hand: ", hand.name)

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
		if typeof(data) != TYPE_DICTIONARY or not (data.get("hands") is Array):
			continue

		var view := _view_basis()

		for hand_data in data["hands"]:
			if hand_data is Dictionary:
				_apply_hand(hand_data, view)

	var weight = 1.0 - exp(-SMOOTH_SPEED * delta)

	for state in _hands.values():
		state.node.position = state.node.position.lerp(state.target_position, weight)
		state.node.quaternion = state.node.quaternion.slerp(state.target_rotation, weight)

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

	# FINGER TRACKING
	var landmarks = data.get("landmarks")

	if landmarks is Array and landmarks.size() == 21:
		var points := PackedVector3Array()

		for p in landmarks:
			if not (p is Array and p.size() == 3):
				return

			points.append(Vector3(
				float(p[0]), float(p[1]), float(p[2])
			))

		state.node.set_landmarks(points)

		# Calculate individual finger curls.
		var curls := HandGesture.calculate_curls(points)

		if not curls.is_empty():
			curl_updated.emit(label, curls)

			# Check whether all five fingers meet their grasp thresholds.
			var is_grasping := HandGesture.detect_grasp(curls)

			# Share the grasp state with other scripts.
			grasp_updated.emit(label, is_grasping)

		# GRABBING
		var pinch_distance := points[4].distance_to(points[8])

		pinch_updated.emit(label, pinch_distance)

		var grabber: Node = state.node.find_child(
			"CubeGrab", true, false
		)

		if grabber != null:
			grabber.call("set_pinch_distance", pinch_distance)

	# WRIST ROTATION
	var orientation = data.get("orientation")

	if orientation is Dictionary:
		_apply_orientation(state, orientation, view)

	# MIXED REALITY POSITION ALIGNMENT
	var pos = data.get("position")

	if pos is Array and pos.size() == 3 and _camera != null:
		var hand := state.node as Node3D

		var viewport_size := get_viewport().get_visible_rect().size

		var screen_point := Vector2(
			1 - float(pos[0]),
			1 - float(pos[1]) 
		) * viewport_size

		if pos[2] != null:
			state.last_valid_depth = maxf(.5, base_depth + float(pos[2]) * depth_scale)
		
		var depth := state.last_valid_depth
	

		var world_wrist := _camera.project_position(
			screen_point, depth
		)

		var parent := hand.get_parent() as Node3D
		var target := parent.to_local(world_wrist) if parent != null else world_wrist

		var skeleton: Skeleton3D = state.node.skeleton

		if skeleton != null:
			var wrist_id := skeleton.find_bone("wrist")

			if wrist_id != -1:
				var wrist_local := hand.to_local(
					skeleton.to_global(
						skeleton.get_bone_global_pose(wrist_id).origin
					)
				)

				target -= Basis(state.target_rotation) * (
					wrist_local * hand.scale
				)

		state.target_position = target




func _apply_orientation(state: HandState, orientation: Dictionary, view: Basis) -> void:
	var axes: Array[Vector3] = []
	for key in ["x", "y", "z"]:
		var v = orientation.get(key)
		if not (v is Array and v.size() == 3):
			return
		axes.append(_to_world(view, v))
	var user_palm = Basis(axes[0], axes[1], axes[2]).orthonormalized()
	# Rotate the model so its palm axes line up with the user's.
	var model_palm: Basis = state.node.get_palm_basis()
	var tracked = Quaternion((user_palm * model_palm.inverse()).orthonormalized())
	state.last_tracked_rotation = tracked
	state.has_tracked_rotation = true
	state.target_rotation = (tracked * state.offset).normalized()
