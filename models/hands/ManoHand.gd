extends Node3D
## Poses one MANO hand from 21 tracked hand points (MediaPipe joint order).
## Attach to a parent Node3D containing ONE imported hand GLB instance.
## Keep automatic retargeting disabled so MANO's rest axes are preserved.
##
## set_tracked_points() takes the tracked joints in world axes and returns the
## rotation that lines the model's palm up with the tracked palm (the caller
## applies it, with smoothing, to this node). Each finger bone is then turned
## so it points where the matching tracked segment points, relative to that
## palm. The middle and end joints of the fingers are hinges: they only bend
## toward the palm (or slightly back), never sideways. Base joints bend and
## spread within real ranges. Left and right rigs need no special handling.

@export var skeleton: Skeleton3D
## How quickly fingers follow the tracker; 0 applies poses immediately.
@export var finger_smoothing := 30.0
## Clamp joints to the ranges below. Disable to see raw tracking.
@export var limit_joints := true
## Stretch the model's fingers and thumb to the tracked hand's proportions:
## each finger (and the thumb) gets the tracked length from its base to its
## tip, measured to the tip of the model's mesh, and bends where yours does
## as nearly as that allows. Only the first two segments stretch; fingertips
## keep MANO's shape. Off: MANO's own proportions.
@export var match_proportions := true
## Debug overlay, drawn on top of the mesh; press L in the game to cycle.
## Bones vs tracking: the model's bones (orange) against where tracking says
## each segment should point, at the model's bone lengths (green).
## Plus raw landmarks: also the tracked hand at the user's proportions (cyan).
@export_enum("Off", "Bones vs tracking", "Plus raw landmarks") var debug_overlay: int = 0

const OVERLAY_MODES = ["off", "bones vs tracking", "plus raw landmarks"]
const PALM_OUTLINE = [0, 5, 9, 13, 17, 0]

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
## Palm joints (MediaPipe index -> MANO bone) used to orient the whole hand.
const PALM_JOINTS = {0: "wrist", 5: "index_1", 9: "middle_1", 13: "ring_1", 17: "pinky_1"}

## Per joint (base, middle, end): [min bend, max bend, max spread] in degrees.
## Bend is toward the palm; negative bends the finger back. A max spread of 0
## makes the joint a hinge (real middle and end finger joints are).
const FINGER_LIMITS = [[-35.0, 100.0, 30.0], [-5.0, 120.0, 0.0], [-15.0, 95.0, 0.0]]
## The thumb's joints are not simple hinges in MANO's rest frame; only stop
## it from folding back absurdly far.
const THUMB_LIMITS = [[-80.0, 100.0, 90.0], [-50.0, 100.0, 90.0], [-50.0, 100.0, 90.0]]
## Most a finger may turn about its own length at the knuckle (degrees), to
## bend in the plane the tracked finger bends in.
const MAX_TWIST = 30.0
## match_proportions: each segment stays within this range of MANO's own
## length (tracked / MANO), and follows the tracked length by this share per
## update, so a noisy frame cannot change the hand.
const PROPORTION_RANGE := Vector2(0.8, 1.5)
const PROPORTION_FOLLOW := 0.05
## Pinch contact. MANO's proportions differ from the user's, so aiming each
## bone the tracked way leaves a gap where the user's thumb touches a
## fingertip. When the tracked thumb tip is within CONTACT_NONE palm lengths
## of a tracked fingertip, the thumb is bent toward the model's fingertip,
## fully from CONTACT_FULL; at most CONTACT_MAX_DEGREES per thumb joint.
const CONTACT_FULL := 0.12
const CONTACT_NONE := 0.28
const CONTACT_MAX_DEGREES := 50.0
## Make pinches close on the model (see CONTACT_FULL).
@export var pinch_contact := true

