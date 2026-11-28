extends Node
## FORGE's own console features (AresX Technologies):
##
##   AutoFix       a game that crashes straight away gets known fixes tried automatically
##                 (another Proton, then a DirectX 11 fallback), and FORGE remembers the one
##                 that works.
##   PerfectPace   learns each game's real frame rate and caps it at a rate that divides
##                 evenly into the screen's refresh rate (e.g. 110 fps on 220 Hz), for
##                 perfectly even frame timing. With VRR on it caps just under the refresh.
##   Zero-Stutter  large, persistent shader caches for every game, and Steam keeps
##                 preparing shaders while the console is idle or in Night Shift.
##   Moments       when haptiX hears a burst of big action, the last seconds are saved
##                 as a clip automatically.
##   Night Shift   Rest mode wakes the console at night (3 AM by default) to download game
##                 updates and prepare shaders with the screen dark, then goes back to sleep.

const CONF := "/.config/forge/features.conf"
const QUICK_CRASH_S := 25.0         # a session shorter than this counts as a failed start
const FIXED_AFTER_S := 180.0        # a session this long means the fix worked

var _launch := {}                    # appid -> {time, game}
var _wall := 0.0
var _night := false
var _night_t := 0.0
var _night_quiet := 0.0

func _ready() -> void:
	_wall = Time.get_unix_time_from_system()
	Session.started.connect(_on_started)
	Session.ended.connect(_on_ended)
	Haptix.moment.connect(_on_moment)
	Config.changed.connect(func(k: String):
		if k in ["zerostutter.enabled", "pace.enabled"]:
			write_conf()
		if k == "capture.moments" and Config.get_b("capture.moments") and not Config.get_b("capture.clips"):
			Config.set_v("capture.clips", true))
	write_conf()

func _process(dt: float) -> void:
	# A jump in the wall clock means the console just woke from Rest mode.
	var now := Time.get_unix_time_from_system()
	if now - _wall > 30.0:
		_on_resume()
	_wall = now
	if _night:
		_night_step(dt)

## Settings read by forge-fsr (which every game starts through).
func write_conf() -> void:
	var path := OS.get_environment("HOME") + CONF
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f:
		f.store_string("# Written by FORGE\nZEROSTUTTER=%d\nNATIVE_PAD=%d\n" % [int(Config.get_b("zerostutter.enabled")), int(Config.get_b("haptix.native"))])
	Sys.write_mangohud_conf()

# ------------------------------------------------------------------ launches
func on_launch(g: Dictionary) -> void:
	if bool(g.get("is_app", false)):
		return
	var id := int(g.get("appid", 0))
	_launch[id] = {"time": Time.get_unix_time_from_system(), "game": g}
	# Your own Windows/Linux games: if nothing starts within 2 minutes, that's a failure too.
	if str(g.get("source", "")) in ["local", "usb"]:
		get_tree().create_timer(120.0).timeout.connect(func():
			if _launch.has(id) and not Session.is_playing():
				_launch.erase(id)
				_failed(g, "didn't start"))

func _on_started(g: Dictionary) -> void:
	var id := int(g.get("appid", 0))
	_launch.erase(id)
	g["_started_unix"] = Time.get_unix_time_from_system()

func _on_ended(g: Dictionary) -> void:
	if bool(g.get("is_app", false)):
		return
	var played := Time.get_unix_time_from_system() - float(g.get("_started_unix", Time.get_unix_time_from_system()))
	if played < QUICK_CRASH_S:
		_failed(g, "closed straight away")
	elif played > FIXED_AFTER_S:
		_worked(g)
	if played > 120.0:
		_learn_pace(g, played)

# ------------------------------------------------------------------ AutoFix
## Fix ladder for a game: [{label, kind, value}]
func _ladder(g: Dictionary) -> Array:
	var out := []
	var src := str(g.get("source", "steam"))
	if src == "steam":
		var have := {}
		for o in GameSettings.proton_options():
			have[str(o[0])] = str(o[1])
		for want in ["proton_experimental", "GE-Proton", "proton_9", "proton_hotfix"]:
			for k in have:
				if k == want or (want == "GE-Proton" and k.begins_with("GE-Proton")):
					out.append({"label": "Proton: " + have[k], "kind": "steam_proton", "value": k})
					break
		out.append({"label": "DirectX 11 mode", "kind": "steam_launch", "value": "-dx11"})
	elif src in ["local", "usb"] and str(g.get("kind", "")) == "windows":
		out.append({"label": "GE-Proton", "kind": "local_proton", "value": "GE-Proton"})
		for o in LocalGames.proton_options():
			if str(o[0]).begins_with("steam:") and str(o[0]).contains("Experimental"):
				out.append({"label": str(o[1]), "kind": "local_proton", "value": str(o[0])})
		out.append({"label": "DirectX 11 mode", "kind": "local_args", "value": "-dx11"})
	return out

