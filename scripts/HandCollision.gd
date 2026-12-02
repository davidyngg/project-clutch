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
	if not stop_fingers_at_surfaces or skeleton == null or not _active:
		return
	if _finger_colliders.is_empty():
		for collider in colliders:
			_finger_colliders.get_or_add(collider["finger"], []).append(collider)
	for finger in _finger_colliders:
		_stop_finger(_finger_colliders[finger])


## If the finger as posed sinks into a surface, bend it only part of the way
## there: from its last pose that touched nothing (or MANO's rest pose)
## toward the tracked pose, as far as it goes without touching. Starting at
## the base joint, a joint whose segment touches even in that clear pose
## (the base of the thumb lies along the palm) cannot be helped, so the search
## moves on to the next joint.
func _stop_finger(chain: Array) -> void:
	if not _chain_hits(chain):
		_remember_clear(chain)
		return
	var posed := []
	var rest := []
	var last := []
	for collider in chain:
		var id: int = collider["bone_id"]
		posed.append(skeleton.get_bone_pose_rotation(id))
		rest.append(skeleton.get_bone_rest(id).basis.get_rotation_quaternion())
		last.append(_last_clear.get(id, rest[-1]))
	# The last clear pose may touch now that the whole hand has moved; then
	# try from MANO's rest pose instead.
	for start in [last, rest]:
		if _limit_from(chain, start, posed):
			if not _chain_hits(chain):
				_remember_clear(chain)
			return
	_bend_chain(chain, rest, posed, 1.0)  # nothing helps: keep the tracked pose
	_update_chain(chain)


## Bend the chain from `start` toward `posed` as far as it goes without
## touching, from the first joint that can help. Returns whether that part of
## the finger now touches nothing.
func _limit_from(chain: Array, start: Array, posed: Array) -> bool:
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
		return not _chain_hits(part)
	return false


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


## Whether any segment of the finger overlaps a body that is not part of a hand.
func _chain_hits(chain: Array) -> bool:
	var space := skeleton.get_world_3d().direct_space_state
	var exclude: Array[RID] = []
	for node in get_tree().get_nodes_in_group(HAND_COLLIDERS_GROUP):
		exclude.append((node as CollisionObject3D).get_rid())
	for collider in chain:
		update_collider(collider)
		var shape := (collider["body"] as Node).get_child(0) as CollisionShape3D
		var query := PhysicsShapeQueryParameters3D.new()
		query.shape = shape.shape
		query.transform = shape.global_transform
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
