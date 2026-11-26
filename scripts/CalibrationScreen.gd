extends Control

#calibration UI elements
@export var hand_detected_label: Label
@export var calibration_state_label: Label
@export var countdown_label: Label
@export var depth_status_label: Label
@export var message_label: Label
@export var recalibrate_button: Button
@export_file("*.tscn") var game_selection_path: String

var transition_requested := false

var udp := PacketPeerUDP.new()

#keep track of current calibration request
var request_id: String
var acknowledged := false
var retry_timer := 0.0
var last_status_ms := -1


func _ready() -> void:
	#generate ID for initial calibration request
	request_id = str(Time.get_unix_time_from_system())

	#listen for calibration status from python
	if udp.bind(5007, "127.0.0.1") != OK:
		push_error("Unable to bind calibration port")
		set_process(false)
		return

	#set destination for calibration commands
	udp.set_dest_address("127.0.0.1", 5008)
	message_label.text = "Waiting for tracker..."
	recalibrate_button.pressed.connect(request_calibration)


func _process(delta: float) -> void:
	retry_timer -= delta
	
	#every .5 seconds resent request until python acknowledges it
	if not acknowledged and retry_timer <= 0:
		udp.put_packet(
			("calibrate:" + request_id).to_utf8_buffer()
		)
		retry_timer = 0.5
	
	#get and decode available calibration status packets
	while udp.get_available_packet_count() > 0:
		var data = JSON.parse_string(
			udp.get_packet().get_string_from_utf8()
		)
		
		#only process responses belonging to the current request 
		if data is Dictionary:
			if data.get("request_id") == request_id:
				last_status_ms = Time.get_ticks_msec()
				acknowledged = true
				_update_interface(data)

	#reset the interface if no matching response is received or 
	#if tracker stops responding for more than 2 seconds
	if last_status_ms == -1 or \
		Time.get_ticks_msec() - last_status_ms > 2000:

		acknowledged = false
		hand_detected_label.text = "Unknown"
		calibration_state_label.text = "Disconnected"
		depth_status_label.text = "Unavailable"
		countdown_label.text = "--"
		message_label.text = "Waiting for tracker..."

#update interface using calibration data received from python
func _update_interface(data: Dictionary) -> void:
	var state = data.get("calibration_state", "uncalibrated")
	var detected = data.get("hand_detected", false)
	var valid_depth = data.get("valid_depth", false)
	var seconds = ceili(float(data.get("countdown_ms", 0)) / 1000.0)

	hand_detected_label.text = "Detected" if detected else "Not detected"
	calibration_state_label.text = state.capitalize()
	depth_status_label.text = "Valid" if valid_depth else "Unavailable"
	message_label.text = data.get("calibration_message", "")
	
	#display message depending on calibration state
	match state:
		"countdown":
			countdown_label.text = str(seconds)
		"collecting":
			countdown_label.text = "Hold still"
		"calibrated":
			countdown_label.text = "Complete!"
		_:
			countdown_label.text = "--"
			
# Open game selection once calibration succeeds
	if state == "calibrated" and valid_depth:
		if not transition_requested and not SceneTransition.is_transitioning:
			transition_requested = true

			var menu := load(game_selection_path) as PackedScene
			SceneTransition.change_to(menu)

#generate a new request and reset the communication state 
#that way python can establish a new calibration baseline
func request_calibration() -> void:
	request_id = str(Time.get_unix_time_from_system())
	acknowledged = false
	retry_timer = 0.0
	last_status_ms = -1
	transition_requested = false

#release UDP socket when leaving calibration screen 
func _exit_tree() -> void:
	udp.close()
