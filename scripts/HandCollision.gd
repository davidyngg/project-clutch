extends Node
## Finger and palm colliders that follow a MANO hand's skeleton (ported from
## Oswin's branch). Put it under the Skeleton3D, or anywhere with skeleton_path set.

## The hand's Skeleton3D; empty means this node's parent.
@export var skeleton_path: NodePath

@export var fingers: Array[String] = [
	"index", "middle", "ring", "pinky", "thumb"
]
@export var ignore_grabbable_collisions := false
# Finger collider settings
@export var thickness := 0.10
@export var tip_length_ratio := 0.8
# Allows detection of objects slightly outside the collider.
@export var contact_margin := 0.02
# Palm collider settings
@export var palm_width_scale := 1.15
@export var palm_length_scale := 0.95
@export var palm_thickness := 0.35
## Stop each finger where it meets a surface (any physics body that is not a
## hand), so fingers rest on an object instead of sinking into it.
@export var stop_fingers_at_surfaces := true
## How many halving steps find where a finger meets the surface (more is
## more exact, and a little slower).
@export_range(1, 12) var stop_search_steps := 6

const HAND_COLLIDERS_GROUP := "hand_colliders"

var skeleton: Skeleton3D
var colliders: Array[Dictionary] = []

var palm_body: AnimatableBody3D
var palm_local := Transform3D.IDENTITY
var palm_wrist_id := -1
# Stores which fingers are touching each object.
var contacts := {}
# Finger name -> its colliders, base to tip.
var _finger_colliders := {}
# Bone id -> its last pose rotation that touched no surface.
var _last_clear := {}
var _active := true
# Finger name -> {"pose": bone rotations base to tip, "first": first joint
# that could be stopped}: where it is latched at a surface; see _stop_finger().
var _frozen := {}
# How thin (share of the collider radius) a latched finger is when checking
# that its pose still fits; see _stop_finger().
const LATCH_SLACK := 0.5
# Fastest a finger bone may turn per frame (degrees); see _limit_speed().
const MAX_TURN_DEG := 12.0
# Frames the tracked finger must stay clear before a latched finger lets go.
const RELEASE_FRAMES := 8
# A finger latched with its base still stuck looks for a better pose this often (frames).
const UPGRADE_EVERY := 10

## Set by HandGrabber while it holds something: the fingers keep the pose
## they had once the grip settled, ignoring tracking, until it is cleared.
var hold_pose := false:
	set(value):
		hold_pose = value
		if not value:
			_held_rotations.clear()
			_hold_requested_at = -1
var _hold_requested_at := -1
# Frames in a row in which no finger bone turned more than SETTLED_DEG.
var _settled_frames := 0
const SETTLED_FRAMES := 4
const SETTLED_DEG := 0.3
var _held_rotations := {}  # bone id -> rotation, captured when hold_pose is set
var _frame_turn := 0.0  # largest finger bone turn this frame (radians)
var _unsolved := {}  # fingers inside something that no pose could get out of
# Bone id -> rotation shown last frame.
var _shown := {}

# INITIALIZATION

func _ready() -> void:
	# Run after ManoHand has posed the fingers for this frame.
	process_priority = 100
	skeleton = (get_node_or_null(skeleton_path) if not skeleton_path.is_empty() else get_parent()) as Skeleton3D

	if skeleton == null:
		push_error("HandCollision needs a Skeleton3D: its parent or skeleton_path")
		return

	var index_id := skeleton.find_bone("index_1")
	var pinky_id := skeleton.find_bone("pinky_1")

	var palm_width := (
		rest_position(index_id).distance_to(
			rest_position(pinky_id)
		)
	)

	for finger in fingers:
		for i in range(1, 4):
			create_collider(finger, i, palm_width)

	print("Finger colliders created: ", colliders.size())

	create_palm_collider()
	if ignore_grabbable_collisions:
		ignore_grabbable_objects()

func rest_position(id: int) -> Vector3:
	return (
		skeleton.global_transform *
		skeleton.get_bone_global_rest(id)
	).origin


# FINGER COLLIDERS