func _state(id: int) -> Dictionary:
	return ((Config.get_v("autofix.games") as Dictionary).get(str(id), {}) as Dictionary).duplicate(true)

func _save_state(id: int, st: Dictionary) -> void:
	var all: Dictionary = (Config.get_v("autofix.games") as Dictionary).duplicate(true)
	if st.is_empty():
		all.erase(str(id))
	else:
		all[str(id)] = st
	Config.set_v("autofix.games", all)

func _failed(g: Dictionary, why: String) -> void:
	if not Config.get_b("autofix.enabled"):
		return
	var id := int(g.get("appid", 0))
	var st := _state(id)
	if bool(st.get("fixed", false)):
		st.erase("fixed")       # it was fine before; maybe the next fix helps again
	var ladder := _ladder(g)
	var step := int(st.get("step", -1)) + 1
	if ladder.is_empty():
		Shellbus.notify({"title": str(g.get("name", "The game")) + " " + why, "body": "AutoFix has nothing to try for this game.", "icon": "wrench", "color": Tokens.WARN})
		return
	if step >= ladder.size():
		_restore(g, st)
		_save_state(id, {"gave_up": true})
		Shellbus.notify({"title": "AutoFix couldn't fix " + str(g.get("name", "the game")), "body": "Everything was tried and put back as it was.", "icon": "wrench", "color": Tokens.BAD, "duration": 7.0})
		return
	if step == 0:
		st["orig"] = _current(g)
	var fix: Dictionary = ladder[step]
	_apply(g, fix)
	st["step"] = step
	st["label"] = fix.label
	_save_state(id, st)
	Shellbus.notify({"title": "AutoFix: " + str(g.get("name", "game")) + " " + why, "body": "Trying " + str(fix.label) + ". It starts again by itself.", "icon": "wrench", "color": Tokens.ACCENT, "duration": 7.0})
	# Start it again (Steam needs a quiet restart to switch Proton first).
	var delay := 3.0
	if str(fix.kind).begins_with("steam"):
		GameSettings.apply_now()
		delay = 26.0
	get_tree().create_timer(delay).timeout.connect(func():
		if not Session.is_playing():
			SteamLib.play(g))

func _worked(g: Dictionary) -> void:
	var id := int(g.get("appid", 0))
	var st := _state(id)
	if st.has("step") and not bool(st.get("fixed", false)):
		st["fixed"] = true
		_save_state(id, st)
		Shellbus.notify({"title": "AutoFix fixed " + str(g.get("name", "your game")), "body": str(st.get("label", "")) + " is kept for this game.", "icon": "check", "color": Tokens.OK, "sound": "achievement", "duration": 6.0})

func _current(g: Dictionary) -> Dictionary:
	var id := int(g.get("appid", 0))
	if str(g.get("source", "steam")) == "steam":
		return {"proton": str(Config.game_get(id, "proton", "")), "launch": str(Config.game_get(id, "launch", ""))}
	var lg := LocalGames.find(id)
	return {"proton": str(lg.get("proton", "")), "args": str(lg.get("args", ""))}

func _apply(g: Dictionary, fix: Dictionary) -> void:
	var id := int(g.get("appid", 0))
	match str(fix.kind):
		"steam_proton":
			GameSettings.set_proton(id, str(fix.value))
		"steam_launch":
			var cur := str(Config.game_get(id, "launch", ""))
			if not cur.contains(str(fix.value)):
				GameSettings.set_launch_options(id, (cur + " " + str(fix.value)).strip_edges())
		"local_proton":
			LocalGames.update(id, "proton", str(fix.value))
		"local_args":
			var lg := LocalGames.find(id)
			var a := str(lg.get("args", ""))
			if not a.contains(str(fix.value)):
				LocalGames.update(id, "args", (a + " " + str(fix.value)).strip_edges())

func _restore(g: Dictionary, st: Dictionary) -> void:
	var id := int(g.get("appid", 0))
	var orig: Dictionary = st.get("orig", {})
	if str(g.get("source", "steam")) == "steam":
		GameSettings.set_proton(id, str(orig.get("proton", "")))
		GameSettings.set_launch_options(id, str(orig.get("launch", "")))
	else:
		LocalGames.update(id, "proton", str(orig.get("proton", "")))
		LocalGames.update(id, "args", str(orig.get("args", "")))

## Settings › game: forget what AutoFix did for a game and put it back.
func reset_autofix(g: Dictionary) -> void:
	var st := _state(int(g.get("appid", 0)))
	if st.has("orig"):
		_restore(g, st)
	_save_state(int(g.get("appid", 0)), {})

func autofix_text(id: int) -> String:
	var st := _state(id)
	if bool(st.get("gave_up", false)): return "Nothing helped"
	if bool(st.get("fixed", false)): return "Fixed: " + str(st.get("label", ""))
	if st.has("step"): return "Trying: " + str(st.get("label", ""))
	return "Not needed"