var _bone_ids: Dictionary = {}
## Bone name -> direction of the segment it moves, in the bone's rest frame.
var _segment_dirs: Dictionary = {}
## Bone name -> rest length of the segment it moves (fingertips estimated).
var _segment_lengths: Dictionary = {}
## Bone name -> the segment's rest length, and its current stretch (tracked /
## rest, see match_proportions).
var _rest_lengths: Dictionary = {}
var _length_ratios: Dictionary = {}
## Chain's first bone name -> how far the mesh reaches past the last joint
## along the last segment (the model's real fingertip), skeleton units.
var _mesh_tips: Dictionary = {}
## Bone name -> how far (radians, toward the palm) its segment is already bent
## in the rest pose: from the palm's plane for the base joints, from the
## segment before for the others. Joint limits count from straight.
var _rest_bends: Dictionary = {}
## Unit vector from the back of the hand toward the palm, rest skeleton space.
var _palm_side := Vector3.DOWN
## Rest palm axes (see palm_axes()) in skeleton space.
var _palm_rest := Basis.IDENTITY
var _palm_length := 1.0
## Bone id -> target pose rotation from the latest points.
var _targets: Dictionary = {}
## Latest tracked points in rest skeleton axes (wrist at the origin, in units
## of the tracked palm length), for the overlay.
var _last_points := PackedVector3Array()
var _overlay_mesh: ImmediateMesh
var _skeleton_to_self := Transform3D.IDENTITY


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

	var rest := {}
	for joint in PALM_JOINTS:
		rest[joint] = _rest_position(PALM_JOINTS[joint])
	_palm_rest = palm_axes(rest[0], rest[5], rest[9], rest[13], rest[17])
	_palm_length = (rest[9] - rest[0]).length()
	# The thumb sits on the palm side of the palm plane.
	var thumb := _rest_position("thumb_3") - _rest_position("wrist")
	_palm_side = _palm_rest.z if thumb.dot(_palm_rest.z) > 0.0 else -_palm_rest.z
	for chain in CHAINS:
		var bones: Array = chain[0]
		var previous_pitch := 0.0
		for k in range(bones.size()):
			var start := _rest_position(bones[k])
			# The last bone has no child joint; its segment continues the one before.
			var segment := (_rest_position(bones[k + 1]) - start) if k + 1 < bones.size() \
				else (start - _rest_position(bones[k - 1]))
			var rest_basis := skeleton.get_bone_global_rest(_bone_ids[bones[k]]).basis.orthonormalized()
			_segment_dirs[bones[k]] = (rest_basis.inverse() * segment).normalized()
			# No bone marks the fingertip; assume the last segment is 80% of the one before.
			_segment_lengths[bones[k]] = segment.length() * (1.0 if k + 1 < bones.size() else 0.8)
			_rest_lengths[bones[k]] = _segment_lengths[bones[k]]
			var pitch := asin(clampf(segment.normalized().dot(_palm_side), -1.0, 1.0))
			_rest_bends[bones[k]] = pitch if k == 0 else pitch - previous_pitch
			previous_pitch = pitch
	_measure_mesh_tips()
	_create_overlay()


## How far each chain's mesh reaches past its last joint (see _mesh_tips),
## from the rest-pose vertices skinned mostly to the chain's last bone.
## Falls back to the estimated tip (_segment_lengths) without a skinned mesh.
func _measure_mesh_tips() -> void:
	for chain in CHAINS:
		var bones: Array = chain[0]
		_mesh_tips[bones[0]] = float(_segment_lengths[bones[2]])
	var meshes := find_children("*", "MeshInstance3D", true, false)
	if meshes.is_empty():
		return
	var mesh_instance := meshes[0] as MeshInstance3D
	var skin: Skin = mesh_instance.skin
	if skin == null or mesh_instance.mesh == null:
		return
	var arrays: Array = mesh_instance.mesh.surface_get_arrays(0)
	var vertices: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	var vertex_bones: PackedInt32Array = arrays[Mesh.ARRAY_BONES]
	var weights: PackedFloat32Array = arrays[Mesh.ARRAY_WEIGHTS]
	if vertices.is_empty() or vertex_bones.size() != weights.size():
		return
	var per := vertex_bones.size() / vertices.size()
	# Skin bind index -> (skeleton bone, bind-space -> skeleton-space at rest).
	var bind_bone := {}
	var bind_to_skeleton := {}
	for b in range(skin.get_bind_count()):
		var bone := skin.get_bind_bone(b)
		if skin.get_bind_name(b) != &"":
			bone = skeleton.find_bone(skin.get_bind_name(b))
		if bone < 0:
			continue
		bind_bone[b] = bone
		bind_to_skeleton[b] = skeleton.get_bone_global_rest(bone) * skin.get_bind_pose(b)
	var reach := {}
	for chain in CHAINS:
		var bones: Array = chain[0]
		reach[_bone_ids[bones[2]]] = [bones, -INF]
	for v in range(vertices.size()):
		var dominant := -1
		var most := 0.0
		for k in range(per):
			if weights[v * per + k] > most:
				most = weights[v * per + k]
				dominant = vertex_bones[v * per + k]
		if not bind_bone.has(dominant) or not reach.has(bind_bone[dominant]):
			continue
		var entry: Array = reach[bind_bone[dominant]]
		var bones: Array = entry[0]
		var joint := _rest_position(bones[2])
		var direction := (joint - _rest_position(bones[1])).normalized()
		var p: Vector3 = bind_to_skeleton[dominant] * vertices[v]
		entry[1] = maxf(float(entry[1]), (p - joint).dot(direction))
	for bone_id in reach:
		var entry: Array = reach[bone_id]
		if float(entry[1]) > 0.0:
			_mesh_tips[entry[0][0]] = float(entry[1])


