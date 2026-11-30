class_name UpdateScreen
extends Overlay
## Full-screen "Updating FORGE OS" screen, shown from the moment an update starts until
## the console restarts. It can't be closed by accident, warns clearly not to turn the
## console off, shows each step (Download → Unpack → Install → Restart), a real progress
## bar (download size, then the packages being installed) and what's happening right now.

const STEPS := ["Download", "Unpack", "Install", "Restart"]
const PROG := "/run/forge-update.progress"
const PROGLOG := "/run/forge-update.log"

var _card: GlassPanel
var _canvas: Control
var _t := 0.0
var _poll := 0.0
var _detail := ""
var _pkg := Vector2i.ZERO        # packages done / total while installing
var _bar := 0.0                  # shown progress (eased)

func build() -> void:
	covers_screen = true
	add_to_group("forge_update_screen")
	_card = GlassPanel.new()
	_card.radius = 40
	_card.size = Vector2(1040, 560)
	add_child(_card)
	_canvas = Control.new()
	_canvas.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_canvas.size = _card.size
	_canvas.draw.connect(_paint)
	_card.add_child(_canvas)
	Updater.state_changed.connect(func(): _canvas.queue_redraw())
	_layout()
	resized.connect(_layout)

func _layout() -> void:
	var sz := size if size.x > 0 else Vector2(1920, 1080)
	_card.position = (sz - _card.size) * 0.5

func _process(dt: float) -> void:
	super._process(dt)
	_t += dt
	if Updater.phase > 0:
		_last_phase = Updater.phase - 1
	_poll += dt
	if _poll > 0.5:
		_poll = 0.0
		_read_progress()
	var target := _target_progress()
	_bar = lerpf(_bar, target, clampf(dt * 4.0, 0.0, 1.0)) if target >= 0.0 else _bar
	_canvas.queue_redraw()

func _read_progress() -> void:
	if Updater.phase != 3:
		return
	var st := Sys.read_text(PROG).strip_edges()
	if st != "":
		_detail = st.substr(2) if st.length() > 2 and st[0].is_valid_int() else st
	# pacman prints "(12/80) upgrading mesa ..." while it installs
	var txt := Sys.read_text(PROGLOG)
	if txt.length() > 4000:
		txt = txt.substr(txt.length() - 4000)
	var lines := txt.split("\n", false)
	for i in range(lines.size() - 1, -1, -1):
		var ln := lines[i].strip_edges()
		var m := RegEx.create_from_string("^\\((\\s*\\d+)/(\\d+)\\)\\s+(\\S+)\\s+(\\S+)").search(ln)
		if m:
			_pkg = Vector2i(int(m.get_string(1).strip_edges()), int(m.get_string(2)))
			_detail = "%s %s" % [m.get_string(3).capitalize(), m.get_string(4)]
			break

## 0..1, or -1 for "working, no exact number" (an animated bar).
func _target_progress() -> float:
	match Updater.phase:
		1: return Updater.progress
		2: return -1.0
		3: return float(_pkg.x) / _pkg.y if _pkg.y > 0 else -1.0
		4: return 1.0
	return 0.0

