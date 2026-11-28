extends Node
## Weather for the Home widget and the lock screen.
##
## Data comes from Open-Meteo (free, no account or key needed). The location is found
## automatically from the internet connection (an IP lookup), or from a city typed in
## Settings › Widgets. Updates every 30 minutes; the last reading is kept on disk so the
## weather shows straight away after a restart, and while offline.

signal updated()

const CACHE := "user://weather.json"
const REFRESH_S := 1800.0
const FORECAST := "https://api.open-meteo.com/v1/forecast?latitude=%.4f&longitude=%.4f&current=temperature_2m,apparent_temperature,relative_humidity_2m,weather_code,is_day,wind_speed_10m&hourly=precipitation_probability,weather_code&daily=temperature_2m_max,temperature_2m_min,precipitation_probability_max,weather_code,sunrise,sunset&timezone=auto&forecast_days=7&temperature_unit=%s&wind_speed_unit=kmh"
const GEOCODE := "https://geocoding-api.open-meteo.com/v1/search?name=%s&count=1&language=en&format=json"
const IP_LOOKUPS := ["https://ipwho.is/", "https://ipapi.co/json/", "http://ip-api.com/json/"]

var data := {}          # last good reading (see _parse)
var status := ""        # "", "locating", "loading", "offline", "no-location"
var _busy := false
var _t := 0.0

func _ready() -> void:
	_load_cache()
	Config.changed.connect(func(k: String):
		if k == "weather.city" and Config.get_s("weather.city").strip_edges() != Config.get_s("weather.place_for"):
			Config.set_v("weather.lat", 0.0)
			Config.set_v("weather.lon", 0.0)
			refresh(true)
		elif k == "weather.units" and has_data() and str(data.get("units", "c")) != Config.get_s("weather.units"):
			refresh(true))
	# First fetch a few seconds after start-up, once the network is up.
	get_tree().create_timer(4.0).timeout.connect(func(): refresh())

func _process(dt: float) -> void:
	_t += dt
	if _t >= 60.0:
		_t = 0.0
		var age := Time.get_unix_time_from_system() - float(data.get("time", 0))
		if age > REFRESH_S:
			refresh()

func has_data() -> bool:
	return data.has("temp")

func unit() -> String:
	return "°F" if Config.get_s("weather.units") == "f" else "°C"

func temp_text(v) -> String:
	return "%d°" % int(round(float(v)))

## Refresh now (force: ignore the 30-minute cache).
func refresh(force := false) -> void:
	if _busy:
		return
	if not force and has_data() and Time.get_unix_time_from_system() - float(data.get("time", 0)) < REFRESH_S:
		return
	_busy = true
	var lat := Config.get_f("weather.lat")
	var lon := Config.get_f("weather.lon")
	if absf(lat) < 0.0001 and absf(lon) < 0.0001:
		status = "locating"
		updated.emit()
		var city := Config.get_s("weather.city").strip_edges()
		if city != "":
			_get_json(GEOCODE % city.uri_encode(), func(j):
				var res = j.get("results", []) if j is Dictionary else []
				if res is Array and not res.is_empty():
					var r: Dictionary = res[0]
					_set_place(float(r.latitude), float(r.longitude), str(r.get("name", city)))
					_fetch()
				else:
					_busy = false
					status = "no-location" if j != null else "offline"
					updated.emit())
		else:
			_ip_locate(0)
	else:
		_fetch()

func _ip_locate(i: int) -> void:
	if i >= IP_LOOKUPS.size():
		_busy = false
		status = "offline"
		updated.emit()
		return
	_get_json(IP_LOOKUPS[i], func(j):
		if j is Dictionary:
			var lat = j.get("latitude", j.get("lat", null))
			var lon = j.get("longitude", j.get("lon", null))
			if lat != null and lon != null and (float(lat) != 0.0 or float(lon) != 0.0):
				_set_place(float(lat), float(lon), str(j.get("city", "")))
				_fetch()
				return
		_ip_locate(i + 1))

func _set_place(lat: float, lon: float, place: String) -> void:
	Config.set_v("weather.lat", lat)
	Config.set_v("weather.lon", lon)
	Config.set_v("weather.place", place)
	Config.set_v("weather.place_for", Config.get_s("weather.city").strip_edges())

func _fetch() -> void:
	status = "loading"
	var units := "fahrenheit" if Config.get_s("weather.units") == "f" else "celsius"
	var url := FORECAST % [Config.get_f("weather.lat"), Config.get_f("weather.lon"), units]
	_get_json(url, func(j):
		_busy = false
		if j is Dictionary and j.has("current"):
			_parse(j)
			status = ""
			_save_cache()
		else:
			status = "offline"
		updated.emit())

