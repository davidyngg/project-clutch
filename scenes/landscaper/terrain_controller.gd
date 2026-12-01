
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

# Size of the terrain editing brush
@export var brush_radius: float = 2.5

# Terrain height change per second
@export var sculpt_strength: float = 1.5

# Distance between individual height samples
@export var brush_spacing: float = 0.5


# --------------------------------------------------
# HAND INTERACTION SETTINGS
# --------------------------------------------------

# Maximum distance above terrain for interaction
@export var interaction_distance: float = 3.0

# Minimum horizontal movement before sculpting
@export var movement_threshold: float = 0.15


# --------------------------------------------------
# HAND MOVEMENT TRACKING
# --------------------------------------------------

# Last position where terrain was modified
var last_sculpt_position: Vector2

# Tracks whether a previous position exists
var has_last_sculpt_position: bool = false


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

	# Reset movement tracking when switching modes
	has_last_sculpt_position = false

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

		# Disable terrain editing
		if event.keycode == KEY_1:
			set_mode(TerrainMode.NONE)

		# Raise terrain
		elif event.keycode == KEY_2:
			set_mode(TerrainMode.RAISE)

		# Lower terrain
		elif event.keycode == KEY_3:
			set_mode(TerrainMode.LOWER)


# --------------------------------------------------
# TERRAIN PROXIMITY AND MOVEMENT DETECTION
# --------------------------------------------------

func _physics_process(delta):

	# Stop if editing is disabled
	if current_mode == TerrainMode.NONE:
		has_last_sculpt_position = false
		return

	if terrain == null or hand_tip == null:
		return

	# Get current hand position
	var hand_position = hand_tip.global_position

	# Get terrain height beneath the hand
	var terrain_height = terrain.data.get_height(
		Vector3(
			hand_position.x,
			0.0,
			hand_position.z
		)
	)

	# Check whether position is within terrain
	if not is_finite(terrain_height):
		has_last_sculpt_position = false
		return

	# Calculate vertical distance above terrain
	var height_difference = hand_position.y - terrain_height

	# Check whether hand is within interaction distance
	if height_difference < 0.0:
		has_last_sculpt_position = false
		return

	if height_difference > interaction_distance:
		has_last_sculpt_position = false
		return

	# Get horizontal hand coordinates
	var current_position = Vector2(
		hand_position.x,
		hand_position.z
	)

	# Record initial position
	if not has_last_sculpt_position:

		last_sculpt_position = current_position
		has_last_sculpt_position = true

		return

	# Calculate horizontal movement
	var movement_distance = last_sculpt_position.distance_to(
		current_position
	)

	# Ignore movement below threshold
	if movement_distance < movement_threshold:
		return

	# Update previous position
	last_sculpt_position = current_position

	# Modify terrain
	sculpt_terrain(
		hand_position,
		delta
	)


# --------------------------------------------------
# TERRAIN SCULPTING
# --------------------------------------------------

func sculpt_terrain(center: Vector3, delta: float):

	# Calculate height modification
	var height_change = sculpt_strength * delta

	# Lowering uses a negative height change
	if current_mode == TerrainMode.LOWER:
		height_change *= -1.0

	# Store affected regions
	var regions: Array = []

	# Calculate brush sample counts
	var x_steps = int(ceil(brush_radius / brush_spacing))
	var z_steps = int(ceil(brush_radius / brush_spacing))

	# Iterate through brush area
	for x in range(-x_steps, x_steps + 1):

		for z in range(-z_steps, z_steps + 1):

			var offset_x = x * brush_spacing
			var offset_z = z * brush_spacing

			# Calculate distance from brush center
			var distance = Vector2(
				offset_x,
				offset_z
			).length()

			# Ignore samples outside brush
			if distance > brush_radius:
				continue

			# Calculate sample position
			var sample_position = Vector3(
				center.x + offset_x,
				0.0,
				center.z + offset_z
			)

			# Find terrain region
			var region = terrain.data.get_regionp(
				sample_position
			)

			if region == null:
				continue

			# Mark region as edited
			if not regions.has(region):

				regions.append(region)
				region.set_edited(true)

			# Calculate brush falloff
			var falloff = 1.0 - (
				distance / brush_radius
			)

			# Smooth brush edges
			falloff = falloff * falloff

			# Get existing terrain height
			var old_height = terrain.data.get_height(
				sample_position
			)

			if not is_finite(old_height):
				continue

			# Calculate new terrain height
			var new_height = old_height + (
				height_change * falloff
			)

			# Apply terrain modification
			terrain.data.set_height(
				sample_position,
				new_height
			)

	# Update terrain height maps
	terrain.data.update_maps(
		Terrain3DRegion.TYPE_HEIGHT,
		false
	)

	# Finish editing affected regions
	for region in regions:
		region.set_edited(false)



#produced by ChatGPT

