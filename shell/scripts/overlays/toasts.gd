class_name Toasts
extends Control
## Premium notifications: glass cards that drop in at the top right with a bounce,
## a glowing icon orb (or a picture), a title and a line of detail, an optional progress
## bar, and a light that sweeps once across the card. They stack and slide away on their own.
## Over a running game they become smoked glass so they're readable on any scene.

var ingame := false:
	set(v):
		ingame = v
		for it in _items:
			(it.panel as GlassPanel).ingame = v
var _items: Array = []   # {panel, in, life, slot, total, title, body, progress_node}

func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	Shellbus.notify_requested.connect(show_data)

func show_toast(text: String, icon := "info", color := Tokens.ACCENT) -> void:
	show_data({"title": text, "icon": icon, "color": color})

func show_data(d: Dictionary) -> void:
	var title := str(d.get("title", ""))
	var body := str(d.get("body", ""))
	var color: Color = d.get("color", Tokens.ACCENT)
	var w := 470.0
	var h := 92.0 if body != "" else 70.0
	# Long messages (like a reason a drive won't open) get a wider card and two lines.
	var long_title := title.length() > 36 or body.length() > 46
	if long_title:
		w = 660.0
	# Lines each text really needs at this width (measured, not guessed).
	var tlines := 1 if Tokens.font(700).get_string_size(title, HORIZONTAL_ALIGNMENT_LEFT, -1, 19 if long_title else 21).x <= w - 104 else 2
	var blines := 0
	if body != "":
		blines = 1 if Tokens.font(500).get_string_size(body, HORIZONTAL_ALIGNMENT_LEFT, -1, 17).x <= w - 104 else 2
	if long_title:
		h = 30.0 + tlines * 26.0 + blines * 23.0 + (6.0 if body != "" else 0.0)
		h = maxf(h, 92.0 if body != "" else 70.0)
	var p := GlassPanel.new()
	p.radius = 30
	p.focus = 0.4
	p.focus_color = color
	p.body_dim = 0.8
	p.ingame = ingame
	p.size = Vector2(w, h)
	# icon orb or picture
	var orb := Control.new()
	orb.mouse_filter = Control.MOUSE_FILTER_IGNORE
	orb.position = Vector2(16, (h - 52) * 0.5)
	orb.size = Vector2(52, 52)
	var tex: Texture2D = d.get("image", null)
	var url := str(d.get("image_url", ""))
	if tex == null and d.has("appid"):
		tex = Art.get_tex(int(d.appid), "portrait")
	orb.draw.connect(func():
		var t2: Texture2D = tex
		if t2 == null and url != "":
			t2 = Art.get_url_tex(url)
		var c := orb.size * 0.5
		orb.draw_circle(c, 26.0, Color(color, 0.22))
		orb.draw_arc(c, 25.0, 0, TAU, 48, Color(color, 0.9), 2.0, true)
		if t2:
			var r := Rect2(Vector2(6, 6), Vector2(40, 40))
			orb.draw_texture_rect(t2, r, false)
		else:
			pass)
	p.add_child(orb)
	if tex == null and url == "":
		var ic := Icon.make(str(d.get("icon", "info")), 26, color.lightened(0.25))
		ic.position = orb.position + Vector2(13, 13)
		p.add_child(ic)
	var tl := Tokens.label(title, 21 if not long_title else 19, 700)
	tl.position = Vector2(84, 18 if body != "" else 22)
	tl.clip_text = true
	tl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	Tokens.fit(tl, Vector2(w - 104, 28))
	if long_title:
		tl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		tl.max_lines_visible = 2
		tl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		tl.clip_text = true
		tl.position = Vector2(84, 14)
		tl.custom_minimum_size = Vector2(w - 104, 0)
		Tokens.fit(tl, Vector2(w - 104, tlines * 26.0))
	p.add_child(tl)
	if long_title:
		# Once in the tree, pin the width so the text wraps inside the card.
		Tokens.fit(tl, Vector2(w - 104, tlines * 26.0))
		tl.set_deferred("size", Vector2(w - 104, tlines * 26.0))
	if body != "":
		var bl := Tokens.label(body, 17, 500, Tokens.INK_DIM)
		bl.position = Vector2(84, 50 if not long_title else 16.0 + tlines * 26.0 + 6.0)
		bl.clip_text = true
		bl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		if long_title:
			bl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			bl.max_lines_visible = 2
		p.add_child(bl)
		var bh := 24.0 if not long_title else blines * 23.0
		bl.custom_minimum_size = Vector2(w - 104, 0)
		Tokens.fit(bl, Vector2(w - 104, bh))
		bl.set_deferred("size", Vector2(w - 104, bh))
	add_child(p)
	var s := Spring.preset(1.0, &"bouncy")
	s.target = 0.0
	var slot := Spring.preset(110.0, &"snappy")
	var life: float = d.get("duration", 4.5 if not long_title else 7.0)
	# Liquid morphing: the card is born as a droplet that falls out of the top bar and swells
	# into shape (on matte, or with morphing off, it simply slides in as before).
	var drop := Liquid.morph() > 0.0 and not ingame
	var e := Spring.make(0.0, 170.0, 15.0)
	e.target = 1.0
	if drop:
		s.snap(0.0)
		slot.snap(150.0)
	_items.push_front({"panel": p, "in": s, "life": life, "slot": slot, "shine": 0.0, "orb": orb, "drop": drop, "e": e})
	Sfx.play(str(d.get("sound", "notify")), 1.0, -4.0)
	Haptix.ui("notify")
	while _items.size() > 4:
		_items[-1].life = minf(_items[-1].life, 0.05)
		break