func _process(delta: float) -> void:
	if skeleton == null:
		return
	var weight := 1.0 if finger_smoothing <= 0.0 else 1.0 - exp(-finger_smoothing * delta)
	for bone_id in _targets:
		var current := skeleton.get_bone_pose_rotation(bone_id)
		var target: Quaternion = _targets[bone_id]
		skeleton.set_bone_pose_rotation(bone_id, current.slerp(target, weight))
	_draw_overlay()


func _input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo and event.keycode == KEY_L:
		debug_overlay = (debug_overlay + 1) % OVERLAY_MODES.size()
		print(name, " debug overlay: ", OVERLAY_MODES[debug_overlay])


## Palm axes as columns: y from the wrist toward the knuckles (their average,
## so one noisy knuckle cannot swing the hand), x across the knuckles toward
## the index finger, z = x cross y. Built the same way for the model and the
## tracked hand, so the rotation between them is proper for either hand.
static func palm_axes(wrist: Vector3, index: Vector3, middle: Vector3, ring: Vector3, pinky: Vector3) -> Basis:
	var along := ((index + middle + ring + pinky) * 0.25 - wrist).normalized()
	var across := index - pinky
	across = (across - along * across.dot(along)).normalized()
	return Basis(across, along, across.cross(along))


## Pose the hand from 21 tracked points in world axes (any scale and origin).
## Returns the global rotation that lines this hand's palm up with the tracked
## palm; the caller applies it to this node (it may smooth it first). The
## fingers are posed relative to that rotation, so smoothing the node's
## rotation cannot bend them.
func set_tracked_points(points: PackedVector3Array) -> Basis:
	if skeleton == null or points.size() != 21:
		return global_basis.orthonormalized()
	var tracked_palm := palm_axes(points[0], points[5], points[9], points[13], points[17])
	# Rotation taking rest skeleton axes to world axes for the tracked pose.
	var skeleton_to_world := tracked_palm * _palm_rest.inverse()
	var to_skeleton := skeleton_to_world.inverse()
	var palm_length := maxf((points[9] - points[0]).length(), 0.000001)
	var local := PackedVector3Array()
	local.resize(21)
	for i in range(21):
		local[i] = to_skeleton * (points[i] - points[0]) / palm_length
	_pose_fingers(local)
	# This node's global rotation: skeleton_to_world, minus the fixed rotation
	# from this node to the skeleton inside the imported scene.
	var self_to_skeleton := (global_transform.affine_inverse() * skeleton.global_transform).basis.orthonormalized()
	return skeleton_to_world * self_to_skeleton.inverse()


