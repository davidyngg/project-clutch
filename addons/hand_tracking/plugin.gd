@tool
extends EditorPlugin
## Adds the Hand Tracking dock. The HandTracker node registers itself through
## its class_name, so it shows up in the Add Node dialog.

const Dock = preload("res://addons/hand_tracking/dock.gd")

var _dock: Control


func _enter_tree() -> void:
	_dock = Dock.new()
	add_control_to_dock(DOCK_SLOT_RIGHT_UL, _dock)


func _exit_tree() -> void:
	if _dock:
		_dock.shutdown()
		remove_control_from_docks(_dock)
		_dock.queue_free()
		_dock = null