func create_collider(
	finger: String, joint: int, palm_width: float
) -> void:
	var bone_name := finger + "_" + str(joint)
	var id := skeleton.find_bone(bone_name)

	if id == -1:
		return

	var rest := skeleton.get_bone_global_rest(id)
	var endpoint: Vector3

	if joint < 3:
		var next_id := skeleton.find_bone(
			finger + "_" + str(joint + 1)
		)

		endpoint = rest.affine_inverse() * (
			skeleton.get_bone_global_rest(next_id).origin
		)
	else:
		var previous_id := skeleton.find_bone(
			finger + "_2"
		)

		endpoint = -(rest.affine_inverse() * (
			skeleton.get_bone_global_rest(previous_id).origin
		)) * tip_length_ratio

	var world_rest := skeleton.global_transform * rest
	var length := (world_rest.basis * endpoint).length()

	if length < 0.0001:
		return

	var radius := palm_width * thickness

	if finger == "thumb":
		radius *= 1.2

	if joint == 3:
		radius *= 0.8

	var body := AnimatableBody3D.new()
	body.name = bone_name + "_Collider"
	body.sync_to_physics = false
	body.collision_layer = 1
	body.collision_mask = 1
	body.top_level = true

	var collision := CollisionShape3D.new()
	var capsule := CapsuleShape3D.new()

	capsule.height = length + radius
	capsule.radius = radius
	capsule.height = maxf(length + radius, radius * 2.0)

	collision.shape = capsule

	body.add_child(collision)
	add_child(body)
	body.add_to_group(HAND_COLLIDERS_GROUP)

	colliders.append({
		"body": body,
		"bone_id": id,
		"endpoint": endpoint,
		"finger": finger
	})

	update_collider(colliders.back())


func update_collider(collider: Dictionary) -> void:
	var pose := skeleton.global_transform * (
		skeleton.get_bone_global_pose(collider["bone_id"])
	)

	var start := pose.origin
	var end: Vector3 = pose * collider["endpoint"]
	var direction := (end - start).normalized()

	if direction.length_squared() < 0.000001:
		return

	var body: AnimatableBody3D = collider["body"]

	body.global_transform = Transform3D(
		Basis(Quaternion(Vector3.UP, direction)),
		(start + end) * 0.5
	)


# PALM COLLIDER

func create_palm_collider() -> void:
	palm_wrist_id = skeleton.find_bone("wrist")

	var wrist_rest := skeleton.get_bone_global_rest(
		palm_wrist_id
	)

	var wrist := wrist_rest.origin

	var index := skeleton.get_bone_global_rest(
		skeleton.find_bone("index_1")
	).origin

	var middle := skeleton.get_bone_global_rest(
		skeleton.find_bone("middle_1")
	).origin

	var pinky := skeleton.get_bone_global_rest(
		skeleton.find_bone("pinky_1")
	).origin

	# Calculate palm orientation.
	var across := (index - pinky).normalized()
	var along := (middle - wrist).normalized()

	along = (
		along - across * along.dot(across)
	).normalized()

	var normal := across.cross(along).normalized()

	# Calculate palm dimensions.
	var world_basis := skeleton.global_transform.basis

	var width := (
		world_basis * (index - pinky)
	).length()

	var length := (
		world_basis * (middle - wrist)
	).length()

	# Position between the wrist and knuckles.
	var center := wrist.lerp(middle, 0.5)

	var palm_rest := Transform3D(
		Basis(across, along, normal),
		center
	)

	palm_local = wrist_rest.affine_inverse() * palm_rest

	# Create the palm physics body.
	palm_body = AnimatableBody3D.new()
	palm_body.name = "PalmCollider"
	palm_body.sync_to_physics = false
	palm_body.collision_layer = 1
	palm_body.collision_mask = 1
	palm_body.top_level = true

	var collision := CollisionShape3D.new()
	var box := BoxShape3D.new()

	box.size = Vector3(
		width * palm_width_scale,
		length * palm_length_scale,
		width * palm_thickness
	)

	collision.shape = box

	palm_body.add_child(collision)
	add_child(palm_body)
	palm_body.add_to_group(HAND_COLLIDERS_GROUP)

	update_palm_collider()

	print("Palm collider created")


func update_palm_collider() -> void:
	if palm_body == null:
		return

	var pose := skeleton.global_transform * (
		skeleton.get_bone_global_pose(palm_wrist_id)
	)

	var world_pose := pose * palm_local

	palm_body.global_transform = Transform3D(
		world_pose.basis.orthonormalized(),
		world_pose.origin
	)


