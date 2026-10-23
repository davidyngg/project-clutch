
extends Node

@onready var hand = get_node("../MANO_RIGHT")

var udp := PacketPeerUDP.new()
const PORT = 5005

func _ready():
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

		if typeof(data) == TYPE_DICTIONARY and data.has("pose"):
			var pose = data["pose"]

			if pose is Array and pose.size() == 45:
				print("Received hand pose: ", pose)
				var mano_pose = PackedFloat32Array(pose)
				hand.set_mano_pose(mano_pose)




	
