class_name WeatherIcon
## Hand-drawn, softly animated weather icons (no image files): sun, moon, clouds, rain,
## snow, storm and fog, drawn with anti-aliased shapes so they stay crisp at any size.

const SUN := Color("ffd36b")
const MOON := Color("e8ecff")
const CLOUD := Color(1, 1, 1, 0.96)
const CLOUD_DARK := Color("c7cfe6")
const RAIN := Color("7cc4ff")
const SNOW := Color(1, 1, 1, 0.95)
const BOLT := Color("ffd24a")

## Draw `kind` centred at c, about s pixels wide. t = seconds, for the gentle motion.
static func draw(ci: CanvasItem, kind: String, c: Vector2, s: float, t: float) -> void:
	match kind:
		"sun":
			_sun(ci, c, s * 0.5, t)
		"moon":
			_moon(ci, c, s * 0.42)
		"partly":
			_sun(ci, c + Vector2(s * 0.16, -s * 0.16), s * 0.34, t)
			_cloud(ci, c + Vector2(-s * 0.06, s * 0.1), s * 0.78, CLOUD)
		"partly_night":
			_moon(ci, c + Vector2(s * 0.18, -s * 0.18), s * 0.28)
			_cloud(ci, c + Vector2(-s * 0.06, s * 0.1), s * 0.78, CLOUD)
		"cloud":
			_cloud(ci, c + Vector2(s * 0.14, -s * 0.12), s * 0.62, Color(CLOUD_DARK, 0.75))
			_cloud(ci, c + Vector2(-s * 0.04, s * 0.06), s * 0.82, CLOUD)
		"fog":
			_cloud(ci, c + Vector2(0, -s * 0.12), s * 0.74, Color(CLOUD, 0.85))
			for i in 3:
				var y := c.y + s * (0.18 + i * 0.12)
				var dx := sin(t * 0.8 + i) * s * 0.04
				ci.draw_line(Vector2(c.x - s * 0.4 + dx, y), Vector2(c.x + s * 0.4 + dx, y), Color(1, 1, 1, 0.7 - i * 0.15), s * 0.055, true)
		"drizzle", "rain":
			_cloud(ci, c + Vector2(0, -s * 0.14), s * 0.84, CLOUD)
			var n := 3 if kind == "drizzle" else 4
			for i in n:
				var ph := fmod(t * 1.6 + i * 0.37, 1.0)
				var x := c.x + (i - (n - 1) * 0.5) * s * 0.2
				var y := c.y + s * (0.16 + ph * 0.3)
				var a := 1.0 - ph
				var l := s * (0.08 if kind == "drizzle" else 0.14)
				ci.draw_line(Vector2(x, y), Vector2(x - l * 0.35, y + l), Color(RAIN, a), s * 0.06, true)
		"snow":
			_cloud(ci, c + Vector2(0, -s * 0.14), s * 0.84, CLOUD)
			for i in 4:
				var ph := fmod(t * 0.6 + i * 0.29, 1.0)
				var x := c.x + (i - 1.5) * s * 0.19 + sin(t * 2.0 + i) * s * 0.03
				var y := c.y + s * (0.18 + ph * 0.28)
				ci.draw_circle(Vector2(x, y), s * 0.045, Color(SNOW, 1.0 - ph * 0.8))
		"storm":
			_cloud(ci, c + Vector2(0, -s * 0.14), s * 0.84, Color(CLOUD_DARK, 1.0))
			var flash := 0.55 + 0.45 * clampf(sin(t * 5.0) * 3.0 - 2.0, 0.0, 1.0)
			var b := PackedVector2Array([c + Vector2(s * 0.02, s * 0.06), c + Vector2(-s * 0.12, s * 0.3),
				c + Vector2(0.0, s * 0.28), c + Vector2(-s * 0.08, s * 0.5), c + Vector2(s * 0.14, s * 0.22),
				c + Vector2(s * 0.02, s * 0.24), c + Vector2(s * 0.1, s * 0.06)])
			ci.draw_colored_polygon(b, Color(BOLT, flash))
		_:
			_cloud(ci, c, s * 0.82, CLOUD)

static func _sun(ci: CanvasItem, c: Vector2, r: float, t: float) -> void:
	# soft glow, slowly turning rays, bright core
	for i in 4:
		ci.draw_circle(c, r * (0.95 - i * 0.08), Color(SUN, 0.05))
	var rot := t * 0.25
	for i in 8:
		var a := rot + i * TAU / 8.0
		var d := Vector2(cos(a), sin(a))
		ci.draw_line(c + d * r * 0.62, c + d * r * 0.86, Color(SUN, 0.95), r * 0.12, true)
	ci.draw_circle(c, r * 0.44, SUN)
	ci.draw_circle(c + Vector2(-r * 0.12, -r * 0.12), r * 0.18, Color(1, 1, 1, 0.35))

static func _moon(ci: CanvasItem, c: Vector2, r: float) -> void:
	# crescent: a full disc with points cut away by a second offset circle
	var pts := PackedVector2Array()
	var off := Vector2(r * 0.45, -r * 0.3)
	for i in 49:
		var a := -PI * 0.5 + i * TAU / 48.0
		var p := Vector2(cos(a), sin(a)) * r
		if (p - off).length() < r * 0.82:
			p = off + (p - off).normalized() * r * 0.82
		pts.append(c + p)
	ci.draw_colored_polygon(pts, MOON)

static func _cloud(ci: CanvasItem, c: Vector2, w: float, col: Color) -> void:
	# a soft cloud from overlapping circles on a rounded base
	var base_h := w * 0.26
	var base := Rect2(c + Vector2(-w * 0.42, 0), Vector2(w * 0.84, base_h))
	var sb := StyleBoxFlat.new()
	sb.bg_color = col
	sb.set_corner_radius_all(int(base_h * 0.5))
	sb.anti_aliasing = true
	ci.draw_style_box(sb, base)
	ci.draw_circle(c + Vector2(-w * 0.2, base_h * 0.35), w * 0.2, col)
	ci.draw_circle(c + Vector2(w * 0.04, -w * 0.02), w * 0.26, col)
	ci.draw_circle(c + Vector2(w * 0.26, base_h * 0.3), w * 0.18, col)