## Pose the fingers from 21 points in rest skeleton axes (wrist at the origin).
func _pose_fingers(points: PackedVector3Array) -> void:
	_last_points = points
	_match_proportions(points)
	var wrist_global := skeleton.get_bone_global_rest(_bone_ids["wrist"]).basis.get_rotation_quaternion()
	# Each chain's global bone rotations, for the pinch contact.
	var posed_chains := []
	var chain_posed := []
	for chain in CHAINS:
		var bones: Array = chain[0]
		var joints: Array = chain[1]
		var limits: Array = THUMB_LIMITS if bones[0] == "thumb_1" else FINGER_LIMITS
		var parent_global := wrist_global
		# Parent's rotation away from its rest pose; carries the palm side along.
		var parent_delta := Quaternion.IDENTITY
		var is_thumb: bool = bones[0] == "thumb_1"
		# Axis the tracked finger bends about (see _bend_axis()).
		var bend_axis := Vector3.ZERO if is_thumb else _bend_axis(points, joints)
		# Direction the previous segment ended up pointing.
		var parent_dir := Vector3.ZERO
		for k in range(bones.size()):
			var target_dir: Vector3 = points[joints[k + 1]] - points[joints[k]]
			var bone_id: int = _bone_ids[bones[k]]
			var rest_local := skeleton.get_bone_rest(bone_id).basis.get_rotation_quaternion()
			var rest_global := skeleton.get_bone_global_rest(bone_id).basis.get_rotation_quaternion()
			var unposed := parent_global * rest_local
			var posed := unposed
			if target_dir.length() > 0.000001:
				var segment: Vector3 = _segment_dirs[bones[k]]
				var current_dir := (unposed * segment).normalized()
				# Base joints bend from where the rest pose points them;
				# the others from where the segment before them points, so
				# MANO's slightly bent rest fingers count as bent.
				var reference := current_dir if k == 0 else parent_dir
				var aim := _joint_aim(reference, parent_delta * _palm_side,
					target_dir.normalized(), limits[k], _rest_bends[bones[k]] if k == 0 else 0.0)
				posed = Quaternion(current_dir, aim) * unposed
				if k == 0 and bend_axis != Vector3.ZERO:
					# Turn the finger about its own length so it bends in
					# the same plane as the tracked finger.
					var carried := ((posed * rest_global.inverse()) * _palm_side)
					carried = (carried - aim * carried.dot(aim)).normalized()
					var wanted := bend_axis.cross(aim).normalized()
					var twist := clampf(carried.signed_angle_to(wanted, aim),
						-deg_to_rad(MAX_TWIST), deg_to_rad(MAX_TWIST))
					posed = Quaternion(aim, twist) * posed
			_targets[bone_id] = (parent_global.inverse() * posed).normalized()
			parent_dir = (posed * Vector3(_segment_dirs[bones[k]])).normalized()
			parent_global = posed
			parent_delta = posed * rest_global.inverse()
			chain_posed.append(posed)
		posed_chains.append(chain_posed)
		chain_posed = []
	if pinch_contact:
		_close_pinch(points, posed_chains, wrist_global)
	if finger_smoothing <= 0.0:
		_process(0.0)


## Stretch each finger's first two segments (see match_proportions) by
## moving the next joint along its bone: together with the mesh's own tip
## they make the tracked base-to-tip length, split between the two in the
## tracked proportion. points: rest skeleton axes, in palm lengths.
func _match_proportions(points: PackedVector3Array) -> void:
	if not match_proportions:
		_length_ratios.clear()
	for chain in CHAINS:
		var bones: Array = chain[0]
		var joints: Array = chain[1]
		var tracked := []
		for k in range(3):
			tracked.append((points[joints[k + 1]] - points[joints[k]]).length() * _palm_length)
		var first_two: float = tracked[0] + tracked[1]
		var available: float = tracked[0] + tracked[1] + tracked[2] - float(_mesh_tips[bones[0]])
		for k in range(bones.size() - 1):
			var ratio := 1.0
			if match_proportions and first_two > 0.000001:
				var wanted: float = available * float(tracked[k]) / first_two
				var measured := clampf(wanted / float(_rest_lengths[bones[k]]),
					PROPORTION_RANGE.x, PROPORTION_RANGE.y)
				ratio = lerpf(float(_length_ratios.get(bones[k], measured)), measured, PROPORTION_FOLLOW)
				_length_ratios[bones[k]] = ratio
			var child: int = _bone_ids[bones[k + 1]]
			skeleton.set_bone_pose_position(child, skeleton.get_bone_rest(child).origin * ratio)
			_segment_lengths[bones[k]] = float(_rest_lengths[bones[k]]) * ratio


