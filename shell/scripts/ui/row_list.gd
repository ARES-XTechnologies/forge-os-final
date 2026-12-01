class_name RowList
extends Control
## Vertical list of SettingRows with a liquid-glass focus lens that glides between rows
## and a spring-driven scroll that keeps the focused row comfortably in view.

var rows: Array[SettingRow] = []
var index := 0
var active := false
var _content: Control
var _lens: GlassPanel
var _lens_y: Spring
var _lens_h: Spring
var _lens_a: Spring
var _lens_t: Spring        # the "tail" of the liquid highlight (lags behind, then melts in)
var _drop: LiquidDrop
var _wet: Spring          # how "wet" (water swell) the highlight is: 1 moving, melts to 0 at rest
var _still := 0.0         # how long the highlight has been at rest
var _band: Spring         # rubber-band stretch at the ends of the list
var _scroll: Spring
var _clip: Control

func _init() -> void:
	# Mouse: click a row to choose it, wheel to move. Controller/keyboard work as before.
	mouse_filter = Control.MOUSE_FILTER_STOP

func _gui_input(e: InputEvent) -> void:
	if not active:
		return
	if e is InputEventMouseButton and e.pressed:
		match e.button_index:
			MOUSE_BUTTON_WHEEL_UP:
				move(-1)
				accept_event()
			MOUSE_BUTTON_WHEEL_DOWN:
				move(1)
				accept_event()
			MOUSE_BUTTON_LEFT:
				var y: float = e.position.y - _content.position.y
				for i in rows.size():
					var r := rows[i]
					if r.enabled and y >= r.position.y and y < r.position.y + r.row_height:
						if i != index:
							index = i
							_apply()
							Sfx.focus_tick(index)
						handle(&"accept")
						accept_event()
						return

func _ready() -> void:
	clip_contents = false
	_content = Control.new()
	_content.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_content)
	_lens = GlassPanel.new()
	_lens.radius = 26
	_lens.bevel = 16
	_lens.edge_bend = 16
	_lens.shadow = 0.25
	_lens.tint_boost = 0.06
	_lens.focus = 0.4
	_lens.nested = true
	_content.add_child(_lens)
	_lens_y = Spring.preset(0.0, &"snappy")
	_lens_h = Spring.preset(84.0, &"bouncy")
	_lens_a = Spring.preset(0.0, &"smooth")
	_lens_t = Spring.make(42.0, 150.0, 22.0)
	_scroll = Spring.make(0.0, 240.0, 28.0)
	_wet = Spring.make(0.0, 420.0, 41.0)
	_band = Spring.make(0.0, 320.0, 20.0)
	# water-drop lens: drawn after every row, so it can magnify the text under the highlight
	_drop = LiquidDrop.new()
	add_child(_drop)

func set_rows(list: Array) -> void:
	for r in rows:
		r.queue_free()
	rows.clear()
	var y := 0.0
	for r in list:
		var row: SettingRow = r
		_content.add_child(row)
		row.position = Vector2(0, y)
		row.size.x = size.x
		rows.append(row)
		y += row.size.y + 6.0
	_content.size = Vector2(size.x, y)
	# Start on the first row you can act on (not a status/info line).
	index = 0
	while index < rows.size() and (not rows[index].enabled or rows[index].kind == "info"):
		index += 1
	if index >= rows.size():
		index = 0
		while index < rows.size() and not rows[index].enabled:
			index += 1
	_scroll.snap(0.0)
	_apply(true)

func set_active(on: bool) -> void:
	active = on
	_lens_a.target = 1.0 if on else 0.0
	_apply()

func focused_row() -> SettingRow:
	return rows[index] if index < rows.size() else null

func _apply(instant := false) -> void:
	for i in rows.size():
		rows[i].set_focused(active and i == index)
	if index >= rows.size():
		return
	var r := rows[index]
	_lens_y.target = r.position.y
	_lens_h.target = r.row_height
	_lens_t.target = r.position.y + r.row_height * 0.5
	if instant:
		_lens_y.snap(r.position.y)
		_lens_h.snap(r.row_height)
		_lens_t.snap(r.position.y + r.row_height * 0.5)
	# keep focused row in the middle band of the view
	var view := size.y
	var want := _scroll.target
	var top := r.position.y + want
	if top < view * 0.22:
		want = view * 0.22 - r.position.y
	elif top + r.row_height > view * 0.78:
		want = view * 0.78 - r.position.y - r.row_height
	want = clampf(want, minf(0.0, view - _content.size.y - 20.0), 0.0)
	_scroll.target = want
	if instant:
		_scroll.snap(want)

