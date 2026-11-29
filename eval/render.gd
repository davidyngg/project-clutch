extends SceneTree
## Renders the Godot hands for each packet frame, from two cameras: the
## scene's own camera (what the player sees) and one placed like the real
## overhead camera (looking down, user at the top), for side-by-side checks.
## Usage: godot --rendering-driver opengl3 -s eval/render.gd -- <packets.jsonl> <out_dir> [every_n] [first] [last]

func _init() -> void:
	var args := OS.get_cmdline_user_args()
	var every := int(args[2]) if args.size() > 2 else 1
	var first := int(args[3]) if args.size() > 3 else 0
	var last := int(args[4]) if args.size() > 4 else 1 << 30
	root.size = Vector2i(640, 480)
	var scene: Node = load("res://testscene.tscn").instantiate()
	root.add_child(scene)
	await process_frame
	var receiver: Node = scene.get_node("UDPReceiver")
	receiver.set_process(false)
	var view: Basis = receiver._view_basis()
	var game_cam: Camera3D = scene.get_node("WorldEnvironment/Camera3D")
	var top_cam := Camera3D.new()
	top_cam.fov = 40.0
	scene.add_child(top_cam)
	for label in receiver._hands:
		receiver._hands[label].node.set_process(false)
	var fin := FileAccess.open(args[0], FileAccess.READ)
	var last_ts := -1.0
	var n := 0
	while not fin.eof_reached():
		var line := fin.get_line()
		if line.strip_edges() == "":
			continue
		var entry: Dictionary = JSON.parse_string(line)
		var f := int(entry["frame_idx"])
		if f > last:
			break
		var ts := float(entry["timestamp_ms"])
		var dt := 0.05 if last_ts < 0.0 else (ts - last_ts) / 1000.0
		last_ts = ts
		for hand_data in entry["hands"]:
			receiver._apply_hand(hand_data, view)
		var shown: Node3D = null
		for label in receiver._hands:
			var state = receiver._hands[label]
			var hand: Node3D = state.node
			var w := 1.0 - exp(-receiver.SMOOTH_SPEED * dt)
			hand.position = hand.position.lerp(state.target_position, w)
			hand.quaternion = hand.quaternion.slerp(state.target_rotation, w)
			hand._process(dt)
			for hd in entry["hands"]:
				if str(hd["handedness"]) == label:
					shown = hand
		n += 1
		if f < first or (n % every) != 0:
			continue
		var tag := "%05d" % f
		game_cam.current = true
		await RenderingServer.frame_post_draw
		await RenderingServer.frame_post_draw
		root.get_texture().get_image().save_png(args[1].path_join("game_" + tag + ".png"))
		if shown:
			var sk: Skeleton3D = shown.skeleton
			var center := sk.global_transform * sk.get_bone_global_pose(sk.find_bone("middle_1")).origin
			top_cam.global_position = center + Vector3(0, 2.2, 0)
			# Look straight down; screen up = toward the user (+Z).
			top_cam.look_at(center, Vector3(0, 0, 1))
			top_cam.current = true
			await RenderingServer.frame_post_draw
			await RenderingServer.frame_post_draw
			root.get_texture().get_image().save_png(args[1].path_join("top_" + tag + ".png"))
	quit()
