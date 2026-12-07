extends CanvasLayer

## A restrained, always-on-top CRT pass: thin scanlines and a soft vignette
## over the whole game, menu and run alike. An autoload — like Updater — so
## it survives the menu <-> run scene swap instead of being rebuilt, and
## re-added, per scene.

## Full strength, matching the shader's own defaults. The "crt_intensity" pref
## scales these two.
const SCANLINE_STRENGTH := 0.06
const VIGNETTE_STRENGTH := 0.22

var _material: ShaderMaterial

func _ready() -> void:
	# Above every CanvasLayer either scene builds (ui.gd's default is 1).
	layer = 100
	var rect := ColorRect.new()
	rect.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	rect.color = Color(1.0, 1.0, 1.0, 1.0)
	_material = ShaderMaterial.new()
	_material.shader = load("res://shaders/crt.gdshader")
	rect.material = _material
	add_child(rect)
	apply_intensity(float(SaveGame.prefs()["crt_intensity"]))

## 0 hides the layer, so an off CRT costs no fill; 1 is full strength. Scaled
## from the constants every time, never from the current parameter, or two
## applies at 0.5 would land on 0.25.
func apply_intensity(intensity: float) -> void:
	var k := clampf(intensity, 0.0, 1.0) if is_finite(intensity) else 1.0
	visible = k > 0.0
	_material.set_shader_parameter("scanline_strength", SCANLINE_STRENGTH * k)
	_material.set_shader_parameter("vignette_strength", VIGNETTE_STRENGTH * k)
