extends SceneTree
## Headless replay: feeds sender packets through the real udp_receiver.gd /
## ManoHand.gd code and exports each hand's 21 joints in world space.
## Usage: godot --headless -s eval/replay.gd -- <packets.jsonl> <out.jsonl> [exact|live]

const JOINT_BONES = [
	"wrist", "thumb_1", "thumb_2", "thumb_3", "", "index_1", "index_2", "index_3", "",
	"middle_1", "middle_2", "middle_3", "", "ring_1", "ring_2", "ring_3", "",
	"pinky_1", "pinky_2", "pinky_3", ""]

func _init() -> void:
	var args := OS.get_cmdline_user_args()
	var mode := args[2] if args.size() > 2 else "exact"
	var scene: Node = load("res://testscene.tscn").instantiate()
	root.add_child(scene)
	await process_frame
	var receiver: Node = scene.get_node("UDPReceiver")
	receiver.set_process(false)
	var view: Basis = receiver._view_basis()
	for label in receiver._hands:
		var hand = receiver._hands[label].node
		hand.set_process(false)
		if mode == "exact":
			hand.finger_smoothing = 0.0
	var fin := FileAccess.open(args[0], FileAccess.READ)
	var fout := FileAccess.open(args[1], FileAccess.WRITE)
	var last_ts := -1.0
	while not fin.eof_reached():
		var line := fin.get_line()
		if line.strip_edges() == "":
			continue
		var entry: Dictionary = JSON.parse_string(line)
		var ts := float(entry["timestamp_ms"])
		var dt := 0.05 if last_ts < 0.0 else (ts - last_ts) / 1000.0
		last_ts = ts
		var seen := {}
		for hand_data in entry["hands"]:
			receiver._apply_hand(hand_data, view)
			seen[str(hand_data["handedness"])] = true
		var out_hands := []
		for label in receiver._hands:
			var state = receiver._hands[label]
			var hand = state.node
			if mode == "exact":
				hand.position = state.target_position
				hand.quaternion = state.target_rotation
			else:
				var w := 1.0 - exp(-receiver.SMOOTH_SPEED * dt)
				hand.position = hand.position.lerp(state.target_position, w)
				hand.quaternion = hand.quaternion.slerp(state.target_rotation, w)
				hand._process(dt)
			if not seen.has(label):
				continue
			out_hands.append({"handedness": label, "joints": _joints(hand)})
		fout.store_line(JSON.stringify({"frame_idx": entry["frame_idx"], "hands": out_hands}))
	fout.close()
	var v := {"x": [view.x.x, view.x.y, view.x.z], "y": [view.y.x, view.y.y, view.y.z], "z": [view.z.x, view.z.y, view.z.z]}
	var vf := FileAccess.open(args[1] + ".view.json", FileAccess.WRITE)
	vf.store_string(JSON.stringify(v))
	vf.close()
	quit()


func _joints(hand: Node3D) -> Array:
	var sk: Skeleton3D = hand.skeleton
	var xf := sk.global_transform
	var out := []
	for i in range(21):
		var bone_name: String = JOINT_BONES[i]
		var p: Vector3
		if bone_name != "":
			p = sk.get_bone_global_pose(sk.find_bone(bone_name)).origin
		else:
			# Fingertip: continue the last bone's rest direction at 80% of the
			# previous segment's length, carried by the last bone's pose.
			var last := sk.find_bone(JOINT_BONES[i - 1])
			var prev := sk.find_bone(JOINT_BONES[i - 2])
			var r_last := sk.get_bone_global_rest(last)
			var r_prev := sk.get_bone_global_rest(prev)
			var tip_rest := r_last.origin + (r_last.origin - r_prev.origin) * 0.8
			p = sk.get_bone_global_pose(last) * (r_last.affine_inverse() * tip_rest)
		var w := xf * p
		out.append([w.x, w.y, w.z])
	return out