# UPDATE ALL COLLIDERS
## Turn the hand's colliders on or off (off while the hand is hidden).
func _set_active(active: bool) -> void:
	_active = active
	for node in get_tree().get_nodes_in_group(HAND_COLLIDERS_GROUP):
		if node.get_parent() == self:
			var body := node as CollisionObject3D
			body.collision_layer = 1 if active else 0
			body.collision_mask = 1 if active else 0


# FINGERS STOP AT SURFACES

func _process(_delta: float) -> void:
	if skeleton == null or not _active:
		return
	if hold_pose and _apply_held_pose():
		return
	if not stop_fingers_at_surfaces:
		return
	if _finger_colliders.is_empty():
		for collider in colliders:
			_finger_colliders.get_or_add(collider["finger"], []).append(collider)
	_frame_turn = 0.0
	for finger in _finger_colliders:
		_stop_finger(finger, _finger_colliders[finger])
		_limit_speed(_finger_colliders[finger])
	_settled_frames = _settled_frames + 1 if _frame_turn < deg_to_rad(SETTLED_DEG) else 0


## While hold_pose is on: once the fingers have settled (stopped moving for a
## few frames, each one either clear or stopped at the surface; after 1.5 s
## at most) their pose is captured, and from then on they are put back in
## it. Returns whether it applied a pose.
func _apply_held_pose() -> bool:
	if _held_rotations.is_empty():
		if _hold_requested_at < 0:
			_hold_requested_at = Time.get_ticks_msec()
			_settled_frames = 0
		var waited := Time.get_ticks_msec() - _hold_requested_at
		var ready := _settled_frames >= SETTLED_FRAMES and _unsolved.is_empty()
		if not ready and waited < 1500:
			return false
		# What was shown last frame: the fingers as stopped at the surface (the
		# bones hold the unstopped tracked pose again at this point of a frame).
		for collider in colliders:
			var id: int = collider["bone_id"]
			_held_rotations[id] = _shown.get(id, skeleton.get_bone_pose_rotation(id))
		return false  # this frame was solved normally; keep it from now on
	for id in _held_rotations:
		skeleton.set_bone_pose_rotation(id, _held_rotations[id])
		_shown[id] = _held_rotations[id]
	skeleton.force_update_all_bone_transforms()
	for collider in colliders:
		update_collider(collider)
	return true


## Turn each finger bone at most MAX_TURN_DEG per frame from what was shown
## last frame. Tracking moves fingers far less than that; it only stops the
## finger stop from snapping a finger to a very different pose in one frame
## when it has to find a new one (it swings there over a few frames instead).
func _limit_speed(chain: Array) -> void:
	var changed := false
	for collider in chain:
		var id: int = collider["bone_id"]
		var rotation := skeleton.get_bone_pose_rotation(id)
		if _shown.has(id):
			var shown: Quaternion = _shown[id]
			var angle := shown.angle_to(rotation)
			_frame_turn = maxf(_frame_turn, minf(angle, deg_to_rad(MAX_TURN_DEG)))
			var limit := deg_to_rad(MAX_TURN_DEG)
			if angle > limit:
				rotation = shown.slerp(rotation, limit / angle)
				skeleton.set_bone_pose_rotation(id, rotation)
				changed = true
		_shown[id] = rotation
	if changed:
		skeleton.force_update_all_bone_transforms()
		_update_chain(chain)


