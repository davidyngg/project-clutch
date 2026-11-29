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

var skeleton: Skeleton3D
var colliders: Array[Dictionary] = []

var palm_body: AnimatableBody3D
var palm_local := Transform3D.IDENTITY
var palm_wrist_id := -1
# Stores which fingers are touching each object.
var contacts := {}

# INITIALIZATION

func _ready() -> void:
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
func _physics_process(_delta: float) -> void:
	# Remove contact information from the previous physics frame.
	contacts.clear()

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
