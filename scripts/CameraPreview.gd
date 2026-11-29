extends TextureRect

const VIDEO_PORT = 5006

var udp := PacketPeerUDP.new()
var video_texture: ImageTexture


func _ready() -> void:
	flip_h = false
	flip_v = false


	if udp.bind(VIDEO_PORT, "127.0.0.1") != OK:
		push_error("Could not bind camera preview port")
		set_process(false)
	else:
		print("Camera preview listening on port 5006")
	


func _process(_delta: float) -> void:
	var packet := PackedByteArray()

	while udp.get_available_packet_count() > 0:
		packet = udp.get_packet()

	if packet.is_empty():
		return

	var image := Image.new()

	if image.load_jpg_from_buffer(packet) != OK:
		return

	if video_texture == null:
		video_texture = ImageTexture.create_from_image(image)
		texture = video_texture

	elif video_texture.get_size() != Vector2(image.get_size()):
		video_texture.set_image(image)

	else:
		video_texture.update(image)


func _exit_tree() -> void:
	udp.close()
