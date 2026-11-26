extends Node

@export var cube: RigidBody3D

@export var pinch_threshold := 0.45
@export var release_threshold := 0.60
@export var grab_distance := 0.20
@export var tracking_timeout_ms := 800
@export var release_delay_ms := 200

var release_started := -1
var pinch_distance := INF
var last_seen := -10000

var holding := false
var grab_offset := Transform3D.IDENTITY
var saved_layer := 0
var saved_mask := 0


# RECEIVE PINCH DATA

func set_pinch_distance(distance: float) -> void:
	pinch_distance = distance
	last_seen = Time.get_ticks_msec()

	if holding and distance >= release_threshold:
		if release_started == -1:
			release_started = last_seen
	else:
		release_started = -1


# UPDATE INTERACTION

func _physics_process(_delta: float) -> void:
	if cube == null:
		return

	if Time.get_ticks_msec() - last_seen > tracking_timeout_ms:
		if holding:
			release_cube()
		return

	var index_tip := get_parent().get_node_or_null(
		"index_3_Collider"
	) as AnimatableBody3D

	var thumb_tip := get_parent().get_node_or_null(
		"thumb_3_Collider"
	) as AnimatableBody3D

	var palm := get_parent().get_node_or_null(
		"PalmCollider"
	) as AnimatableBody3D

	if index_tip == null or thumb_tip == null or palm == null:
		return

	var pinch_center := get_tip(index_tip).lerp(
		get_tip(thumb_tip), 0.5
	)

	var hand_transform := palm.global_transform

	if holding:
		if release_started != -1 and \
			last_seen - release_started >= release_delay_ms:
			release_cube()
		else:
			cube.global_transform = hand_transform * grab_offset

	elif pinch_distance <= pinch_threshold:
		if is_near_cube(pinch_center):
			grab_cube(hand_transform, pinch_center)


# FINGERTIP POSITION

func get_tip(body: AnimatableBody3D) -> Vector3:
	var collider := body.get_child(0) as CollisionShape3D
	var capsule := collider.shape as CapsuleShape3D

	return body.global_position + (
		body.global_basis.y.normalized() *
		capsule.height * 0.5
	)


# CHECK DISTANCE FROM CUBE

func is_near_cube(point: Vector3) -> bool:
	var collider := cube.get_node_or_null(
		"CollisionShape3D"
	) as CollisionShape3D

	if collider == null:
		return false

	var box := collider.shape as BoxShape3D

	if box == null:
		return false

	var half_size := box.size * 0.5
	var local_point := collider.to_local(point)

	var closest := local_point.clamp(
		-half_size, half_size
	)

	return point.distance_to(
		collider.to_global(closest)
	) <= grab_distance


# GRAB OBJECT

func grab_cube(
	hand_transform: Transform3D,
	pinch_center: Vector3
) -> void:

	holding = true
	release_started = -1

	saved_layer = cube.collision_layer
	saved_mask = cube.collision_mask

	cube.linear_velocity = Vector3.ZERO
	cube.angular_velocity = Vector3.ZERO

	cube.freeze = true
	cube.collision_layer = 0
	cube.collision_mask = 0

	snap_to_fingers(pinch_center)

	grab_offset = hand_transform.affine_inverse() * cube.global_transform

	print("Cube grabbed")


# ALIGN CUBE WITH FINGERS

func snap_to_fingers(point: Vector3) -> void:
	var collider := cube.get_node_or_null(
		"CollisionShape3D"
	) as CollisionShape3D

	if collider == null:
		return

	var correction := point - collider.global_position

	cube.global_position += correction


# RELEASE OBJECT

func release_cube() -> void:
	holding = false
	release_started = -1

	cube.collision_layer = saved_layer
	cube.collision_mask = saved_mask

	cube.freeze = false
	cube.sleeping = false

	print("Cube released")


# COLLISION-AWARE GRIP

