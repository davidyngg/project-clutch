extends RigidBody3D
## A grabbable physics object (Build Lab cubes). Caps its speed so a hand
## that jumps into it (a tracking glitch, a hand appearing) nudges it rather
## than flinging it across the room, and puts it back if it falls off.

@export var max_speed := 3.0
@export var max_spin := 8.0
## Below this height (world Y) for a second, it is dropped back where it started.
@export var respawn_below := 5.1
## Height it is dropped from when put back (above the highest table setting).
@export var respawn_drop_height := 7.3

var _start := Transform3D.IDENTITY
var _low_since := -1


func _ready() -> void:
	add_to_group("grabbable")
	_start = global_transform


func _physics_process(_delta: float) -> void:
	if freeze or global_position.y >= respawn_below:
		_low_since = -1
		return
	var now := Time.get_ticks_msec()
	if _low_since < 0:
		_low_since = now
	elif now - _low_since > 1000:
		_low_since = -1
		var spot := _start
		spot.origin.y = maxf(spot.origin.y, respawn_drop_height)
		PhysicsServer3D.body_set_state(get_rid(), PhysicsServer3D.BODY_STATE_TRANSFORM, spot)
		linear_velocity = Vector3.ZERO
		angular_velocity = Vector3.ZERO


func _integrate_forces(state: PhysicsDirectBodyState3D) -> void:
	state.linear_velocity = state.linear_velocity.limit_length(max_speed)
	state.angular_velocity = state.angular_velocity.limit_length(max_spin)
