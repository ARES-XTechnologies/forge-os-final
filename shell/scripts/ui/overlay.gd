class_name Overlay
extends Control
## Base for anything that sits above the screens (guide, keyboard, dialogs, game page).
## Opens on a bouncy spring, takes input focus, and gives it back when closed.

var shell: Shell
var closing := false
var _open: Spring
var from_offset := Vector2(0, 80)     # where it slides in from
var open_scale := 0.94
var covers_screen := false            # full-screen pages hide what's underneath
var _closing_t := 0.0
## Liquid morphing: where (in the panel's own coordinates, 0..1) the glass blob is born.
## (0.5, 0.5) = the middle; the guide uses its top-right corner. Set blob = false to opt out.
var blob := true
var blob_from := Vector2(0.5, 0.5)
var _blob_done := false

func _init() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	modulate.a = 0.0   # nothing shows until the first animated frame has placed everything

func _ready() -> void:
	_open = Spring.preset(0.0, &"bouncy")
	_open.target = 1.0
	build()
	Nav.push(self)
	if covers_screen and shell:
		shell.cover(true)
	Sfx.play("open")
	Haptix.ui("open")
	if shell:
		shell.hint_bar.set_hints(hints())

func close() -> void:
	if closing:
		return
	closing = true
	_open.set_preset(&"stiff")
	_open.target = 0.0
	Nav.pop(self)
	if covers_screen and shell:
		shell.cover(false)
	Sfx.play("close")
	on_close()

func _process(dt: float) -> void:
	# Anchored layouts settle a frame late: wait until we have our real size, so the first
	# frame shown is already in the right place (no flash of a panel in the corner).
	if size.x < 1.0 and not closing:
		return
	var o := _open.step(dt)
	if closing:
		# Never linger: fully gone within a quarter of a second, whatever the spring does.
		_closing_t += dt
		o = minf(o, maxf(1.0 - _closing_t / 0.25, 0.0))
	animate(o, dt)
	if closing and o < 0.03:
		queue_free()
		if shell:
			shell.overlay_closed()

## Default animation: slide + scale + fade for the `content` node.
func animate(o: float, _dt: float) -> void:
	modulate.a = clampf(o * 1.4, 0.0, 1.0)
	var c := get_node_or_null("content") as Control
	if c:
		c.pivot_offset = c.size * 0.5
		c.position = _content_base() + from_offset * (1.0 - o)
		var s := lerpf(open_scale, 1.0, o)
		c.scale = Vector2(s, s)
		if c is GlassPanel and blob:
			_blob(c as GlassPanel, o)

## The panel emerges as a blob of liquid glass: a bead swells, stretches toward its final
## shape (width first, height a beat later, like a drop spreading), wobbles once and settles.
## The contents fade in once the glass has nearly found its shape.
func _blob(c: GlassPanel, o: float) -> void:
	var m := Liquid.morph()
	if m <= 0.0 or covers_screen or (_blob_done and not closing):
		return
	if not closing and o > 0.995 and _open.settled(0.003):
		_blob_done = true
		c.clear_morph()
		for ch in c.get_children():
			(ch as CanvasItem).modulate.a = 1.0
		return
	# less slide/scale: the blob itself is the motion
	c.position = _content_base() + from_offset * (1.0 - o) * 0.25
	c.scale = Vector2.ONE
	var sz := c.size
	var g := clampf(o, 0.0, 1.25)
	var gw := clampf(g, 0.0, 1.0)
	var gh := pow(gw, 1.35)
	var over := maxf(g - 1.0, 0.0)
	var start := minf(110.0, minf(sz.x, sz.y) * 0.5)
	var a_size := Vector2(lerpf(start, sz.x, pow(gw, 0.8)) * (1.0 + over * 0.05), lerpf(start, sz.y, gh) * (1.0 - over * 0.07))
	var origin := (sz * blob_from).clamp(Vector2(start, start) * 0.5, sz - Vector2(start, start) * 0.5)
	var a_c := origin.lerp(sz * 0.5, smoothstep(0.0, 1.0, gw))
	var a := Rect2(a_c - a_size * 0.5, a_size)
	var br := lerpf(start * 0.42, 0.0, clampf(gw * 1.5, 0.0, 1.0))
	var b := Rect2(origin - Vector2(br, br), Vector2(br, br) * 2.0) if br >= 1.0 else Rect2(a_c - Vector2(2, 2), Vector2(4, 4))
	c.set_morph(a, b, minf(c.radius, a_size.y * 0.5), br, 22.0 + 26.0 * m)
	var ta := smoothstep(0.8, 1.0, gw)
	ta *= ta
	for ch in c.get_children():
		(ch as CanvasItem).modulate.a = ta

func _content_base() -> Vector2:
	var c := get_node_or_null("content") as Control
	return (size - c.size) * 0.5 if c else Vector2.ZERO

# ---- overridables
func build() -> void: pass
func on_close() -> void: pass
func hints() -> Array: return [["A", "Select"], ["B", "Back"]]
func nav_action(a: StringName) -> bool:
	if a == &"back":
		close()
	return true
