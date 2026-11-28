class_name LockScreen
extends Overlay
## Lock screen: the wallpaper, a huge liquid-glass clock, the date and weather, and glass
## widgets. Shown when you sign out, lock from the Guide menu, or leave the console idle.
## Any button wakes it; with more than one profile (or after signing out) it continues to
## "Who's playing?".
##
## After a minute it starts to dim, and after a few more the screen goes almost black with
## the clock drifting slowly, so a static image never burns into an OLED / plasma TV.

var sign_out := false
var _back: BackBufferCopy
var _clock: Label
var _clock_mat: ShaderMaterial
var _date: Label
var _canvas: Control
var _hint: Label
var _t := 0.0
var _idle := 0.0
var _dim: Spring
var _style := "glass"
var _bat := -1
var _bat_t := 0.0
var _last_min := -1
var _discs: Array = []

func build() -> void:
	covers_screen = true
	from_offset = Vector2(0, 30)
	open_scale = 1.04
	_style = Config.get_s("lock.clock")
	_dim = Spring.preset(0.0, &"smooth")
	var c := Control.new()
	c.name = "content"
	c.mouse_filter = Control.MOUSE_FILTER_IGNORE
	c.size = size if size.x > 0 else Vector2(1920, 1080)
	add_child(c)
	# The glass clock reads what's behind it, so copy the screen first.
	_back = BackBufferCopy.new()
	_back.copy_mode = BackBufferCopy.COPY_MODE_VIEWPORT
	c.add_child(_back)
	_date = Tokens.label("", 34, 600, Color(1, 1, 1, 0.92))
	_date.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	c.add_child(_date)
	_clock = Label.new()
	_clock.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_clock.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_clock.vertical_alignment = VERTICAL_ALIGNMENT_TOP
	c.add_child(_clock)
	match _style:
		"classic":
			_clock.add_theme_font_override("font", Tokens.font(600))
			_clock.add_theme_font_size_override("font_size", 190)
			_clock.add_theme_color_override("font_color", Color(1, 1, 1, 0.96))
			_clock.add_theme_color_override("font_shadow_color", Color(0, 0, 0, 0.25))
			_clock.add_theme_constant_override("shadow_offset_y", 4)
		"minimal":
			_clock.add_theme_font_override("font", Tokens.font(200))
			_clock.add_theme_font_size_override("font_size", 170)
			_clock.add_theme_color_override("font_color", Color(1, 1, 1, 0.9))
		_:
			# "glass" (flat, default) or "glass3d"
			_clock.add_theme_font_override("font", Tokens.msdf_font(600))
			_clock.add_theme_font_size_override("font_size", 400)
			_clock.add_theme_color_override("font_color", Color.WHITE)
			_clock_mat = ShaderMaterial.new()
			_clock_mat.shader = load("res://shaders/glass_text.gdshader")
			_clock_mat.set_shader_parameter("flat_glass", _style != "glass3d")
			_clock_mat.set_shader_parameter("ui_glass", _style == "flat")
			_apply_glass_settings()
			Config.changed.connect(func(k: String):
				if k.begins_with("appearance.glass"):
					_apply_glass_settings())
			_clock.material = _clock_mat
	# Round widgets are real FORGE glass, so they follow the glass style like everything else.
	for i in 4:
		var g := GlassPanel.new()
		g.radius = 74
		g.bevel = 16
		g.size = Vector2(148, 148)
		g.visible = false
		c.add_child(g)
		_discs.append(g)
	_canvas = Control.new()
	_canvas.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_canvas.draw.connect(_paint)
	c.add_child(_canvas)
	_hint = Tokens.label("Press any button", 20, 600, Color(1, 1, 1, 0.7))
	_hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	c.add_child(_hint)
	Weather.updated.connect(func(): _update_texts())
	Weather.refresh()
	_read_battery()
	_update_texts()
	_layout()
	resized.connect(_layout)