func _paint() -> void:
	var c := _canvas
	var w := _card.size.x
	var f7 := Tokens.font(700)
	var f6 := Tokens.font(600)
	var f5 := Tokens.font(500)
	var failed := Updater.phase == -1
	var done := Updater.phase == 4
	# title
	var title := "Update didn't finish" if failed else ("FORGE OS is updated" if done else "Updating FORGE OS")
	c.draw_string(f7, Vector2(64, 108), title, HORIZONTAL_ALIGNMENT_LEFT, w - 128, 52, Tokens.INK)
	var ver := "Version %s" % Updater.latest if Updater.latest != "" else ""
	c.draw_string(f5, Vector2(64, 148), ver, HORIZONTAL_ALIGNMENT_LEFT, w - 128, 22, Tokens.INK_DIM)
	# the warning
	if not failed and not done:
		var pulse := 0.75 + 0.25 * sin(_t * 3.0)
		var wc := Color(Tokens.WARN, pulse)
		var tri := PackedVector2Array([Vector2(78, 186), Vector2(100, 224), Vector2(56, 224)])
		c.draw_colored_polygon(tri, wc)
		c.draw_string(f7, Vector2(74, 220), "!", HORIZONTAL_ALIGNMENT_LEFT, -1, 24, Color(0.1, 0.08, 0.02))
		c.draw_string(f7, Vector2(118, 218), "Don't turn off your console", HORIZONTAL_ALIGNMENT_LEFT, w - 180, 30, wc)
		c.draw_string(f5, Vector2(118, 250), "It restarts by itself when the update is done.", HORIZONTAL_ALIGNMENT_LEFT, w - 180, 19, Tokens.INK_DIM)
	elif failed:
		c.draw_string(f6, Vector2(64, 214), "Nothing was changed: FORGE stayed on the previous version.", HORIZONTAL_ALIGNMENT_LEFT, w - 128, 22, Tokens.INK)
	# steps
	var cur := clampi(Updater.phase - 1, 0, 3) if not failed else clampi(_last_phase, 0, 3)
	var sx := 64.0
	var step_w := (w - 128.0 - 14.0) / (STEPS.size() - 1)
	for i in STEPS.size():
		var x := sx + i * step_w
		var cy := 318.0
		var col := Tokens.INK_FAINT
		var r := 14.0
		if i < cur or done:
			col = Tokens.OK
		elif i == cur:
			col = Tokens.BAD if failed else Tokens.ACCENT
		if i > 0:
			var lc := Tokens.OK if (i <= cur or done) else Color(1, 1, 1, 0.15)
			c.draw_line(Vector2(x - step_w + 22, cy), Vector2(x - 8, cy), lc, 3.0, true)
		if i == cur and not failed and not done:
			c.draw_circle(Vector2(x + 7, cy), r + 6 + 3 * sin(_t * 4.0), Color(col, 0.18))
		c.draw_circle(Vector2(x + 7, cy), r, col)
		if i < cur or done:
			c.draw_polyline(PackedVector2Array([Vector2(x + 1, cy), Vector2(x + 5, cy + 5), Vector2(x + 14, cy - 5)]), Color(0.05, 0.1, 0.06), 3.0, true)
		var lx := clampf(x + 7 - 80, 40.0, w - 200.0)
		var al := HORIZONTAL_ALIGNMENT_CENTER
		c.draw_string(f6, Vector2(lx, cy + 46), STEPS[i], al, 160, 19, Tokens.INK if i <= cur else Tokens.INK_FAINT)
	# progress bar
	var bar := Rect2(64, 410, w - 128, 14)
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(1, 1, 1, 0.12)
	sb.set_corner_radius_all(7)
	c.draw_style_box(sb, bar)
	var fill := StyleBoxFlat.new()
	fill.set_corner_radius_all(7)
	fill.bg_color = Tokens.BAD if failed else (Tokens.OK if done else Tokens.ACCENT)
	if _target_progress() < 0.0 and not failed:
		# working: a soft block sliding back and forth
		var p := 0.5 + 0.5 * sin(_t * 1.8)
		var bw := bar.size.x * 0.28
		c.draw_style_box(fill, Rect2(bar.position.x + (bar.size.x - bw) * p, bar.position.y, bw, bar.size.y))
	else:
		var pw := maxf(bar.size.y, bar.size.x * clampf(_bar, 0.0, 1.0))
		c.draw_style_box(fill, Rect2(bar.position, Vector2(pw, bar.size.y)))
	# what's happening right now
	var line := Updater.status
	if Updater.phase == 3:
		line = _detail if _detail != "" else "Installing FORGE, drivers, Steam and packages…"
		if _pkg.y > 0:
			line = "Package %d of %d · %s" % [_pkg.x, _pkg.y, _detail]
	elif Updater.phase == 1:
		line = "Downloading %s · %d%%" % [Updater.latest, int(Updater.progress * 100.0)]
	c.draw_string(f5, Vector2(64, 470), line, HORIZONTAL_ALIGNMENT_LEFT, w - 128, 20, Tokens.BAD if failed else Tokens.INK_DIM)
	var secs := int(_t)
	var tail := "Press A to close" if failed else "%d:%02d" % [secs / 60, secs % 60]
	c.draw_string(f5, Vector2(64, 512), tail, HORIZONTAL_ALIGNMENT_RIGHT, w - 128, 18, Tokens.INK_FAINT)

var _last_phase := 0

## Nothing closes this screen while the update runs; after a failure, A closes it.
func nav_action(a: StringName) -> bool:
	if Updater.phase == -1 and a in [&"accept", &"back"]:
		close()
	return true

func hints() -> Array:
	return [["A", "Close"]] if Updater.phase == -1 else []
