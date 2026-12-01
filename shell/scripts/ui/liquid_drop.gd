class_name LiquidDrop
extends Control
## Water-drop lens layer. Put it *after* the content it should magnify (same parent),
## then call set_shape() every frame with the moving highlight's rect and a strength.
## It switches itself off (no screen copy, no draw) when the strength is ~0, so a list
## that isn't moving costs nothing.

const SHADER := preload("res://shaders/liquid_drop.gdshader")
const PAD := 24.0

var _copy: BackBufferCopy
var _rect: ColorRect
var _mat: ShaderMaterial
var _morph := false

func _init() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_mat = ShaderMaterial.new()
	_mat.shader = SHADER
	_rect = ColorRect.new()
	_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_rect.material = _mat
	add_child(_rect)
	visible = false

## r: the highlight's rect in this node's parent coordinates. strength 0..1.
func set_shape(r: Rect2, radius: float, strength: float, dir := Vector2(0, 1)) -> void:
	if strength <= 0.004:
		_morph = false
		if visible:
			visible = false
			# no screen copy at all while idle (the copy node only exists while sliding)
			if _copy:
				_copy.queue_free()
				_copy = null
		return
	visible = true
	if _copy == null:
		_copy = BackBufferCopy.new()
		_copy.copy_mode = BackBufferCopy.COPY_MODE_VIEWPORT
		add_child(_copy)
		move_child(_copy, 0)
	position = r.position - Vector2(PAD, PAD)
	size = r.size + Vector2(PAD, PAD) * 2.0
	_rect.position = Vector2.ZERO
	_rect.size = size
	_mat.set_shader_parameter("size", size)
	_mat.set_shader_parameter("rect_pos", Vector2(PAD, PAD))
	_mat.set_shader_parameter("rect_size", r.size)
	_mat.set_shader_parameter("radius", radius)
	_mat.set_shader_parameter("strength", clampf(strength, 0.0, 1.0))
	_mat.set_shader_parameter("dir", dir.normalized() if dir.length() > 0.001 else Vector2.ZERO)
	_mat.set_shader_parameter("morph", _morph)
	_morph = false

## Optional: melt the drop into the same two-shape outline as the glass (call before set_shape).
## box is the rect you'll pass to set_shape (the union of a and b); all in parent coordinates.
func set_morph(box: Rect2, a: Rect2, b: Rect2, ra: float, rb: float, k: float) -> void:
	var c := box.get_center()
	_mat.set_shader_parameter("morph_a", Vector4(a.get_center().x - c.x, a.get_center().y - c.y, a.size.x * 0.5, a.size.y * 0.5))
	_mat.set_shader_parameter("morph_b", Vector4(b.get_center().x - c.x, b.get_center().y - c.y, b.size.x * 0.5, b.size.y * 0.5))
	_mat.set_shader_parameter("morph_ra", ra)
	_mat.set_shader_parameter("morph_rb", rb)
	_mat.set_shader_parameter("morph_k", k)
	_morph = true