## The flat glass clock uses the same glass recipe and settings as the rest of FORGE.
func _apply_glass_settings() -> void:
	if _clock_mat == null:
		return
	var st: int = maxi(0, ["liquid", "mist", "frosted", "matte"].find(Config.get_s("appearance.glass_style")))
	_clock_mat.set_shader_parameter("ui_style", st)
	_clock_mat.set_shader_parameter("ui_refraction", Config.get_f("appearance.glass_refraction"))
	_clock_mat.set_shader_parameter("ui_dispersion", Config.get_f("appearance.glass_dispersion"))
	_clock_mat.set_shader_parameter("ui_tint", Config.get_f("appearance.glass_tint"))
	_clock_mat.set_shader_parameter("ui_brightness", Config.get_f("appearance.glass_brightness"))
	# Matte is the max-performance style: no copy of the screen is made for it.
	if _back:
		_back.visible = not (_style == "flat" and st == 3)

func _layout() -> void:
	var c := get_node_or_null("content") as Control
	if c == null:
		return
	var sz := size if size.x > 0 else Vector2(1920, 1080)
	c.size = sz
	_canvas.size = sz
	match _style:
		"flat", "glass", "glass3d":
			# tall, narrow glass digits like a phone lock screen
			var stretch := 1.42
			_clock.scale = Vector2(1.0, stretch)
			var fs := int(sz.y * 0.39)
			_clock.add_theme_font_size_override("font_size", fs)
			var h := fs * 1.25
			_clock.size = Vector2(sz.x, h)
			_clock.position = Vector2(0, sz.y * 0.16)
			_clock.pivot_offset = Vector2(sz.x * 0.5, 0)
			if _clock_mat:
				_clock_mat.set_shader_parameter("box_height", h)
				_clock_mat.set_shader_parameter("refract_px", fs * 0.085)
			_date.position = Vector2(0, sz.y * 0.09)
		"classic":
			_clock.scale = Vector2.ONE
			_clock.size = Vector2(sz.x, 240)
			_clock.position = Vector2(0, sz.y * 0.11)
			_date.position = Vector2(0, sz.y * 0.11 + 232)
		_:
			_clock.scale = Vector2.ONE
			_clock.size = Vector2(sz.x, 220)
			_clock.position = Vector2(0, sz.y * 0.14)
			_date.position = Vector2(0, sz.y * 0.14 + 210)
	_date.size = Vector2(sz.x, 48)
	_hint.size = Vector2(sz.x, 30)
	_hint.position = Vector2(0, sz.y - 70)

func _update_texts() -> void:
	var t := Time.get_datetime_dict_from_system()
	var h: int = t.hour
	if not Config.get_b("appearance.clock_24h"):
		h = h % 12
		if h == 0:
			h = 12
	_clock.text = "%d:%02d" % [h, t.minute] if not Config.get_b("appearance.clock_24h") else "%02d:%02d" % [h, t.minute]
	var days := ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
	var months := ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"]
	var date := "%s, %d %s" % [days[t.weekday], t.day, months[t.month - 1]]
	if Weather.has_data() and _style in ["flat", "glass", "glass3d"]:
		date += "      %s %s" % [Weather.temp_text(Weather.data.temp), str(Weather.data.get("place", ""))]
	_date.text = date
	_last_min = t.minute

func _read_battery() -> void:
	_bat = -1
	var d := DirAccess.open("/sys/class/power_supply")
	if d:
		for e in d.get_directories():
			var base := "/sys/class/power_supply/" + e
			if Sys.read_text(base + "/scope").strip_edges() == "Device":
				var cap := Sys.read_text(base + "/capacity").strip_edges()
				if cap.is_valid_int():
					_bat = int(cap)
					return

func _process(dt: float) -> void:
	super._process(dt)
	_t += dt
	_idle += dt
	_bat_t += dt
	if _bat_t > 20.0:
		_bat_t = 0.0
		_read_battery()
	if Time.get_datetime_dict_from_system().minute != _last_min:
		_update_texts()
	# Dim after a minute; nearly dark (with the clock drifting) after five.
	var target := 0.0
	if Config.get_b("lock.dim"):
		if _idle > 300.0:
			target = 0.88
		elif _idle > 60.0:
			target = 0.45
	_dim.target = target
	var dm := clampf(_dim.step(dt), 0.0, 1.0)
	if shell:
		shell.wallpaper.dim.target = dm
	var drift := Vector2(sin(_t * 0.013) * 22.0, cos(_t * 0.011) * 14.0) * smoothstep(0.5, 0.88, dm)
	var cnode := get_node_or_null("content") as Control
	if cnode:
		cnode.modulate = Color(1, 1, 1, 1.0 - dm * 0.45)
		cnode.position += drift - cnode.get_meta("drift", Vector2.ZERO)
		cnode.set_meta("drift", drift)
	_hint.modulate.a = (0.35 + 0.35 * (0.5 + 0.5 * sin(_t * 2.0))) * (1.0 - dm)
	_canvas.queue_redraw()