func _parse(j: Dictionary) -> void:
	var cur: Dictionary = j.current
	var daily: Dictionary = j.get("daily", {})
	var hourly: Dictionary = j.get("hourly", {})
	var d := {
		"time": Time.get_unix_time_from_system(),
		"place": Config.get_s("weather.place"),
		"units": Config.get_s("weather.units"),
		"temp": float(cur.get("temperature_2m", 0.0)),
		"feels": float(cur.get("apparent_temperature", 0.0)),
		"humidity": int(cur.get("relative_humidity_2m", 0)),
		"wind": float(cur.get("wind_speed_10m", 0.0)),
		"code": int(cur.get("weather_code", 0)),
		"day": int(cur.get("is_day", 1)) == 1,
		"hi": 0.0, "lo": 0.0, "rain_today": 0, "days": [], "rain_text": "",
	}
	var maxs: Array = daily.get("temperature_2m_max", [])
	var mins: Array = daily.get("temperature_2m_min", [])
	var pmax: Array = daily.get("precipitation_probability_max", [])
	var codes: Array = daily.get("weather_code", [])
	var dates: Array = daily.get("time", [])
	if not maxs.is_empty():
		d.hi = float(maxs[0]); d.lo = float(mins[0])
		d.rain_today = int(pmax[0]) if not pmax.is_empty() and pmax[0] != null else 0
	for i in mini(dates.size(), 7):
		d.days.append({"date": str(dates[i]), "hi": float(maxs[i]) if i < maxs.size() else 0.0,
			"lo": float(mins[i]) if i < mins.size() else 0.0, "code": int(codes[i]) if i < codes.size() and codes[i] != null else 0,
			"rain": int(pmax[i]) if i < pmax.size() and pmax[i] != null else 0})
	# When does rain start? Look at the next 48 hours, then the coming days.
	var hp: Array = hourly.get("precipitation_probability", [])
	var ht: Array = hourly.get("time", [])
	var now_idx := 0
	var now_key := str(cur.get("time", "")).substr(0, 13)
	for i in ht.size():
		if str(ht[i]).substr(0, 13) == now_key:
			now_idx = i
			break
	var cur_code := int(cur.get("weather_code", 0))
	if cur_code in [51, 53, 55, 56, 57, 61, 63, 65, 66, 67, 80, 81, 82, 95, 96, 99]:
		d.rain_text = "Raining now"
	else:
		var now_day := str(cur.get("time", "")).substr(0, 10)
		for i in range(now_idx + 1, mini(now_idx + 48, hp.size())):
			if hp[i] != null and int(hp[i]) >= 55:
				var ts := str(ht[i])
				var hr := int(ts.substr(11, 2))
				var when := ""
				if Config.get_b("appearance.clock_24h"):
					when = "%02d:00" % hr
				else:
					when = "%d %s" % [12 if hr % 12 == 0 else hr % 12, "AM" if hr < 12 else "PM"]
				if ts.substr(0, 10) == now_day:
					d.rain_text = "Rain at " + when
				else:
					d.rain_text = "Rain tomorrow " + when
				break
	if d.rain_text == "":
		var names := ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
		for i in range(2, d.days.size()):
			if int(d.days[i].rain) >= 55:
				var p := str(d.days[i].date).split("-")
				var unix := Time.get_unix_time_from_datetime_dict({"year": int(p[0]), "month": int(p[1]), "day": int(p[2]), "hour": 12, "minute": 0, "second": 0})
				d.rain_text = "Rain on " + names[int(Time.get_datetime_dict_from_unix_time(unix).weekday)]
				break
	data = d

# ------------------------------------------------------------------ text helpers
static func condition(code: int) -> String:
	match code:
		0: return "Clear"
		1: return "Mostly clear"
		2: return "Partly cloudy"
		3: return "Cloudy"
		45, 48: return "Fog"
		51, 53, 55: return "Drizzle"
		56, 57: return "Freezing drizzle"
		61, 63: return "Rain"
		65: return "Heavy rain"
		66, 67: return "Freezing rain"
		71, 73, 75, 77: return "Snow"
		80, 81: return "Showers"
		82: return "Heavy showers"
		85, 86: return "Snow showers"
		95: return "Thunderstorm"
		96, 99: return "Thunderstorm, hail"
	return "—"

## Icon kind for WeatherIcon: sun, moon, partly, partly_night, cloud, fog, drizzle, rain, snow, storm
static func icon_kind(code: int, day: bool) -> String:
	match code:
		0, 1: return "sun" if day else "moon"
		2: return "partly" if day else "partly_night"
		3: return "cloud"
		45, 48: return "fog"
		51, 53, 55, 56, 57: return "drizzle"
		61, 63, 65, 66, 67, 80, 81, 82: return "rain"
		71, 73, 75, 77, 85, 86: return "snow"
		95, 96, 99: return "storm"
	return "cloud"

static func is_warning(code: int) -> bool:
	return code in [65, 66, 67, 82, 86, 95, 96, 99]

# ------------------------------------------------------------------ http
func _get_json(url: String, cb: Callable) -> void:
	var req := HTTPRequest.new()
	req.timeout = 12.0
	add_child(req)
	req.request_completed.connect(func(result: int, code: int, _h, body: PackedByteArray):
		req.queue_free()
		var j = null
		if result == HTTPRequest.RESULT_SUCCESS and code >= 200 and code < 300:
			j = JSON.parse_string(body.get_string_from_utf8())
		cb.call(j))
	if req.request(url, ["User-Agent: FORGE-OS/1.5 (console)"]) != OK:
		req.queue_free()
		cb.call(null)

func _load_cache() -> void:
	if FileAccess.file_exists(CACHE):
		var j = JSON.parse_string(FileAccess.get_file_as_string(CACHE))
		if j is Dictionary and str(j.get("units", "c")) == Config.get_s("weather.units"):
			data = j

func _save_cache() -> void:
	var f := FileAccess.open(CACHE, FileAccess.WRITE)
	if f:
		f.store_string(JSON.stringify(data))