## Joint positions (skeleton space) of a chain posed with these global bone
## rotations: each bone's start, then the fingertip.
func _chain_points(bones: Array, posed: Array) -> PackedVector3Array:
	var out := PackedVector3Array()
	var p := _rest_position(bones[0])
	out.append(p)
	for k in range(bones.size()):
		p += (posed[k] as Quaternion) * Vector3(_segment_dirs[bones[k]]) * float(_segment_lengths[bones[k]])
		out.append(p)
	return out


## Bend the model's thumb toward the fingertip the tracked thumb is touching
## (see CONTACT_FULL). posed_chains: each chain's global bone rotations, in
## CHAINS order.
func _close_pinch(points: PackedVector3Array, posed_chains: Array, wrist_global: Quaternion) -> void:
	var best := -1
	var gap := INF
	for c in range(1, CHAINS.size()):
		var d := (points[4] - points[CHAINS[c][1][3]]).length()
		if d < gap:
			gap = d
			best = c
	var weight := clampf((CONTACT_NONE - gap) / (CONTACT_NONE - CONTACT_FULL), 0.0, 1.0)
	if best < 0 or weight <= 0.0:
		return
	weight = weight * weight * (3.0 - 2.0 * weight)
	var thumb_bones: Array = CHAINS[0][0]
	var finger_bones: Array = CHAINS[best][0]
	var finger := _chain_points(finger_bones, posed_chains[best])
	var target := finger[finger.size() - 1]
	var posed: Array = posed_chains[0].duplicate()
	# Cyclic coordinate descent from the end joint back: turn each joint so
	# the thumb tip swings toward the target.
	for _iteration in range(4):
		for k in range(thumb_bones.size() - 1, -1, -1):
			var joints := _chain_points(thumb_bones, posed)
			var to_tip := joints[joints.size() - 1] - joints[k]
			var to_target := target - joints[k]
			if to_tip.length() < 0.000001 or to_target.length() < 0.000001:
				continue
			var turn := Quaternion(to_tip.normalized(), to_target.normalized())
			for j in range(k, thumb_bones.size()):
				posed[j] = (turn * (posed[j] as Quaternion)).normalized()
	# Blend toward that by the contact weight, limited per joint.
	var parent := wrist_global
	for k in range(thumb_bones.size()):
		var original: Quaternion = posed_chains[0][k]
		var reached: Quaternion = posed[k]
		var angle := original.angle_to(reached)
		var amount := weight
		if angle > deg_to_rad(CONTACT_MAX_DEGREES):
			amount *= deg_to_rad(CONTACT_MAX_DEGREES) / angle
		var blended := original.slerp(reached, amount).normalized()
		_targets[_bone_ids[thumb_bones[k]]] = (parent.inverse() * blended).normalized()
		parent = blended


## Axis a tracked finger bends about, in the points' axes: across the finger,
## so that bending toward the palm turns the finger's direction d into
## bend_axis.cross(d). From the finger's own bend when it is bent, else from
## the palm's normal. Zero if the finger points straight out of the palm.
func _bend_axis(points: PackedVector3Array, joints: Array) -> Vector3:
	var d0: Vector3 = (points[joints[1]] - points[joints[0]]).normalized()
	var d1: Vector3 = (points[joints[2]] - points[joints[1]]).normalized()
	var d2: Vector3 = (points[joints[3]] - points[joints[2]]).normalized()
	var axis := d0.cross(_palm_side) + d0.cross(d1 + d2)
	return axis.normalized() if axis.length() > 0.05 else Vector3.ZERO


