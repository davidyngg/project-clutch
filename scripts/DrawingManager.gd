extends Node3D
## Air Canvas (ported from Oswin's oswin-development branch): pinch thumb and
## index finger to draw a tube in the air where they meet; open them to stop.
## C (Reset) starts the scene over, which clears the drawing.

@onready var receiver = $"../UDPReceiver"

## The hand model that draws, and which tracked hand it is ("Left" or "Right").
@export var hand_path: NodePath = ^"../MANO_RIGHT"
@export var hand_label := "Right"
## Where that hand's HandCollision fingertip colliders are; empty searches the hand.
@export var collision_path: NodePath
@onready var hand: Node = get_node(hand_path)
@onready var collision_root: Node = get_node(collision_path) if not collision_path.is_empty() else hand
## Pinch gap in palm lengths that starts a stroke, and the gap that ends it.
@export var pinch_threshold := 0.25
@export var release_threshold := 0.4
## Key that clears the drawing. Off by default: C resets the whole scene
## (scripts/scene_selector.gd), which clears it too.
@export var clear_key: Key = KEY_NONE
@export var minimum_distance := 0.01
@export var brush_radius := 0.025
@export var tracking_timeout_ms := 300
@export var brush_shader: Shader

var is_drawing := false
var current_stroke: Node3D
var last_seen := -1

var stroke_points := PackedVector3Array()

var brush_material := ShaderMaterial.new()

func _ready() -> void:
	receiver.pinch_updated.connect(_on_pinch_updated)

	brush_material.shader = brush_shader


# PINCH DETECTION

func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo and event.keycode == clear_key:
		clear_drawing()


func clear_drawing() -> void:
	stop_stroke()
	for child in get_children():
		child.queue_free()


func _on_pinch_updated(label: String, distance: float) -> void:
	if label != hand_label:
		return

	last_seen = Time.get_ticks_msec()

	if not is_drawing and distance <= pinch_threshold:
		is_drawing = true
		start_stroke()

	elif is_drawing and distance >= release_threshold:
		stop_stroke()


# FINGERTIP POSITION

func get_tip(body: AnimatableBody3D) -> Variant:
	if body == null:
		return null

	var collider := body.get_child(0) as CollisionShape3D

	if collider == null:
		return null

	var capsule := collider.shape as CapsuleShape3D

	if capsule == null:
		return null

	return collider.to_global(
		Vector3(0, capsule.height * 0.5, 0)
	)


func get_pinch_position() -> Variant:
	var index_tip := collision_root.find_child(
		"index_3_Collider", true, false
	) as AnimatableBody3D

	var thumb_tip := collision_root.find_child(
		"thumb_3_Collider", true, false
	) as AnimatableBody3D

	var index_position: Variant = get_tip(index_tip)
	var thumb_position: Variant = get_tip(thumb_tip)

	if index_position == null or thumb_position == null:
		return null

	return index_position.lerp(thumb_position, 0.5)


# STROKE MANAGEMENT

func start_stroke() -> void:
	stroke_points.clear()

	current_stroke = Node3D.new()
	current_stroke.name = "Stroke"

	add_child(current_stroke)


func stop_stroke() -> void:
	is_drawing = false
	current_stroke = null


# CREATE CYLINDER SEGMENTS

func create_segment(start: Vector3, end: Vector3) -> void:
	var direction := end - start
	var length := direction.length()

	if length <= 0.00001:
		return

	var cylinder := CylinderMesh.new()
	cylinder.top_radius = brush_radius
	cylinder.bottom_radius = brush_radius
	cylinder.height = length
	cylinder.radial_segments = 12
	cylinder.rings = 1

	var segment := MeshInstance3D.new()
	segment.mesh = cylinder
	segment.material_override = brush_material

	current_stroke.add_child(segment)

	segment.position = (start + end) * 0.5
	segment.quaternion = Quaternion(
		Vector3.UP, direction.normalized()
	)


# CREATE ROUNDED JOINTS

func create_joint(point: Vector3) -> void:
	var sphere := SphereMesh.new()
	sphere.radius = brush_radius
	sphere.height = brush_radius * 2.0
	sphere.radial_segments = 12
	sphere.rings = 6

	var joint := MeshInstance3D.new()
	joint.mesh = sphere
	joint.material_override = brush_material

	current_stroke.add_child(joint)
	joint.position = point


# DRAWING LOOP

func _physics_process(_delta: float) -> void:
	if not is_drawing or current_stroke == null:
		return

	if Time.get_ticks_msec() - last_seen > tracking_timeout_ms:
		stop_stroke()
		return

	var pinch_position: Variant = get_pinch_position()

	if pinch_position == null:
		stop_stroke()
		return

	var world_point: Vector3 = pinch_position
	var point := to_local(world_point)

	if stroke_points.size() > 0:
		var previous := stroke_points[-1]

		if point.distance_to(previous) < minimum_distance:
			return

		create_segment(previous, point)

	create_joint(point)
	stroke_points.append(point)