# ------------------------------------------------------------------ PerfectPace
## The best even frame cap for a refresh rate and the frame rate a game really holds.
static func pace_cap(refresh: int, low1: float, avg: float, vrr: bool) -> int:
	if refresh <= 0 or low1 <= 0.0:
		return 0
	if vrr:
		# VRR: smooth at any rate; just keep it under the refresh so it never tears or lags
		return 0 if avg < refresh - 3 else refresh - 3
	for n in range(1, 6):
		var d := int(round(float(refresh) / n))
		if d < 30:
			break
		if low1 >= d * 0.97:
			return 0 if n == 1 else d
	return 0

func _learn_pace(g: Dictionary, _played: float) -> void:
	if not Config.get_b("pace.enabled"):
		return
	var id := int(g.get("appid", 0))
	if Config.game_get(id, "fps", null) != null and not ((Config.get_v("pace.games") as Dictionary).has(str(id))):
		return   # you set this game's FPS limit yourself
	var runs := BenchParser.list_runs(Sys.bench_dir)
	if runs.is_empty():
		return
	var newest: Dictionary = runs[0]
	if Time.get_unix_time_from_system() - float(newest.time) > 600.0:
		return
	var r := BenchParser.parse(str(newest.path))
	var ft: PackedFloat32Array = r.get("frametimes", PackedFloat32Array())
	if ft.size() < 600:
		return
	# skip the first 20 s (loading screens, shader warm-up)
	var start := 0
	var acc := 0.0
	while start < ft.size() and acc < 20000.0:
		acc += ft[start]
		start += 1
	var st := BenchParser.stats(ft.slice(start))
	var cap := pace_cap(Sys.display_refresh(), float(st.low1), float(st.avg_fps), Config.get_b("display.vrr"))
	var all: Dictionary = (Config.get_v("pace.games") as Dictionary).duplicate(true)
	var old := int(all.get(str(id), 0))
	all[str(id)] = cap
	Config.set_v("pace.games", all)
	Config.game_set(id, "fps", cap if cap > 0 else null)
	GameSettings.write_per_game_mangohud(id)
	if cap != old and cap > 0:
		Shellbus.notify({"title": "PerfectPace for " + str(g.get("name", "this game")), "body": "Steady %d FPS on your %d Hz screen for perfectly even frames." % [cap, Sys.display_refresh()], "icon": "gauge", "color": Tokens.ACCENT, "duration": 6.0})
	# PerfectPace's own logs aren't benchmarks: tidy them away unless you record benchmarks
	if not Config.get_b("perf.logging"):
		DirAccess.remove_absolute(str(newest.path))

# ------------------------------------------------------------------ Moments
func _on_moment(_score: float) -> void:
	if not Config.get_b("capture.moments") or not Session.is_playing():
		return
	if Session.save_clip(true):
		Shellbus.notify({"title": "Moment saved", "body": "Find it in Media", "icon": "sparkle", "color": Tokens.GOLD, "duration": 2.5})

# ------------------------------------------------------------------ Night Shift
func night_hour() -> int:
	return clampi(Config.get_i("nightshift.hour"), 0, 23)

## Rest mode: with Night Shift on, set the wake-up alarm for tonight first.
func rest() -> void:
	if Config.get_b("nightshift.enabled") and Sys.is_linux:
		var t := Time.get_datetime_dict_from_system()
		var target := {"year": t.year, "month": t.month, "day": t.day, "hour": night_hour(), "minute": 0, "second": 0}
		var unix: int = Time.get_unix_time_from_datetime_dict(target) - int(Time.get_time_zone_from_system().bias) * 60
		var now := Time.get_unix_time_from_system()
		if unix <= now + 600:
			unix += 86400
		Sys.run("sudo", ["-n", "/usr/lib/forge/forge-helper", "wake-at", str(int(unix))])
		await get_tree().create_timer(0.8).timeout
	Sys.power("suspend")

func _on_resume() -> void:
	var h: int = Time.get_datetime_dict_from_system().hour
	if Config.get_b("nightshift.enabled") and h == night_hour() and not Session.is_playing():
		_start_night()

func _start_night() -> void:
	_night = true
	_night_t = 0.0
	_night_quiet = 0.0
	var shell := get_tree().get_first_node_in_group("forge_shell")
	if shell:
		shell.lock()
	# Steam downloads updates and prepares shaders on its own once it's running.
	SteamLib.ensure_steam_quiet()
	Updater.check()

func _night_step(dt: float) -> void:
	_night_t += dt
	# any button: you're here, Night Shift steps aside
	if Nav.idle_seconds() < 2.0 and _night_t > 3.0:
		_night = false
		return
	_night_quiet = _night_quiet + dt if Downloads.active_count() == 0 else 0.0
	# done when nothing has downloaded for 5 minutes (after at least 15), or after an hour
	if (_night_t > 900.0 and _night_quiet > 300.0) or _night_t > 3600.0:
		_night = false
		rest()

func night_active() -> bool:
	return _night
