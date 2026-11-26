extends Node3D
## Attach to a parent Node3D containing ONE imported hand GLB instance.
## Keep automatic retargeting disabled so MANO's rest axes are preserved.
##
## set_landmarks() poses the fingers from tracked landmarks. Each joint's
## target direction is split into a curl toward the palm and a sideways
## spread, both clamped to what a real joint can do, so noisy depth from the
## camera cannot bend fingers backward or sideways. Left and right rigs need
## no special handling.

@export var skeleton: Skeleton3D
## How quickly fingers follow the tracker; 0 applies poses immediately.
@export var finger_smoothing := 20.0
## Clamp joints to the ranges below. Disable to see raw tracking.
@export var limit_joints := true

const FINGER_BONES = [
	"index_1", "index_2", "index_3",
	"middle_1", "middle_2", "middle_3",
	"pinky_1", "pinky_2", "pinky_3",
	"ring_1", "ring_2", "ring_3",
	"thumb_1", "thumb_2", "thumb_3",
]
## Each finger's MANO bones and the MediaPipe landmarks of the joints they sit
## on, ending with the fingertip. Bone k aims along landmark k -> k + 1.
const CHAINS = [
	[["thumb_1", "thumb_2", "thumb_3"], [1, 2, 3, 4]],
	[["index_1", "index_2", "index_3"], [5, 6, 7, 8]],
	[["middle_1", "middle_2", "middle_3"], [9, 10, 11, 12]],
	[["ring_1", "ring_2", "ring_3"], [13, 14, 15, 16]],
	[["pinky_1", "pinky_2", "pinky_3"], [17, 18, 19, 20]],
]

## Per joint (base, middle, end): [min curl, max curl, max spread] in degrees.
## Curl is toward the palm; negative curl bends the finger back.
const FINGER_LIMITS = [[-20.0, 90.0, 25.0], [0.0, 110.0, 0.0], [-5.0, 80.0, 0.0]]
const THUMB_LIMITS = [[-30.0, 60.0, 50.0], [-10.0, 70.0, 25.0], [-20.0, 80.0, 15.0]]

var _bone_ids: Dictionary = {}
## Bone name -> direction of the segment it moves, in the bone's rest frame.
var _segment_dirs: Dictionary = {}
## Palm axes of the rest pose in skeleton space (see palm_axes()).
var _palm_rest := Basis.IDENTITY
## Unit vector from the back of the hand toward the palm, rest skeleton space.
var _palm_side := Vector3.DOWN
## Bone id -> target pose rotation from the latest landmarks.
var _targets: Dictionary = {}


func _ready() -> void:
	if skeleton == null:
		var candidates = find_children("*", "Skeleton3D", true, false)
		if candidates.size() == 1:
			skeleton = candidates[0] as Skeleton3D
	if skeleton == null:
		push_error("Assign the hand Skeleton3D, or put exactly one hand under this node.")
		return
	for bone_name in ["wrist"] + FINGER_BONES:
		var bone_id = skeleton.find_bone(bone_name)
		if bone_id == -1:
			push_error("MANO bone missing: " + bone_name)
			skeleton = null
			return
		_bone_ids[bone_name] = bone_id

	_palm_rest = palm_axes(_rest_position("wrist"), _rest_position("index_1"),
		_rest_position("middle_1"), _rest_position("pinky_1"))
	# The palm normal faces the back of a left hand but the palm of a right
	# one. The thumb sits on the palm side either way.
	var thumb := _rest_position("thumb_3") - _rest_position("wrist")
	_palm_side = _palm_rest.z if thumb.dot(_palm_rest.z) > 0.0 else -_palm_rest.z
	for chain in CHAINS:
		var bones: Array = chain[0]
		for k in range(bones.size()):
			var start := _rest_position(bones[k])
			# The last bone has no child joint; its segment continues the one before.
			var segment := (_rest_position(bones[k + 1]) - start) if k + 1 < bones.size() \
				else (start - _rest_position(bones[k - 1]))
			var rest_basis := skeleton.get_bone_global_rest(_bone_ids[bones[k]]).basis.orthonormalized()
			_segment_dirs[bones[k]] = (rest_basis.inverse() * segment).normalized()


func _process(delta: float) -> void:
	if skeleton == null or _targets.is_empty():
		return

	var weight := 1.0 if finger_smoothing <= 0.0 else 1.0 - exp(-finger_smoothing * delta)

	for bone_id in _targets:
		var current := skeleton.get_bone_pose_rotation(bone_id)
		var target: Quaternion = _targets[bone_id]

		skeleton.set_bone_pose_rotation(
			bone_id, current.slerp(target, weight)
		)

	# Prevent fingers from penetrating a held object.
	var grabber := skeleton.get_node_or_null(
		"HandCollision/CubeGrab"
	)

	if grabber != null:
		grabber.call("constrain_grip", skeleton)

