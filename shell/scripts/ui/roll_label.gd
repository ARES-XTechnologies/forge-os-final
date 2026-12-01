class_name RollLabel
extends Label
## A label whose characters roll like a drum when they change (clock digits, percentages):
## the old digit slides up and fades out while the new one rises in from below, each digit
## a beat after the one before it. Unchanged characters stay perfectly still.

const DURATION := 0.46

var _old := ""
var _t := 1.0

static func make(t: String, size: int, weight := 400, color := Tokens.INK) -> RollLabel:
	var l := RollLabel.new()
	l.text = t
	l.add_theme_font_override("font", Tokens.font(weight))
	l.add_theme_font_size_override("font_size", size)
	l.add_theme_color_override("font_color", color)
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return l

func _init() -> void:
	# keep the label's layout and size from its full text; while rolling, we draw the text
	# ourselves (the label's own drawing is hidden), otherwise it draws normally (ellipsis etc.)
	visible_characters_behavior = TextServer.VC_CHARS_AFTER_SHAPING

func roll_to(s: String) -> void:
	if s == text:
		return
	_old = text
	text = s
	_t = 0.0 if _old != "" and not Config.get_b("motion.reduce") else 1.0
	visible_characters = 0 if _t < 1.0 else -1
	queue_redraw()

func _process(dt: float) -> void:
	if _t < 1.0:
		_t = minf(1.0, _t + dt * Config.anim_speed() / DURATION)
		if _t >= 1.0:
			visible_characters = -1
		queue_redraw()

static func _ease(x: float) -> float:
	# ease-out with a soft settle
	var c := 1.4
	x = clampf(x, 0.0, 1.0) - 1.0
	return 1.0 + (c + 1.0) * x * x * x + c * x * x

func _draw() -> void:
	var font := get_theme_font("font")
	var fs := get_theme_font_size("font_size")
	var col := get_theme_color("font_color")
	if font == null or _t >= 1.0:
		return
	var ascent := font.get_ascent(fs)
	var h := font.get_height(fs)
	var x := 0.0
	if horizontal_alignment == HORIZONTAL_ALIGNMENT_RIGHT:
		x = size.x - font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, fs).x
	elif horizontal_alignment == HORIZONTAL_ALIGNMENT_CENTER:
		x = (size.x - font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, fs).x) * 0.5
	var y := ascent
	if vertical_alignment == VERTICAL_ALIGNMENT_CENTER:
		y = (size.y - h) * 0.5 + ascent
	elif vertical_alignment == VERTICAL_ALIGNMENT_BOTTOM:
		y = size.y - h + ascent
	var changed := 0
	for i in text.length():
		var c := text[i]
		var w := font.get_string_size(c, HORIZONTAL_ALIGNMENT_LEFT, -1, fs).x
		var o := _old[i] if i < _old.length() else ""
		if _t >= 1.0 or o == c:
			draw_string(font, Vector2(x, y), c, HORIZONTAL_ALIGNMENT_LEFT, -1, fs, col)
		else:
			# each changed digit starts a little after the previous one
			var lt := clampf((_t - changed * 0.12) / maxf(1.0 - changed * 0.12, 0.3), 0.0, 1.0)
			changed += 1
			var e := _ease(lt)
			var travel := h * 0.62
			if o != "":
				draw_string(font, Vector2(x, y - e * travel), o, HORIZONTAL_ALIGNMENT_LEFT, -1, fs,
						Color(col, col.a * clampf(1.0 - e * 1.4, 0.0, 1.0)))
			draw_string(font, Vector2(x, y + (1.0 - e) * travel), c, HORIZONTAL_ALIGNMENT_LEFT, -1, fs,
					Color(col, col.a * clampf(e * 1.3, 0.0, 1.0)))
		x += w
