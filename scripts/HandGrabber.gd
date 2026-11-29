extends Node

@export var receiver: Node
@export var hand_label := "Right"
@export var tracking_timeout_ms := 800
@export var release_delay_ms := 200
@export var grab_radius := 1.0
var held_object: RigidBody3D
var grab_offset := Transform3D.IDENTITY
var highlighted_object: RigidBody3D
var highlight_material := StandardMaterial3D.new()
var original_overlays := {}
var saved_layer := 0
var saved_mask := 0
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
	
func find_grabbable() -> RigidBody3D:
	var palm: AnimatableBody3D = hand_collision.get("palm_body")

	if palm == null:
		return null

	var candidate: RigidBody3D = null
	var closest_distance := grab_radius

	# Search all objects in the grabbable group.
	for node in get_tree().get_nodes_in_group("grabbable"):
		var object := node as RigidBody3D

		if object == null:
			continue

		
		var shape := object.get_node_or_null(
			"CollisionShape3D"
		) as CollisionShape3D

		if shape == null:
			continue

		var distance := palm.global_position.distance_to(
			shape.global_position
		)
		

		# Keep the closest object within our grab radius.
		if distance < closest_distance:
			closest_distance = distance
			candidate = object
			
	return candidate



func grab_object(object: RigidBody3D, palm: AnimatableBody3D) -> void:
	held_object = object
	release_started = -1

	# Remember the object's original collision settings.
	saved_layer = object.collision_layer
	saved_mask = object.collision_mask

	# Stop its current physics movement.
	object.linear_velocity = Vector3.ZERO
	object.angular_velocity = Vector3.ZERO
	object.freeze = true

	# Prevent physics from fighting against the hand.
	object.collision_layer = 0
	object.collision_mask = 0

	# Preserve the object's position and rotation relative to the palm.
	grab_offset = palm.global_transform.affine_inverse() * object.global_transform

	
func release_object() -> void:
	if is_instance_valid(held_object):
		# Restore normal physics and collisions.
		held_object.collision_layer = saved_layer
		held_object.collision_mask = saved_mask
		held_object.freeze = false
		held_object.sleeping = false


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
		highlight_object(find_grabbable())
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
		held_object.global_transform = palm.global_transform * grab_offset

	# If we aren't holding anything but the hand is grasping:
	elif is_grasping:
		var object := find_grabbable()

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
			
	
