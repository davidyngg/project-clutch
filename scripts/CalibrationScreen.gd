extends Control

@export var hand_detected_label: Label
@export var calibration_state_label: Label
@export var countdown_label: Label
@export var depth_status_label: Label
@export var message_label: Label

var udp := PacketPeerUDP.new()


func _ready() -> void:
	if udp.bind(5007, "127.0.0.1") != OK:
		push_error("Could not bind calibration port")
		set_process(false)
	else:
		print("Calibration status listening on port 5007")


func _process(_delta: float) -> void:
	while udp.get_available_packet_count() > 0:
		var packet := udp.get_packet()
		var data = JSON.parse_string(packet.get_string_from_utf8())

		if data is Dictionary:
			update_interface(data)


func update_interface(data: Dictionary) -> void:
	var state = data.get("calibration_state", "uncalibrated")
	var detected = data.get("hand_detected", false)
	var valid_depth = data.get("valid_depth", false)
	var seconds = ceili(float(data.get("countdown_ms", 0)) / 1000.0)

	hand_detected_label.text = "Hand: Detected" if detected else "Hand: Not detected"
	calibration_state_label.text = "Calibration: " + state.capitalize()
	depth_status_label.text = "Depth: Valid" if valid_depth else "Depth: Unavailable"
	message_label.text = data.get("calibration_message", "")

	match state:
		"countdown":
			countdown_label.text = str(seconds)
		"collecting":
			countdown_label.text = "Hold still"
		"calibrated":
			countdown_label.text = "Complete!"
		_:
			countdown_label.text = "--"


func _exit_tree() -> void:
	udp.close()
