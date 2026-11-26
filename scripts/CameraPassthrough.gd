extends CanvasLayer

const VIDEO_PORT = 5006

var udp := PacketPeerUDP.new()
var video_texture: ImageTexture
var background: TextureRect
var environment: Environment
var background_active := false


func _ready() -> void:
	layer = -1

	background = TextureRect.new()
	add_child(background)

	background.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	background.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	background.flip_h = true
	background.flip_v = true
	background.mouse_filter = Control.MOUSE_FILTER_IGNORE

	background.set_anchors_and_offsets_preset(
		Control.PRESET_FULL_RECT
	)

	var camera := get_viewport().get_camera_3d()

	if camera != null and camera.environment != null:
		environment = camera.environment
	else:
		environment = get_viewport().world_3d.environment

	var error := udp.bind(VIDEO_PORT, "127.0.0.1")

	if error == OK:
		print("Camera passthrough listening on port ", VIDEO_PORT)
	else:
		push_error("Could not bind camera passthrough port")


func _process(_delta: float) -> void:
	var packet := PackedByteArray()

	# Keep only the newest available frame.
	while udp.get_available_packet_count() > 0:
		packet = udp.get_packet()

	if packet.is_empty():
		return

	var image := Image.new()

	if image.load_jpg_from_buffer(packet) != OK:
		return

	if video_texture == null:
		video_texture = ImageTexture.create_from_image(image)
		background.texture = video_texture

	elif video_texture.get_size() != Vector2(image.get_size()):
		video_texture.set_image(image)

	else:
		video_texture.update(image)

	if not background_active and environment != null:
		environment.background_mode = Environment.BG_CANVAS
		environment.background_canvas_max_layer = -1
		background_active = true

		print("Live camera background activated")
