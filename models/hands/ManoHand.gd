extends Node3D
## Attach to a parent Node3D containing ONE imported hand GLB instance.
## Keep automatic retargeting disabled so MANO's rest axes are preserved.

@export var skeleton: Skeleton3D

const FINGER_BONES = [
	"index_1", "index_2", "index_3",
	"middle_1", "middle_2", "middle_3",
	"pinky_1", "pinky_2", "pinky_3",
	"ring_1", "ring_2", "ring_3",
	"thumb_1", "thumb_2", "thumb_3",
]

var _bone_ids: Dictionary = {}


func _ready() -> void:
	if skeleton == null:
		var candidates = find_children("*", "Skeleton3D", true, false)
		if candidates.size() == 1:
			skeleton = candidates[0] as Skeleton3D
	if skeleton == null:
		push_error("Assign the hand Skeleton3D, or put exactly one hand under this node.")
		return
	for bone_name in FINGER_BONES:
		var bone_id = skeleton.find_bone(bone_name)
		if bone_id == -1:
			push_error("MANO bone missing: " + bone_name)
			return
		_bone_ids[bone_name] = bone_id


func set_joint_axis_angle(bone_name: String, axis_angle: Vector3) -> void:
	if skeleton == null or not _bone_ids.has(bone_name):
		return

	# Right-hand rig is mirrored, so reverse the local joint rotation.
	if name == "MANO_RIGHT":
		axis_angle = -axis_angle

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
	if skeleton != null:
		skeleton.reset_bone_poses()