func move(d: int) -> bool:
	var n := index + d
	while n >= 0 and n < rows.size() and not rows[n].enabled:
		n += d
	if n < 0 or n >= rows.size():
		Sfx.play("edge")
		# rubber band: the glass and the list stretch a little past the end, then spring back
		_band.kick(d * 520.0)
		return false
	index = n
	_apply()
	Sfx.focus_tick(index)
	return true

func handle(a: StringName) -> bool:
	match a:
		&"up": return move(-1)
		&"down": return move(1)
		&"page_prev": return move(-mini(6, index))
		&"page_next": return move(mini(6, rows.size() - 1 - index))
	var r := focused_row()
	if a == &"accept" and r and r.enabled:
		# press squish: the glass highlight squeezes and wobbles back like jelly
		_lens_h.kick(-300.0)
	if r and r.handle(a):
		for row in rows:
			if row != r:
				row.refresh()
		return true
	return false

func refresh_all() -> void:
	for r in rows:
		r.refresh()

func _process(dt: float) -> void:
	var band := _band.step(dt)
	var sy := _scroll.step(dt) - band * 0.35
	_content.position.y = sy
	var ly := _lens_y.step(dt)
	var lh := maxf(_lens_h.step(dt), 40.0)
	var lt := _lens_t.step(dt)
	# rubber band: the highlight stretches toward the edge you pushed against
	# (a squished highlight stays centred on its row)
	var head := Rect2(0, ly + (_lens_h.target - lh) * 0.5 + minf(band, 0.0) * 0.5, size.x, lh + absf(band) * 0.5)
	var m := Liquid.morph()
	# "wet" while moving or while you're holding a direction, then a soft melt to flat
	var moving := absf(_lens_y.velocity) > 90.0 or absf(ly - _lens_y.target) > 3.0
	_still = 0.0 if moving else _still + dt
	var wet := Liquid.wet_step(_wet, moving or (Nav.momentum > 0.0 and active) or _still < 0.07, dt)
	# Liquid morphing: a lagging tail stretches out behind the highlight and melts into it.
	# The neck smoothness fades to 0 as they meet, so the outline lands exactly on the bar.
	var tail_c := lerpf(head.get_center().y, lt, m)
	var sep := absf(tail_c - head.get_center().y)
	var box := head
	var tail := head
	if m > 0.0 and sep > 0.05:
		tail = Liquid.tail_rect(head, Vector2(size.x * 0.5, tail_c), true)
		box = head.merge(tail)
		var k := Liquid.neck(30.0 + 30.0 * m, sep, lh)
		_lens.set_morph(Rect2(head.position - box.position, head.size), Rect2(tail.position - box.position, tail.size),
				_lens.radius, _lens.radius, k)
		_drop.set_morph(Rect2(box.position + Vector2(0, sy), box.size), Rect2(head.position + Vector2(0, sy), head.size),
				Rect2(tail.position + Vector2(0, sy), tail.size), _lens.radius, _lens.radius, k)
	else:
		_lens.clear_morph()
	_lens.position = box.position
	_lens.size = box.size
	_lens.glass_opacity = clampf(_lens_a.step(dt), 0.0, 1.0)
	_lens.visible = _lens.glass_opacity > 0.01
	# Water-drop lens follows the wetness (not raw speed), so it never pulses or snaps off
	_drop.set_shape(Rect2(box.position + Vector2(0, sy), box.size), _lens.radius,
			wet * Liquid.drop() * _lens.glass_opacity, Vector2(0, signf(_lens_y.target - ly)))
	for r in rows:
		r.size.x = size.x
		var y := r.position.y + sy
		# fade rows near the clipped edges for a soft scroll mask
		# (measured from the row's middle, so a row never pokes out past the panel's edge)
		var mid := y + r.row_height * 0.5
		var a := clampf(minf(mid / 50.0, (size.y - mid) / 50.0), 0.0, 1.0)
		r.modulate.a = a
		r.visible = a > 0.0