func animate(o: float, dt: float) -> void:
	modulate.a = clampf(o * 1.3, 0.0, 1.0)
	var c := get_node_or_null("content") as Control
	if c:
		var s := lerpf(open_scale, 1.0, o)
		c.pivot_offset = c.size * 0.5
		c.scale = Vector2(s, s)

# ------------------------------------------------------------------ widgets
func _paint() -> void:
	if not Config.get_b("lock.widgets"):
		for dsc in _discs:
			(dsc as Control).visible = false
		return
	var sz := _canvas.size
	if _style in ["flat", "glass", "glass3d"]:
		_paint_round(sz)
	else:
		for dsc in _discs:
			(dsc as Control).visible = false
		_paint_card(sz)

## Phone-style round glass complications along the bottom.
func _paint_round(sz: Vector2) -> void:
	var items := []
	if Weather.has_data():
		items.append("range")
		items.append("sky")
		items.append("humidity")
	if _bat >= 0:
		items.append("battery")
	if items.is_empty():
		return
	var r := 74.0
	var gap := 64.0
	var total := items.size() * r * 2.0 + (items.size() - 1) * gap
	var x := (sz.x - total) * 0.5 + r
	var y := sz.y - 190.0
	var d: Dictionary = Weather.data
	for i in _discs.size():
		(_discs[i] as Control).visible = i < items.size()
	var di := 0
	for it in items:
		var c := Vector2(x, y)
		if di < _discs.size():
			(_discs[di] as Control).position = c - Vector2(r, r)
		di += 1
		match it:
			"range":
				# today's low → high arc with a dot at the current temperature
				var lo := float(d.lo)
				var hi := float(d.hi)
				var v := clampf((float(d.temp) - lo) / maxf(hi - lo, 0.1), 0.0, 1.0)
				var a0 := PI * 0.75
				var a1 := PI * 2.25
				_canvas.draw_arc(c, r * 0.72, a0, a1, 48, Color(1, 1, 1, 0.25), 7.0, true)
				_canvas.draw_arc(c, r * 0.72, a0, lerpf(a0, a1, v), 48, Color(1, 1, 1, 0.9), 7.0, true)
				var p := c + Vector2(cos(lerpf(a0, a1, v)), sin(lerpf(a0, a1, v))) * r * 0.72
				_canvas.draw_circle(p, 7.0, Color.WHITE)
				_txt("%d" % int(round(float(d.temp))), c + Vector2(-60, 16), 44, 600, 120)
				_txt("%d" % int(round(lo)), c + Vector2(-46, 50), 16, 600, 36, Color(1, 1, 1, 0.75))
				_txt("%d" % int(round(hi)), c + Vector2(10, 50), 16, 600, 36, Color(1, 1, 1, 0.75))
			"sky":
				WeatherIcon.draw(_canvas, Weather.icon_kind(int(d.code), bool(d.day)), c + Vector2(0, -16), 66, _t)
				var rt := str(d.get("rain_text", ""))
				var s := (rt if rt != "" else Weather.condition(int(d.code))).to_upper()
				var cut := s.rfind(" ")
				if s.length() > 12 and cut > 0:
					_txt(s.substr(0, cut), c + Vector2(-66, 36), 13, 700, 132)
					_txt(s.substr(cut + 1), c + Vector2(-66, 53), 13, 700, 132, Color(1, 1, 1, 0.8))
				else:
					_txt(s, c + Vector2(-70, 42), 15, 700, 140)
			"humidity":
				var hv := clampf(float(d.humidity) / 100.0, 0.0, 1.0)
				_canvas.draw_arc(c, r * 0.7, 0, TAU, 64, Color(1, 1, 1, 0.22), 10.0, true)
				_canvas.draw_arc(c, r * 0.7, -PI * 0.5, -PI * 0.5 + TAU * hv, 64, Color("9fd8ff"), 10.0, true)
				_txt("%d%%" % int(d.humidity), c + Vector2(-60, 10), 30, 700, 120)
				_txt("HUMIDITY", c + Vector2(-60, 32), 11, 700, 120, Color(1, 1, 1, 0.7))
			"battery":
				var bv := clampf(_bat / 100.0, 0.0, 1.0)
				var col := Tokens.OK if _bat > 25 else Tokens.BAD
				_canvas.draw_arc(c, r * 0.7, 0, TAU, 64, Color(1, 1, 1, 0.22), 10.0, true)
				_canvas.draw_arc(c, r * 0.7, -PI * 0.5, -PI * 0.5 + TAU * bv, 64, col, 10.0, true)
				_txt("%d%%" % _bat, c + Vector2(-60, 10), 30, 700, 120)
				_txt("CONTROLLER", c + Vector2(-60, 32), 11, 700, 120, Color(1, 1, 1, 0.7))
		x += r * 2.0 + gap