func constrain_grip(skeleton: Skeleton3D) -> void:
	if not holding or cube == null:
		return

	var cube_shape := cube.get_node_or_null(
		"CollisionShape3D"
	) as CollisionShape3D

	if cube_shape == null:
		return

	var box := cube_shape.shape as BoxShape3D

	if box == null:
		return

	skeleton.force_update_all_bone_transforms()

	var wrist_id := skeleton.find_bone("wrist")

	if wrist_id == -1:
		return

	var palm_local: Transform3D = get_parent().get("palm_local")

	var palm_pose := skeleton.global_transform * (
		skeleton.get_bone_global_pose(wrist_id)
	) * palm_local

	palm_pose.basis = palm_pose.basis.orthonormalized()

	var box_pose := palm_pose * grab_offset * cube_shape.transform
	var box_inverse := box_pose.affine_inverse()
	var half_size := box.size * 0.5

	for finger in ["thumb", "index"]:
		constrain_finger(
			skeleton, finger, box_inverse, half_size
		)


func constrain_finger(
	skeleton: Skeleton3D,
	finger: String,
	box_inverse: Transform3D,
	half_size: Vector3
) -> void:

	var segments: Array[Dictionary] = []
	var desired: Dictionary = {}
	var resting: Dictionary = {}

	var all_colliders: Array = get_parent().get("colliders")

	for segment in all_colliders:
		var body: AnimatableBody3D = segment["body"]

		if not String(body.name).begins_with(finger + "_"):
			continue

		var id: int = segment["bone_id"]

		segments.append(segment)

		desired[id] = skeleton.get_bone_pose_rotation(id)

		resting[id] = skeleton.get_bone_rest(
			id
		).basis.get_rotation_quaternion()

	if segments.is_empty():
		return

	var best_score := finger_overlap(
		skeleton, segments, box_inverse, half_size
	)

	if best_score <= 0.00001:
		return

	var best_blend := 0.0

	for step in range(1, 9):
		var blend := float(step) / 8.0

		apply_grip_blend(
			skeleton, desired, resting, blend
		)

		var score := finger_overlap(
			skeleton, segments, box_inverse, half_size
		)

		if score <= 0.00001:
			return

		if score < best_score:
			best_score = score
			best_blend = blend

	apply_grip_blend(
		skeleton, desired, resting, best_blend
	)


func apply_grip_blend(
	skeleton: Skeleton3D,
	desired: Dictionary,
	resting: Dictionary,
	blend: float
) -> void:

	for id in desired:
		var target: Quaternion = desired[id]
		var rest: Quaternion = resting[id]

		skeleton.set_bone_pose_rotation(
			id, target.slerp(rest, blend)
		)

	skeleton.force_update_all_bone_transforms()


func finger_overlap(
	skeleton: Skeleton3D,
	segments: Array[Dictionary],
	box_inverse: Transform3D,
	half_size: Vector3
) -> float:

	var overlap := 0.0

	for segment in segments:
		var body: AnimatableBody3D = segment["body"]
		var collision := body.get_child(0) as CollisionShape3D
		var capsule := collision.shape as CapsuleShape3D

		var pose := skeleton.global_transform * (
			skeleton.get_bone_global_pose(segment["bone_id"])
		)

		var start := pose.origin
		var endpoint: Vector3 = segment["endpoint"]
		var end := pose * endpoint

		var center := (start + end) * 0.5
		var direction := (end - start).normalized()

		var half_line := maxf(
			capsule.height * 0.5 - capsule.radius, 0.0
		)

		for i in range(7):
			var t := float(i) / 6.0

			var sample := center + direction * lerpf(
				-half_line, half_line, t
			)

			var local_point := box_inverse * sample

			var distance := box_distance(
				local_point, half_size
			)

			overlap += maxf(
				capsule.radius - distance, 0.0
			)

	return overlap


func box_distance(
	point: Vector3,
	half_size: Vector3
) -> float:

	var q := point.abs() - half_size

	var outside := Vector3(
		maxf(q.x, 0.0),
		maxf(q.y, 0.0),
		maxf(q.z, 0.0)
	)

	var inside := minf(
		maxf(q.x, maxf(q.y, q.z)), 0.0
	)

	return outside.length() + inside
