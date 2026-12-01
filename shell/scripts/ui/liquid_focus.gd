class_name LiquidFocus
extends Node
## A liquid focus for grids and rows of cards (Home, Library).
## While focus moves from one card to another:
##   - a trail of glowing liquid glass flows from the old card to the new one (drawn behind
##     the cards, so you see it around them and as a soft bridge across the gap), and
##   - a water-drop lens rides on top of it and swells whatever is under it.
## When focus lands, both melt away smoothly (no snap). Matte / morph off: nothing extra.
##
## Owner calls set_target() with the focused card's rect (in the parents' coordinates)
## and keeps `offset` / `alpha` up to date.

var offset := Vector2.ZERO        # added to everything (e.g. a sliding row's position)
var alpha := 1.0                  # owner visibility (screen active, fades)
var radius := 30.0
var color := Color(0.6, 0.7, 1.0)

var _flow: GlassPanel
var _drop: LiquidDrop
var _hx: Spring
var _hy: Spring
var _hw: Spring
var _hh: Spring
var _tx: Spring
var _ty: Spring
var _wet: Spring
var _still := 0.0
var _ready_t := false

## behind: where the flowing glass goes (under the cards).
## front: where the water lens goes (over the cards).
func setup(behind: Control, front: Control) -> void:
	_flow = GlassPanel.new()
	_flow.radius = int(radius)
	_flow.bevel = 18
	_flow.edge_bend = 18
	_flow.shadow = 0.0
	_flow.focus = 1.0
	_flow.visible = false
	_flow.mouse_filter = Control.MOUSE_FILTER_IGNORE
	behind.add_child(_flow)
	behind.move_child(_flow, 0)
	_drop = LiquidDrop.new()
	front.add_child(_drop)
	_hx = Spring.make(0.0, 340.0, 33.0)
	_hy = Spring.make(0.0, 340.0, 33.0)
	_hw = Spring.make(100.0, 300.0, 28.0)
	_hh = Spring.make(100.0, 300.0, 28.0)
	_tx = Spring.make(0.0, 120.0, 21.0)
	_ty = Spring.make(0.0, 120.0, 21.0)
	_wet = Spring.make(0.0, 420.0, 41.0)

func set_target(r: Rect2, instant := false) -> void:
	if _hx == null:
		return
	var c := r.get_center()
	_hx.target = c.x
	_hy.target = c.y
	_hw.target = r.size.x
	_hh.target = r.size.y
	_tx.target = c.x
	_ty.target = c.y
	if instant or not _ready_t:
		_ready_t = true
		for s in [_hx, _tx]:
			s.snap(c.x)
		for s in [_hy, _ty]:
			s.snap(c.y)
		_hw.snap(r.size.x)
		_hh.snap(r.size.y)

func _process(dt: float) -> void:
	if _hx == null:
		return
	var hx := _hx.step(dt)
	var hy := _hy.step(dt)
	var hw := _hw.step(dt)
	var hh := _hh.step(dt)
	var tc := Vector2(_tx.step(dt), _ty.step(dt))
	var hc := Vector2(hx, hy)
	var head := Rect2(hc - Vector2(hw, hh) * 0.5 + offset, Vector2(hw, hh))
	var m := Liquid.morph()
	var sep := (tc - hc).length()
	var hv := Vector2(_hx.velocity, _hy.velocity).length()
	var moving := sep > 3.0 or hv > 90.0
	_still = 0.0 if moving else _still + dt
	var wet := Liquid.wet_step(_wet, moving or _still < 0.07, dt)
	var drop_s := wet * Liquid.drop() * alpha * 0.6
	if m <= 0.0 and drop_s <= 0.0:
		_flow.visible = false
		_drop.set_shape(head, radius, 0.0)
		return
	# a fat tail that lags behind and melts in (gentle stretch, never two thin drops)
	var shrink := clampf(1.0 - sep / maxf(maxf(hw, hh) * 4.0, 1.0), 0.74, 1.0)
	var ts := Vector2(hw, hh) * shrink
	var tail := Rect2(tc - ts * 0.5 + offset, ts)
	var box := head.merge(tail)
	var k := Liquid.neck(34.0 + 30.0 * m, sep, minf(hw, hh))
	# flowing glass behind the cards: shows while it's travelling, fades as it lands
	var fa := clampf(sep / 60.0, 0.0, 1.0) * m * alpha
	_flow.visible = fa > 0.01
	if _flow.visible:
		_flow.position = box.position
		_flow.size = box.size
		_flow.radius = int(radius)
		_flow.focus_color = color
		_flow.glass_opacity = fa
		if sep > 0.05:
			_flow.set_morph(Rect2(head.position - box.position, head.size), Rect2(tail.position - box.position, tail.size),
					radius, radius * shrink, k)
		else:
			_flow.clear_morph()
	# water lens on top
	if sep > 0.05 and drop_s > 0.004:
		_drop.set_morph(box, head, tail, radius, radius * shrink, k)
	_drop.set_shape(box, radius, drop_s, (hc - tc).normalized() if sep > 0.5 else Vector2.ZERO)
