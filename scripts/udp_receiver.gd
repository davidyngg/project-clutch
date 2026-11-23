extends Node

@onready var hand = get_node("../MANO_RIGHT")
@onready var camera = get_viewport().get_camera_3d()

var udp := PacketPeerUDP.new()
const PORT = 5005


#Store hands original position
var starting_position: Vector3

var starting_rotation := Quaternion.IDENTITY
var reference_orientation: Basis
var has_reference_orientation := false
var target_rotation := Quaternion.IDENTITY

#Smooth hand movement
const SMOOTH_SPEED = 12.0
var target_position: Vector3

func _ready():
	
	starting_position = hand.position
	starting_rotation = hand.quaternion
	target_rotation = hand.quaternion
	target_position = starting_position
	print("Controlling hand: ", hand.name)

	var error = udp.bind(PORT)

	if error == OK:
		print("Godot UDP receiver listening on port ", PORT)
	else:
		push_error("Failed to bind UDP port: " + str(error))

	
func reverse_hand_roll(rotation: Quaternion, axis: Vector3) -> Quaternion:
	var n = axis.normalized()

	var q_vector = Vector3(
		rotation.x,
		rotation.y,
		rotation.z
	)

	var projected = n * q_vector.dot(n)

	var twist = Quaternion(
		projected.x,
		projected.y,
		projected.z,
		rotation.w
	).normalized()

	var swing = rotation * twist.inverse()

	return (swing * twist.inverse()).normalized()

func _process(_delta):

	if Input.is_key_pressed(KEY_O):
		has_reference_orientation = false
		target_rotation = starting_rotation
		print("Orientation reset")
	
	while udp.get_available_packet_count() > 0:
		var packet = udp.get_packet()
		var message = packet.get_string_from_utf8()
		var data = JSON.parse_string(message)

		if typeof(data) != TYPE_DICTIONARY:
			continue
		
		if data.has("position"):
			var pos = data["position"]

			if pos is Array and pos.size() == 3:
				var camera_right = camera.transform.basis.x.normalized()
				var camera_up = camera.transform.basis.y.normalized()
				var camera_forward = -camera.transform.basis.z.normalized()

				target_position = starting_position \
					+ camera_right * float(pos[0]) * 2.0 \
					+ camera_up * float(pos[1]) * 2.0 \
					+ camera_forward * float(pos[2])
				
		if data.has("pose"):
			var pose = data["pose"]

			if pose is Array and pose.size() == 45:
				var mano_pose = PackedFloat32Array(pose)
				print("Received rotation pose: ", mano_pose[0])
				hand.set_mano_pose(mano_pose)

		if data.has("orientation"):
			var orientation = data["orientation"]

			if orientation is Dictionary:
				var x_data = orientation["x"]
				var y_data = orientation["y"]
				var z_data = orientation["z"]

				var palm_x = Vector3(
					float(x_data[0]),
					-float(x_data[1]),
					-float(x_data[2])
				)

				var palm_y = Vector3(
					float(y_data[0]),
					-float(y_data[1]),
					-float(y_data[2])
				)

				var palm_z = Vector3(
					float(z_data[0]),
					-float(z_data[1]),
					-float(z_data[2])
				)

				var current_orientation = Basis(
					palm_x,
					palm_y,
					palm_z
				).orthonormalized()

				if not has_reference_orientation:
					reference_orientation = current_orientation
					has_reference_orientation = true
				else:
					var relative_rotation = Quaternion(
						current_orientation
						* reference_orientation.inverse()
					)

					relative_rotation = reverse_hand_roll(
						relative_rotation,
						reference_orientation.y
					)

					target_rotation = (
						relative_rotation
						* starting_rotation
					).normalized()
						

	var weight = 1.0 - exp(-SMOOTH_SPEED * _delta)
	hand.position = hand.position.lerp(target_position, weight)
	hand.quaternion = hand.quaternion.slerp(
		target_rotation,
		weight
	)
			



	
