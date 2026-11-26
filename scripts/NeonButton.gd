extends Button

@onready var neon_effect: ColorRect = $NeonEffect

var shader_material: ShaderMaterial
var glow_tween: Tween

func _ready() -> void:
	pivot_offset = size / 2.0
	button_down.connect(_on_press)
	button_up.connect(_on_release)
	shader_material = neon_effect.material.duplicate() as ShaderMaterial
	neon_effect.material = shader_material

	mouse_entered.connect(_on_hover)
	mouse_exited.connect(_on_exit)

func _on_hover() -> void:
	animate_glow(2.0)

func _on_exit() -> void:
	animate_glow(1.0)

func animate_glow(strength: float) -> void:
	if glow_tween:
		glow_tween.kill()

	glow_tween = create_tween()
	glow_tween.tween_property(
		shader_material,
		"shader_parameter/glow_strength",
		strength,
		0.2
	)
func _on_press() -> void:
	var tween = create_tween()
	tween.tween_property(self, "scale", Vector2(0.96, 0.96), 0.08)

func _on_release() -> void:
	var tween = create_tween()
	tween.tween_property(self, "scale", Vector2.ONE, 0.12)
