class_name WeatherWidget
extends GlassWidget
## Weather: the temperature, sky, today's high and low, a rain heads-up and the next
## three days. On by default. Data from the Weather service (Open-Meteo).

func setup() -> void:
	size = Vector2(522, 196)
	span = 2
	Weather.updated.connect(func(): canvas.queue_redraw())
	Weather.refresh()

func tick_rate() -> float: return 0.0

func _paint() -> void:
	var d: Dictionary = Weather.data
	var place := str(d.get("place", Config.get_s("weather.place")))
	caption(place if place != "" else "Weather")
	if not Weather.has_data():
		var msg := "Finding your weather…"
		if Weather.status == "offline": msg = "Weather is offline"
		elif Weather.status == "no-location": msg = "Couldn't find that city"
		WeatherIcon.draw(canvas, "partly", Vector2(70, 112), 74, _t)
		text(msg, Vector2(130, 118), 20, 600, Tokens.INK_DIM)
		return
	var kind := Weather.icon_kind(int(d.code), bool(d.day))
	WeatherIcon.draw(canvas, kind, Vector2(66, 106), 84, _t)
	# big temperature with a small unit
	var tf := Tokens.font(300)
	var temp := "%d" % int(round(float(d.temp)))
	text(temp, Vector2(118, 128), 68, 300, Tokens.INK)
	var tw := tf.get_string_size(temp, HORIZONTAL_ALIGNMENT_LEFT, -1, 68).x
	text(Weather.unit(), Vector2(122 + tw, 92), 22, 500, Tokens.INK_DIM)
	text(Weather.condition(int(d.code)), Vector2(24, 172), 17, 600, Tokens.INK)
	var hl := "H %s  L %s" % [Weather.temp_text(d.hi), Weather.temp_text(d.lo)]
	var cw := Tokens.font(600).get_string_size(Weather.condition(int(d.code)), HORIZONTAL_ALIGNMENT_LEFT, -1, 17).x
	text(hl, Vector2(34 + cw, 172), 15, 500, Tokens.INK_DIM)
	if str(d.get("rain_text", "")) != "":
		var warn := Weather.is_warning(int(d.code))
		text(("⚠ " if warn else "") + str(d.rain_text), Vector2(118, 150), 15, 700, Tokens.WARN if warn else Color("8fd0ff"))
	# next three days
	var days: Array = d.get("days", [])
	var x0 := 300.0
	for i in range(1, mini(4, days.size())):
		var dd: Dictionary = days[i]
		var x := x0 + (i - 1) * 72.0
		var label := _weekday(str(dd.date))
		text(label, Vector2(x, 72), 14, 700, Tokens.INK_FAINT, HORIZONTAL_ALIGNMENT_CENTER, 60)
		WeatherIcon.draw(canvas, Weather.icon_kind(int(dd.code), true), Vector2(x + 30, 108), 40, _t + i)
		text(Weather.temp_text(dd.hi), Vector2(x, 150), 16, 700, Tokens.INK, HORIZONTAL_ALIGNMENT_CENTER, 60)
		text(Weather.temp_text(dd.lo), Vector2(x, 172), 14, 500, Tokens.INK_DIM, HORIZONTAL_ALIGNMENT_CENTER, 60)

static func _weekday(date: String) -> String:
	var p := date.split("-")
	if p.size() < 3:
		return ""
	var unix := Time.get_unix_time_from_datetime_dict({"year": int(p[0]), "month": int(p[1]), "day": int(p[2]), "hour": 12, "minute": 0, "second": 0})
	var wd: int = Time.get_datetime_dict_from_unix_time(unix).weekday
	return ["SUN", "MON", "TUE", "WED", "THU", "FRI", "SAT"][wd]