## Where a bone should point: the target split into a bend toward palm_side
## and a sideways spread, both relative to the bone's unposed direction and
## clamped to limit ([min bend, max bend, max spread] in degrees, the bends
## counted from straight; rest_bend says how bent the unposed bone already
## is). A max spread of 0 is a hinge: the sideways part is dropped.
func _joint_aim(unposed_dir: Vector3, palm_side: Vector3, target: Vector3, limit: Array,
		rest_bend: float) -> Vector3:
	if not limit_joints:
		return target
	var toward_palm := palm_side - unposed_dir * palm_side.dot(unposed_dir)
	if toward_palm.length() < 0.000001:
		return target
	toward_palm = toward_palm.normalized()
	var sideways := unposed_dir.cross(toward_palm)
	var bend := atan2(target.dot(toward_palm), target.dot(unposed_dir))
	var spread := asin(clampf(target.dot(sideways), -1.0, 1.0))
	var max_spread := deg_to_rad(limit[2])
	bend = clampf(bend, deg_to_rad(limit[0]) - rest_bend, deg_to_rad(limit[1]) - rest_bend)
	spread = clampf(spread, -max_spread, max_spread)
	return ((unposed_dir * cos(bend) + toward_palm * sin(bend)) * cos(spread)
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


func _create_overlay() -> void:
	_overlay_mesh = ImmediateMesh.new()
	var material := StandardMaterial3D.new()
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.vertex_color_use_as_albedo = true
	material.no_depth_test = true
	material.render_priority = 1
	var overlay := MeshInstance3D.new()
	overlay.name = "DebugOverlay"
	overlay.mesh = _overlay_mesh
	overlay.material_override = material
	overlay.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	# Not under the Skeleton3D: Godot would skin it to the bones and the
	# unskinned lines would not render. _line() converts skeleton space.
	overlay.skeleton = NodePath("")
	add_child.call_deferred(overlay)


func _draw_overlay() -> void:
	if _overlay_mesh == null:
		return
	_overlay_mesh.clear_surfaces()
	if debug_overlay == 0:
		return
	_skeleton_to_self = global_transform.affine_inverse() * skeleton.global_transform
	_overlay_mesh.surface_begin(Mesh.PRIMITIVE_LINES)
	var wrist := skeleton.get_bone_global_pose(_bone_ids["wrist"]).origin
	for chain in CHAINS:
		var bones: Array = chain[0]
		var joints: Array = chain[1]
		# Orange: the model's actual bones.
		var previous := wrist
		for bone in bones:
			var joint := skeleton.get_bone_global_pose(_bone_ids[bone]).origin
			_line(previous, joint, Color.ORANGE)
			previous = joint
		var last := skeleton.get_bone_global_pose(_bone_ids[bones[2]])
		var last_dir: Vector3 = _segment_dirs[bones[2]]
		_line(previous, previous + last.basis.orthonormalized() * last_dir * _segment_lengths[bones[2]],
			Color.ORANGE)
		# Green: the tracked direction of each segment, at the model's lengths.
		if _last_points.size() == 21:
			var start := skeleton.get_bone_global_pose(_bone_ids[bones[0]]).origin
			for k in range(bones.size()):
				var direction: Vector3 = _last_points[joints[k + 1]] - _last_points[joints[k]]
				var end: Vector3 = start + direction.normalized() * float(_segment_lengths[bones[k]])
				_line(start, end, Color.LIME_GREEN)
				start = end
	# Cyan: the tracked hand at the user's own proportions.
	if debug_overlay == 2 and _last_points.size() == 21:
		var origin := _rest_position("wrist")
		var to_skeleton := func(i: int) -> Vector3:
			return origin + _last_points[i] * _palm_length
		for chain in CHAINS:
			var joints: Array = chain[1]
			# The thumb starts at the wrist; the fingers at their knuckles,
			# which the palm outline below joins to the wrist.
			var thumb: bool = joints[0] == 1
			var previous: Vector3 = to_skeleton.call(0 if thumb else joints[0])
			for j in (joints if thumb else joints.slice(1)):
				var point: Vector3 = to_skeleton.call(j)
				_line(previous, point, Color.CYAN)
				previous = point
		for i in range(PALM_OUTLINE.size() - 1):
			_line(to_skeleton.call(PALM_OUTLINE[i]), to_skeleton.call(PALM_OUTLINE[i + 1]), Color.CYAN)
	_overlay_mesh.surface_end()


## A line between two skeleton-space points, with a small cross at its end.
func _line(from: Vector3, to: Vector3, color: Color) -> void:
	var a := _skeleton_to_self * from
	var b := _skeleton_to_self * to
	var size := 0.06 * _palm_length
	for pair in [[a, b], [b - Vector3(size, 0, 0), b + Vector3(size, 0, 0)],
			[b - Vector3(0, size, 0), b + Vector3(0, size, 0)],
			[b - Vector3(0, 0, size), b + Vector3(0, 0, size)]]:
		_overlay_mesh.surface_set_color(color)
		_overlay_mesh.surface_add_vertex(pair[0])
		_overlay_mesh.surface_set_color(color)
		_overlay_mesh.surface_add_vertex(pair[1])