func _process(dt: float) -> void:
	var y := 150.0 if not ingame else 60.0
	for i in range(_items.size() - 1, -1, -1):
		var it: Dictionary = _items[i]
		it.life -= dt
		if it.life <= 0.0:
			it["in"].target = 1.4
		if it.life < -0.8:
			it.panel.queue_free()
			_items.remove_at(i)
	for it in _items:
		var p: GlassPanel = it.panel
		var v: float = it["in"].step(dt)
		it.slot.target = y
		var sy: float = it.slot.step(dt)
		p.position = Vector2(size.x - Tokens.SAFE_X * (0.5 if ingame else 1.0) - p.size.x + v * 90.0, sy - maxf(v, 0.0) * 40.0)
		p.modulate.a = clampf(1.0 - absf(v), 0.0, 1.0)
		if it.get("drop", false):
			_droplet(it, p, dt)
		it.shine += dt * 0.9
		p.shine = it.shine if it.shine < 1.3 else -1.0
		(it.orb as Control).queue_redraw()
		y += p.size.y + 14.0

## Droplet entrance: a small bead of glass appears just under the top bar (above the card's
## right side), drips down and swells into the full card; the bead it came from shrinks and
## pinches off. Text fades in only once the glass has nearly reached its shape.
func _droplet(it: Dictionary, p: GlassPanel, dt: float) -> void:
	var e: float = (it.e as Spring).step(dt)
	var m := Liquid.morph()
	var sz := p.size
	var origin := Vector2(sz.x - 64.0, -26.0)            # just below the status icons
	var k := clampf(e, 0.0, 1.25)
	if k >= 0.995 and (it.e as Spring).settled(0.002):
		p.clear_morph()
		it.drop = false
		for c in p.get_children():
			(c as CanvasItem).modulate.a = 1.0
		return
	var grow := clampf(k, 0.0, 1.0)
	var a_size := Vector2(lerpf(46.0, sz.x, grow), lerpf(46.0, sz.y, grow)) * Vector2(1.0 + (k - grow) * 0.12, 1.0 - (k - grow) * 0.2)
	var a_c := origin.lerp(sz * 0.5, clampf(grow * 1.15, 0.0, 1.0))
	var a := Rect2(a_c - a_size * 0.5, a_size)
	var br := lerpf(22.0, 0.0, clampf(grow * 1.6, 0.0, 1.0))
	var b := Rect2(origin - Vector2(br, br), Vector2(br, br) * 2.0)
	if br < 1.0:
		b = Rect2(a.get_center() - Vector2(2, 2), Vector2(4, 4))
	p.set_morph(a, b, minf(30.0, a_size.y * 0.5), br, 18.0 + 20.0 * m)
	var ta := smoothstep(0.7, 1.0, grow)
	for c in p.get_children():
		(c as CanvasItem).modulate.a = ta