## If the finger as posed sinks into a surface, bend it only part of the way
## there: from its last pose that touched nothing (or MANO's rest pose)
## toward the tracked pose, as far as it goes without touching. Starting at
## the base joint, a joint whose segment touches even in that clear pose
## (the base of the thumb lies along the palm) cannot be helped, so the search
## moves on to the next joint.
##
## Once a finger has been stopped it is latched there: while the tracked
## finger still presses into the surface, it keeps exactly that pose instead
## of being solved again every frame (which made it jitter). It lets go as
## soon as the tracked finger opens away from the surface, or when the
## latched pose itself no longer fits (the object or hand moved).
func _stop_finger(finger: String, chain: Array) -> void:
	if _frozen.has(finger):
		var first: int = _frozen[finger]["first"]
		# Let go only once the tracked finger has stayed clear of the surface
		# for a few frames: one noisy frame would otherwise release it and
		# make it be solved again (a twitch).
		if not _chain_hits(chain.slice(first)):
			_frozen[finger]["clear_frames"] = int(_frozen[finger].get("clear_frames", 0)) + 1
			if _frozen[finger]["clear_frames"] >= RELEASE_FRAMES:
				_frozen.erase(finger)  # the tracked finger opened away: follow it again
				if not _chain_hits(chain):
					_remember_clear(chain)
				return
		else:
			_frozen[finger]["clear_frames"] = 0
		var latched: Array = _frozen[finger]["pose"]
		_bend_chain(chain, latched, latched, 1.0)
		# Checked with thinner fingers than the search uses: the hand moves
		# every frame and the held object every physics step, so a pose found
		# right at the surface can graze it a frame later. Without this slack
		# the finger would be solved again (and jump) over and over.
		if not _chain_hits(chain.slice(first), LATCH_SLACK):
			_update_chain(chain)
			# Latched with only the end of the finger kept out (its base was
			# stuck): every few frames, look for a pose that keeps more of it
			# out, and take it only if there is one.
			_frozen[finger]["age"] = int(_frozen[finger].get("age", 0)) + 1
			if first == 0 or _frozen[finger]["age"] % UPGRADE_EVERY != 0:
				return
			var latched_state: Dictionary = _frozen[finger]
			_solve(finger, chain, first - 1)
			if not _frozen.has(finger):
				_frozen[finger] = latched_state  # nothing better: stay as we were
				_bend_chain(chain, latched, latched, 1.0)
				_update_chain(chain)
			return
		_frozen.erase(finger)
	elif not _chain_hits(chain):
		_unsolved.erase(finger)
		_remember_clear(chain)
		return
	_solve(finger, chain, 99)


## Find where to stop the finger and latch it there. Only solutions that keep
## more of the finger out than `must_beat` (index of the first joint that
## could be moved) are taken; among those, the one keeping the most of it
## out, then the one closest to the tracked pose.
func _solve(finger: String, chain: Array, must_beat: int) -> void:
	var posed := []
	var rest := []
	var last := []
	for collider in chain:
		var id: int = collider["bone_id"]
		posed.append(skeleton.get_bone_pose_rotation(id))
		rest.append(skeleton.get_bone_rest(id).basis.get_rotation_quaternion())
		last.append(_last_clear.get(id, rest[-1]))
	# The last clear pose may touch now that the whole hand has moved; then
	# try from MANO's rest pose, and then from poses bent past rest the other
	# way (the thumb, closing across the palm, has to swing aside around
	# something held there).
	var away1 := []
	var away2 := []
	for i in chain.size():
		away1.append((posed[i] as Quaternion).slerp(rest[i], 2.0))
		away2.append((posed[i] as Quaternion).slerp(rest[i], 3.0))
	# Try every starting pose and keep the result closest to the tracked
	# pose (which starts from where the finger was last frame), so a finger
	# solved again does not jump to a very different answer.
	var best := {}
	var best_cost := INF
	var best_first := must_beat
	for start in [last, rest, away1, away2]:
		var first := _limit_from(chain, start, posed)
		if first < 0 or first > best_first:
			continue
		var stopped := []
		var cost := 0.0
		for i in chain.size():
			var rotation := skeleton.get_bone_pose_rotation(chain[i]["bone_id"])
			stopped.append(rotation)
			cost += rotation.angle_to(posed[i])
		if first < best_first or cost < best_cost:
			best_first = first
			best_cost = cost
			best = {"pose": stopped, "first": first}
	if best.is_empty() and must_beat < 99:
		_bend_chain(chain, posed, posed, 1.0)
		return
	if best.is_empty():
		_bend_chain(chain, rest, posed, 1.0)  # nothing helps: keep the tracked pose
		_update_chain(chain)
		_unsolved[finger] = true
		return
	_unsolved.erase(finger)
	_bend_chain(chain, best["pose"], best["pose"], 1.0)
	_update_chain(chain)
	_frozen[finger] = best
	if not _chain_hits(chain):
		_remember_clear(chain)


## Bend the chain from `start` toward `posed` as far as it goes without
## touching, from the first joint that can help. Returns that joint's index
## if that part of the finger now touches nothing, otherwise -1.
func _limit_from(chain: Array, start: Array, posed: Array) -> int:
	for first in chain.size():
		var part := chain.slice(first)
		var from := start.slice(first)
		var to := posed.slice(first)
		if first > 0:
			_bend_chain(chain.slice(0, first), start.slice(0, first), posed.slice(0, first), 1.0)
		_bend_chain(part, from, to, 0.0)
		if _chain_hits(part):
			continue  # this segment touches even unbent: try from the next joint
		var low := 0.0
		var high := 1.0
		for i in stop_search_steps:
			var mid := (low + high) * 0.5
			_bend_chain(part, from, to, mid)
			if _chain_hits(part):
				high = mid
			else:
				low = mid
		_bend_chain(part, from, to, low)
		_update_chain(chain)
		return first if not _chain_hits(part) else -1
	return -1