## Desktop-style weather card (classic and minimal clocks).
func _paint_card(sz: Vector2) -> void:
	if not Weather.has_data():
		return
	var d: Dictionary = Weather.data
	var w := 420.0
	var h := 150.0
	var rect := Rect2(Vector2((sz.x - w) * 0.5, sz.y - 120.0 - h), Vector2(w, h))
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.08, 0.09, 0.12, 0.55)
	sb.set_corner_radius_all(22)
	sb.border_color = Color(1, 1, 1, 0.18)
	sb.set_border_width_all(1)
	sb.anti_aliasing = true
	_canvas.draw_style_box(sb, rect)
	var o := rect.position
	_txt(str(d.get("place", "Weather")), o + Vector2(24, 36), 18, 600, 300)
	WeatherIcon.draw(_canvas, Weather.icon_kind(int(d.code), bool(d.day)), o + Vector2(70, 92), 72, _t)
	_txt("%d%s" % [int(round(float(d.temp))), Weather.unit()], o + Vector2(124, 112), 52, 500, 200)
	_txt(Weather.condition(int(d.code)), o + Vector2(250, 84), 18, 600, 160, Color(1, 1, 1, 0.95), HORIZONTAL_ALIGNMENT_RIGHT)
	_txt("%s / %s" % [Weather.temp_text(d.hi), Weather.temp_text(d.lo)], o + Vector2(250, 110), 16, 500, 160, Color(1, 1, 1, 0.75), HORIZONTAL_ALIGNMENT_RIGHT)
	var rt := str(d.get("rain_text", ""))
	if rt != "":
		_txt(("⚠ " if Weather.is_warning(int(d.code)) else "") + rt, o + Vector2(0, 138), 14, 700, w, Color("9fd8ff"), HORIZONTAL_ALIGNMENT_CENTER)

func _glass_disc(c: Vector2, r: float) -> void:
	for i in 6:
		_canvas.draw_circle(c + Vector2(0, 6), r + 6 - i, Color(0, 0, 0, 0.025))
	_canvas.draw_circle(c, r, Color(1, 1, 1, 0.10))
	_canvas.draw_circle(c, r * 0.985, Color(0.75, 0.85, 1.0, 0.06))
	_canvas.draw_arc(c, r - 1.0, 0, TAU, 72, Color(1, 1, 1, 0.28), 2.0, true)
	_canvas.draw_arc(c, r - 2.5, PI * 1.05, PI * 1.6, 24, Color(1, 1, 1, 0.55), 2.5, true)

func _txt(s: String, pos: Vector2, fs: int, w: int, width: float, col := Color.WHITE, align := HORIZONTAL_ALIGNMENT_CENTER) -> void:
	_canvas.draw_string(Tokens.font(w), pos, s, align, width, fs, col)

# ------------------------------------------------------------------ input
func nav_action(_a: StringName) -> bool:
	_unlock()
	return true

func _unlock() -> void:
	if closing:
		return
	Sfx.play("open")
	Haptix.ui("confirm")
	if shell:
		shell.wallpaper.dim.target = 0.0
	close()
	if shell and (sign_out or Profiles.list.size() > 1):
		shell.open_profiles(true)

func on_close() -> void:
	if shell:
		shell.lock_closed()

func hints() -> Array:
	return [["A", "Unlock"]]
