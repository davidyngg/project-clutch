
extends Node

@onready var hand = get_node("../MANO_LEFT")

var udp := PacketPeerUDP.new()
const PORT = 5005


#Store hands original position
var starting_position: Vector3

#Smooth hand movement
const SMOOTH_SPEED = 12.0
var target_position: Vector3

func _ready():
	
	starting_position = hand.position
	target_position = starting_position

	var error = udp.bind(PORT)

	if error == OK:
		print("Godot UDP receiver listening on port ", PORT)
	else:
		push_error("Failed to bind UDP port: " + str(error))


func _process(_delta):
	while udp.get_available_packet_count() > 0:
		var packet = udp.get_packet()
		var message = packet.get_string_from_utf8()
		var data = JSON.parse_string(message)

		if typeof(data) != TYPE_DICTIONARY:
			continue
		
		if data.has("position"):
			var pos = data["position"]

			if pos is Array and pos.size() == 3:
				target_position = starting_position + Vector3(
					float(pos[0]),
					float(pos[1]),
					float(pos[2])
				)
		
		if data.has("pose"):
			var pose = data["pose"]

			if pose is Array and pose.size() == 45:
				var mano_pose = PackedFloat32Array(pose)
				print("Received rotation pose: ", mano_pose[0])
				hand.set_mano_pose(mano_pose)

	

	var weight = 1.0 - exp(-SMOOTH_SPEED * _delta)
	hand.position = hand.position.lerp(target_position, weight)
			



	