func _remember_clear(chain: Array) -> void:
	for collider in chain:
		_last_clear[collider["bone_id"]] = skeleton.get_bone_pose_rotation(collider["bone_id"])


func _bend_chain(chain: Array, straight: Array, posed: Array, amount: float) -> void:
	for k in chain.size():
		var rotation: Quaternion = straight[k].slerp(posed[k], amount)
		skeleton.set_bone_pose_rotation(chain[k]["bone_id"], rotation)
	# Recompute the bones' global poses now, so the colliders see this pose.
	skeleton.force_update_all_bone_transforms()


func _update_chain(chain: Array) -> void:
	for collider in chain:
		update_collider(collider)


## Whether the finger touches a body that is not part of a hand. Each
## segment is tested at its outer half (spheres at three quarters of its
## length and at its end), not at its root: a segment whose parent already
## sits inside something (the thumb's base lies under an object held in the
## palm) can still be turned so the rest of it comes out.
func _chain_hits(chain: Array, size := 1.0) -> bool:
	var space := skeleton.get_world_3d().direct_space_state
	var exclude: Array[RID] = []
	for node in get_tree().get_nodes_in_group(HAND_COLLIDERS_GROUP):
		exclude.append((node as CollisionObject3D).get_rid())
	for collider in chain:
		update_collider(collider)
		var capsule := ((collider["body"] as Node).get_child(0) as CollisionShape3D).shape as CapsuleShape3D
		var pose := skeleton.global_transform * skeleton.get_bone_global_pose(collider["bone_id"])
		var start := pose.origin
		var end: Vector3 = pose * collider["endpoint"]
		var sphere := SphereShape3D.new()
		sphere.radius = capsule.radius * size
		for along in [0.75, 1.0]:
			var query := PhysicsShapeQueryParameters3D.new()
			query.shape = sphere
			query.transform = Transform3D(Basis(), start.lerp(end, along))
			query.collision_mask = 1
			query.exclude = exclude
			if not space.intersect_shape(query, 1).is_empty():
				return true
	return false


func _physics_process(_delta: float) -> void:
	# Remove contact information from the previous physics frame.
	contacts.clear()
	# A hidden hand (not tracked right now) must not push things around.
	var active := skeleton.is_visible_in_tree()
	if active != _active:
		_set_active(active)
	if not active:
		return

	# Update each finger collider and check for contact.
	for collider in colliders:
		update_collider(collider)
		check_contact(collider["body"], collider["finger"])

	# Update and check the palm collider.
	update_palm_collider()

	if palm_body != null:
		check_contact(palm_body, "palm")

func check_contact(body: AnimatableBody3D, finger: String) -> void:
	# Get the existing collision shape.
	var collision := body.get_child(0) as CollisionShape3D

	# Define the shape and location we want to check.
	var query := PhysicsShapeQueryParameters3D.new()
	query.shape = collision.shape
	query.transform = collision.global_transform
	query.margin = contact_margin
	query.collision_mask = 1

	# Search for overlapping physics objects.
	var space := skeleton.get_world_3d().direct_space_state
	var results := space.intersect_shape(query)

	for result in results:
		var object = result["collider"]

		# Only detect objects that can be grabbed.
		if not object is RigidBody3D:
			continue

		if not object.is_in_group("grabbable"):
			continue

		# Create a contact list for this object.
		if not contacts.has(object):
			contacts[object] = []

		# Prevent counting the same finger multiple times.
		if not finger in contacts[object]:
			contacts[object].append(finger)
func ignore_grabbable_objects() -> void:
	for node in get_tree().get_nodes_in_group("grabbable"):
		var object := node as RigidBody3D

		if object == null:
			continue

		# Prevent fingers from pushing the object.
		for collider in colliders:
			var body: AnimatableBody3D = collider["body"]
			body.add_collision_exception_with(object)
			object.add_collision_exception_with(body)

		# Prevent the palm from pushing the object.
		if palm_body != null:
			palm_body.add_collision_exception_with(object)
			object.add_collision_exception_with(palm_body)