## Palm axes as columns: x from the pinky knuckle toward the index knuckle,
## y from the wrist toward the fingers, z the palm normal. Built exactly like
## palm_axes() in python/udp_sender.py so tracked and model palms line up.
static func palm_axes(wrist: Vector3, index: Vector3, middle: Vector3, pinky: Vector3) -> Basis:
	var normal := (index - wrist).cross(pinky - wrist).normalized()
	var across := index - pinky
	across = (across - normal * across.dot(normal)).normalized()
	var along := normal.cross(across).normalized()
	if along.dot(middle - wrist) < 0.0:
		across = -across
		along = -along
	return Basis(across, along, normal)


## The rest palm axes in this node's local space, for aligning the whole hand.
func get_palm_basis() -> Basis:
	if skeleton == null:
		return Basis.IDENTITY
	var to_local := global_transform.affine_inverse() * skeleton.global_transform
	return (to_local.basis * _palm_rest).orthonormalized()


## Pose the fingers from 21 landmarks given in the tracked hand's palm axes
## (x across, y toward the fingers, z normal; wrist at the origin).
func set_landmarks(points: PackedVector3Array) -> void:
	if skeleton == null or points.size() != 21:
		return
	var wrist_global := skeleton.get_bone_global_rest(_bone_ids["wrist"]).basis.get_rotation_quaternion()
	for chain in CHAINS:
		var bones: Array = chain[0]
		var joints: Array = chain[1]
		var limits: Array = THUMB_LIMITS if bones[0] == "thumb_1" else FINGER_LIMITS
		var parent_global := wrist_global
		# Parent's rotation away from its rest pose; carries the palm side along.
		var parent_delta := Quaternion.IDENTITY
		for k in range(bones.size()):
			var target_dir: Vector3 = _palm_rest * (points[joints[k + 1]] - points[joints[k]])
			var bone_id: int = _bone_ids[bones[k]]
			var rest_local := skeleton.get_bone_rest(bone_id).basis.get_rotation_quaternion()
			var rest_global := skeleton.get_bone_global_rest(bone_id).basis.get_rotation_quaternion()
			var unposed := parent_global * rest_local
			var posed := unposed
			if target_dir.length() > 0.000001:
				var segment: Vector3 = _segment_dirs[bones[k]]
				var current_dir := (unposed * segment).normalized()
				var aim := _joint_aim(current_dir, parent_delta * _palm_side,
					target_dir.normalized(), limits[k])
				posed = Quaternion(current_dir, aim) * unposed
			_targets[bone_id] = (parent_global.inverse() * posed).normalized()
			parent_global = posed
			parent_delta = posed * rest_global.inverse()
	if finger_smoothing <= 0.0:
		_process(0.0)


## Where a bone should point: target split into curl toward palm_side and
## sideways spread relative to its unposed direction, each clamped to limit
## ([min curl, max curl, max spread] in degrees).
func _joint_aim(unposed_dir: Vector3, palm_side: Vector3, target: Vector3, limit: Array) -> Vector3:
	var toward_palm := palm_side - unposed_dir * palm_side.dot(unposed_dir)
	if toward_palm.length() < 0.000001:
		return target
	toward_palm = toward_palm.normalized()
	var sideways := unposed_dir.cross(toward_palm)
	var curl := atan2(target.dot(toward_palm), target.dot(unposed_dir))
	var spread := asin(clampf(target.dot(sideways), -1.0, 1.0))
	if limit_joints:
		curl = clampf(curl, deg_to_rad(limit[0]), deg_to_rad(limit[1]))
		spread = clampf(spread, -deg_to_rad(limit[2]), deg_to_rad(limit[2]))
	return ((unposed_dir * cos(curl) + toward_palm * sin(curl)) * cos(spread)
		+ sideways * sin(spread)).normalized()


func set_joint_axis_angle(bone_name: String, axis_angle: Vector3) -> void:
	# axis_angle = unit rotation axis * angle in RADIANS; this is not Euler XYZ.
	if skeleton == null or not _bone_ids.has(bone_name):
		return
	_targets.erase(_bone_ids[bone_name])
	var angle = axis_angle.length()
	var rotation = Quaternion.IDENTITY
	if angle > 0.000001:
		rotation = Quaternion(axis_angle / angle, angle)
	skeleton.set_bone_pose_rotation(_bone_ids[bone_name], rotation)


func set_mano_pose(pose: PackedFloat32Array) -> void:
	# Absolute, flat-hand-relative MANO pose: 15 axis-angle vectors = 45 values.
	# For a default MANO output with flat_hand_mean=False, first add hands_mean.
	if pose.size() != 45:
		push_error("Expected 45 MANO axis-angle values.")
		return
	for i in range(FINGER_BONES.size()):
		set_joint_axis_angle(FINGER_BONES[i], Vector3(pose[3 * i], pose[3 * i + 1], pose[3 * i + 2]))


func reset_hand() -> void:
	_targets.clear()
	if skeleton != null:
		skeleton.reset_bone_poses()


func _rest_position(bone_name: String) -> Vector3:
	return skeleton.get_bone_global_rest(_bone_ids[bone_name]).origin
