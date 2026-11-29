extends Control

const PORT = 5005
@export var pinch_threshold := 0.45
@export var release_threshold := 0.60

# Require an open hand before allowing a click.
var click_armed := false
#receive packets from python
var udp := PacketPeerUDP.new()
#store x & y cursor screen coordinates
var cursor_position := Vector2.ZERO
var hand_detected := false
var last_seen_ms := 0


func _ready() -> void:
	# Prevent the cursor layer from blocking regular mouse clicks.
	mouse_filter = Control.MOUSE_FILTER_IGNORE

	# Listen for hand tracking packets from Python.
	if udp.bind(PORT, "127.0.0.1") != OK:
		push_error("Could not bind hand cursor port")
		set_process(false)

#recieve raw bytes from python -> convert bytes to readable text -> convert JSON text into usable GODOT data
func _process(_delta: float) -> void:
	# Read incoming hand tracking packets.
	while udp.get_available_packet_count() > 0:
		var data = JSON.parse_string(
			udp.get_packet().get_string_from_utf8()
		)

		if not data is Dictionary:
			continue

		var hands = data.get("hands", [])

		for hand in hands:
			var cursor = hand.get("cursor_position")
			if not cursor is Array or cursor.size() != 2:
				continue

			# Convert normalized fingertip coordinates into
			# screen coordinates using our overhead mapping.
			cursor_position = Vector2(
				float(cursor[0]),
				float(cursor[1])
			) * get_viewport_rect().size

			hand_detected = true
			last_seen_ms = Time.get_ticks_msec()
			check_pinch(hand)
			break

	# Hide the cursor if tracking is lost for 300 milliseconds.
	if Time.get_ticks_msec() - last_seen_ms > 300:
		hand_detected = false

	# Redraw the cursor at its updated position.
	queue_redraw()


func _draw() -> void:
	# Only display the cursor when a hand is detected.
	if hand_detected:
		draw_circle(cursor_position, 10.0, Color.CYAN)
		draw_circle(cursor_position, 4.0, Color.WHITE)


func _exit_tree() -> void:
	# Release the UDP port so the next experience can use it.
	udp.close()

func check_pinch(hand: Dictionary) -> void:
	var landmarks = hand.get("landmarks", [])

	if not landmarks is Array or landmarks.size() != 21:
		return

	# Landmark 4 is the thumb tip.
	# Landmark 8 is the index fingertip.
	var thumb := Vector3(
		landmarks[4][0],
		landmarks[4][1],
		landmarks[4][2]
	)

	var index := Vector3(
		landmarks[8][0],
		landmarks[8][1],
		landmarks[8][2]
	)

	var distance := thumb.distance_to(index)

	# Click once when the fingers come together.
	if click_armed and distance <= pinch_threshold:
		click_armed = false
		click_at_cursor()

	# Allow another click once the fingers separate.
	elif distance >= release_threshold:
		click_armed = true
		
func click_at_cursor() -> void:
	# Simulate pressing and releasing the left mouse button
	# at the hand cursor's current screen position.
	for pressed in [true, false]:
		var event := InputEventMouseButton.new()
		event.button_index = MOUSE_BUTTON_LEFT
		event.position = cursor_position
		event.global_position = cursor_position
		event.pressed = pressed

		get_viewport().push_input(event, true)
