extends Node

@export var receiver: Node
@export var hand_label := "Right"
@export var tracking_timeout_ms := 800
@export var release_delay_ms := 200
## Hand parts (fingers or palm) that must touch an object to grab it with a
## fist; one touching part is enough to highlight it.
@export_range(1, 6) var parts_to_grab := 2
## Pull a grabbed object into the middle of the palm, like a magnet, so it
## sits centred in the hand. Off: it stays where it was when grabbed.
@export var snap_to_palm := true
## Seconds the pull takes.
@export_range(0.0, 1.0) var snap_time := 0.15
var held_object: RigidBody3D
var grab_offset := Transform3D.IDENTITY
# Where the object was in the palm's frame when grabbed, where it is pulled
# to, and when the grab started.
var _offset_from := Transform3D.IDENTITY
var _offset_to := Transform3D.IDENTITY
var _grabbed_at := 0
var highlighted_object: RigidBody3D
var highlight_material := StandardMaterial3D.new()
var original_overlays := {}
# Hand collider bodies the held object ignores (so the hand cannot push it).
var _excepted: Array[PhysicsBody3D] = []
var release_started := -1
var hand_collision: Node
var is_grasping := false
var last_seen := -10000


func _ready() -> void:
	# Access the existing finger and palm collision system.
	hand_collision = get_parent()
	highlight_material.albedo_color = Color(0.1, 1.0, 0.3, 0.5)
	highlight_material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	highlight_material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	# Receive grasp information from the UDP receiver.
	receiver.connect("grasp_updated", _on_grasp_updated)


func _on_grasp_updated(label: String, grasping: bool) -> void:
	# Only respond to the hand this grabber belongs to.
	if label != hand_label:
		return

	is_grasping = grasping
	last_seen = Time.get_ticks_msec()
	
## The grabbable object this hand touches with the most parts, if at least
## `needed` of its fingers or palm touch it (HandCollision's contacts, which
## include objects just outside the colliders, by its contact_margin).
func find_grabbable(needed := 1) -> RigidBody3D:
	var candidate: RigidBody3D = null
	var most := needed - 1
	var contacts: Dictionary = hand_collision.get("contacts")
	for object in contacts:
		if not is_instance_valid(object) or not (object is RigidBody3D):
			continue
		var parts: int = contacts[object].size()
		if parts > most:
			most = parts
			candidate = object
	return candidate


func grab_object(object: RigidBody3D, palm: AnimatableBody3D) -> void:
	held_object = object
	release_started = -1

	# Stop its current physics movement and carry it with the palm.
	object.linear_velocity = Vector3.ZERO
	object.angular_velocity = Vector3.ZERO
	object.freeze = true

	# The hands must not push the object they hold. It keeps its collision
	# layer, so other objects still bump into it and the fingers still find
	# its surface to rest on (HandCollision.stop_fingers_at_surfaces).
	for node in get_tree().get_nodes_in_group("hand_colliders"):
		var body := node as PhysicsBody3D
		if body:
			object.add_collision_exception_with(body)
			_excepted.append(body)

	# Preserve the object's position and rotation relative to the palm.
	grab_offset = palm.global_transform.affine_inverse() * object.global_transform
	_offset_from = grab_offset
	_offset_to = _palm_snap_offset(object, palm) if snap_to_palm else grab_offset
	_grabbed_at = Time.get_ticks_msec()


## The object centred on the palm, just off its surface on the side the
## object is on (the palm side when grabbing normally), rotation unchanged.
func _palm_snap_offset(object: RigidBody3D, palm: AnimatableBody3D) -> Transform3D:
	var offset := grab_offset
	var palm_shape := palm.get_child(0) as CollisionShape3D
	var half_thickness := 0.0
	if palm_shape and palm_shape.shape is BoxShape3D:
		half_thickness = (palm_shape.shape as BoxShape3D).size.z * 0.5
	var side := 1.0 if offset.origin.z >= 0.0 else -1.0
	offset.origin = Vector3(0.0, 0.0, side * (half_thickness + _radius(object)))
	return offset


## Half the object's smallest size, from its collision shapes (in its own scale).
func _radius(object: RigidBody3D) -> float:
	var smallest := INF
	for node in object.find_children("*", "CollisionShape3D", false, false):
		var shape := (node as CollisionShape3D).shape
		if shape:
			var size := shape.get_debug_mesh().get_aabb().size
			smallest = minf(smallest, minf(size.x, minf(size.y, size.z)))
	return 0.0 if smallest == INF else smallest * 0.5


func release_object() -> void:
	if is_instance_valid(held_object):
		for body in _excepted:
			if is_instance_valid(body):
				held_object.remove_collision_exception_with(body)
		held_object.freeze = false
		held_object.sleeping = false
	_excepted.clear()
	held_object = null
	release_started = -1


func _physics_process(_delta: float) -> void:
	var now := Time.get_ticks_msec()

	# Release the object if we lose hand tracking.
	if now - last_seen > tracking_timeout_ms:
		highlight_object(null)
		release_object()
		return

	# Retrieve the palm collider.
	var palm: AnimatableBody3D = hand_collision.get("palm_body")

	if palm == null:
		return

	# If we are currently holding an object:
	if is_instance_valid(held_object):
		highlight_object(null)
	else:
		highlight_object(find_grabbable(1))
	if is_instance_valid(held_object):

		# Check whether the user stopped grasping.
		if not is_grasping:
			if release_started == -1:
				release_started = now

			# Wait briefly before releasing to prevent accidental drops.
			if now - release_started >= release_delay_ms:
				release_object()
				return
		else:
			release_started = -1

		# Keep the object positioned relative to the palm.
		if snap_to_palm:
			var t := 1.0 if snap_time <= 0.0 else clampf((now - _grabbed_at) / (snap_time * 1000.0), 0.0, 1.0)
			grab_offset = _offset_from.interpolate_with(_offset_to, ease(t, 0.4))
		held_object.global_transform = palm.global_transform * grab_offset

	# If we aren't holding anything but the hand is grasping:
	elif is_grasping:
		var object := find_grabbable(parts_to_grab)

# Grab the closest object within the grab radius.
		if object != null:
			grab_object(object, palm)


func _exit_tree() -> void:
	# Restore the object's physics when leaving the scene.
	highlight_object(null)
	release_object()

func highlight_object(object: RigidBody3D) -> void:
	if object == highlighted_object:
		return

	# Restore the previous object's appearance.
	for mesh in original_overlays:
		if is_instance_valid(mesh):
			mesh.material_overlay = original_overlays[mesh]

	original_overlays.clear()
	highlighted_object = object

	if object == null:
		return
	# Highlight the new object's visible meshes.
	for node in object.find_children("*", "GeometryInstance3D", true, false):
		var mesh := node as GeometryInstance3D
		original_overlays[mesh] = mesh.material_overlay
		mesh.material_overlay = highlight_material
			
	
