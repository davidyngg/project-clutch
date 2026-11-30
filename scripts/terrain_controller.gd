
extends Node3D

# --------------------------------------------------
# TERRAIN REFERENCES
# --------------------------------------------------

@export var terrain: Terrain3D
@export var hand_tip: Marker3D

# --------------------------------------------------
# TERRAIN MODES
# --------------------------------------------------

enum TerrainMode {
	NONE,
	RAISE,
	LOWER
}

@export var current_mode: TerrainMode = TerrainMode.NONE

# --------------------------------------------------
# SCULPTING SETTINGS
# --------------------------------------------------

@export var brush_radius: float = 2.0

# Terrain height change per second
@export var sculpt_strength: float = 1.5

# Distance between individual height samples
@export var brush_spacing: float = 0.5

# Maximum distance between hand and terrain
@export var contact_distance: float = 0.3

# --------------------------------------------------
# INITIALIZATION
# --------------------------------------------------

func _ready():
	if terrain == null:
		push_error("Terrain3D reference is missing!")
		return

	if hand_tip == null:
		push_error("Hand contact marker is missing!")
		return

	print("Hand Terrain Controller initialized.")


# --------------------------------------------------
# MODE SWITCHING
# --------------------------------------------------

func set_mode(new_mode: TerrainMode):
	current_mode = new_mode

	match current_mode:
		TerrainMode.NONE:
			print("Terrain mode: NONE")

		TerrainMode.RAISE:
			print("Terrain mode: RAISE")

		TerrainMode.LOWER:
			print("Terrain mode: LOWER")


# --------------------------------------------------
# KEYBOARD CONTROLS
# --------------------------------------------------

func _input(event):
	if event is InputEventKey and event.pressed and not event.echo:

		if event.keycode == KEY_1:
			set_mode(TerrainMode.NONE)

		elif event.keycode == KEY_2:
			set_mode(TerrainMode.RAISE)

		elif event.keycode == KEY_3:
			set_mode(TerrainMode.LOWER)


# --------------------------------------------------
# TERRAIN CONTACT CHECK
# --------------------------------------------------

func _physics_process(delta):

	if current_mode == TerrainMode.NONE:
		return

	if terrain == null or hand_tip == null:
		return

	var hand_position = hand_tip.global_position

	# Get terrain height beneath the hand
	var terrain_height = terrain.data.get_height(
		Vector3(hand_position.x, 0.0, hand_position.z)
	)

	# Check that the position is within the terrain
	if not is_finite(terrain_height):
		return

	# Determine whether the hand is touching the terrain
	var distance = hand_position.y - terrain_height

	if distance < -contact_distance:
		return

	if distance > contact_distance:
		return

	# Modify the terrain
	sculpt_terrain(
		hand_position,
		delta
	)


# --------------------------------------------------
# TERRAIN SCULPTING
# --------------------------------------------------

func sculpt_terrain(center: Vector3, delta: float):

	var height_change = sculpt_strength * delta

	# Lowering uses a negative height change
	if current_mode == TerrainMode.LOWER:
		height_change *= -1.0

	var regions = []

	# Find the terrain region containing the center
	var center_region = terrain.data.get_regionp(center)

	if center_region == null:
		return

	# Mark region as being edited
	center_region.set_edited(true)

	# Iterate across the brush area
	var x_steps = int(ceil(brush_radius / brush_spacing))
	var z_steps = int(ceil(brush_radius / brush_spacing))

	for x in range(-x_steps, x_steps + 1):
		for z in range(-z_steps, z_steps + 1):

			var offset_x = x * brush_spacing
			var offset_z = z * brush_spacing

			var distance = Vector2(
				offset_x,
				offset_z
			).length()

			# Ignore positions outside the brush
			if distance > brush_radius:
				continue

			var sample_position = Vector3(
				center.x + offset_x,
				0.0,
				center.z + offset_z
			)

			# Smooth falloff from the center
			var falloff = 1.0 - (
				distance / brush_radius
			)

			# Smooth the brush edges
			falloff = falloff * falloff

			# Read existing height
			var old_height = terrain.data.get_height(
				sample_position
			)

			if not is_finite(old_height):
				continue

			# Apply height modification
			var new_height = old_height + (
				height_change * falloff
			)

			terrain.data.set_height(
				sample_position,
				new_height
			)

	# Update terrain rendering
	terrain.data.update_maps(
		Terrain3DRegion.TYPE_HEIGHT,
		false
	)

	# Mark region as finished editing
	center_region.set_edited(false)

#produce by chatGPT
