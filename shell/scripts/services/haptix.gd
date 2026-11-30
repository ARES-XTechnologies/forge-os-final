extends Node
## haptiX — FORGE's immersive haptics (AresX Technologies).
##
## In games: runs the haptiX engine (system/forge-haptix) while a game is playing. It
## listens to the game's sound and turns it into touch on every controller, with 3D
## direction, premium motor shaping for cheap pads, DualSense HD haptics and adaptive
## triggers. See system/src/forge-haptix.c.
##
## In FORGE: designed menu haptics, each action has its own feel (a light tick when moving,
## a firm click on select, a soft double tap on back...). Cheap motors get a short spin-up
## kick and a minimum strength so every effect is actually felt.

signal moment(score: float)
signal status_changed()

const ENGINE := "/usr/lib/forge/forge-haptix"

var devices := 0
var hd := false
var running := false
var _pid := 0
var _pipe: FileAccess = null
var _thread: Thread = null
var _engine := ENGINE

func _ready() -> void:
	if not FileAccess.file_exists(_engine):
		_engine = ProjectSettings.globalize_path("res://").path_join("../system/forge-haptix").simplify_path()
	Session.started.connect(_on_started)
	Session.ended.connect(func(_g): stop())
	Config.changed.connect(func(k: String):
		if k.begins_with("haptix.") and running and Session.is_playing():
			# settings changed mid-game: restart the engine with them
			stop()
			_on_started(Session.current))

func available() -> bool:
	return Sys.is_linux and FileAccess.file_exists(_engine)

## Strength for a game: its own setting, else the console's.
func strength_for(appid: int) -> float:
	var per: Dictionary = Config.get_v("haptix.games")
	if per.has(str(appid)):
		return float(per[str(appid)])
	return Config.get_f("haptix.strength")

func _on_started(g: Dictionary) -> void:
	if not Config.get_b("haptix.enabled") or not available():
		return
	if bool(g.get("is_app", false)):
		return
	var k := strength_for(int(g.get("appid", 0)))
	if k <= 0.01:
		return
	start(k)

func start(k: float) -> void:
	stop()
	var args := PackedStringArray([
		"--mode", Config.get_s("haptix.mode"),
		"--strength", "%.2f" % k,
		"--spatial", "1" if Config.get_b("haptix.spatial") else "0",
		"--hd", "1" if Config.get_b("haptix.hd") else "0",
		"--triggers", "1" if Config.get_b("haptix.triggers") else "0",
		"--moments", "1" if Config.get_b("capture.moments") else "0"])
	# The engine's own messages (controllers found, problems) go to the haptiX log.
	_log("start: " + " ".join(args))
	var cmd := "exec %s %s 2>>%s" % [_q(_engine), " ".join(Array(args).map(func(a): return _q(str(a)))), _q(log_path())]
	var r := OS.execute_with_pipe("/bin/sh", PackedStringArray(["-c", cmd]))
	if r.is_empty() or r.get("stdio") == null:
		return
	_pipe = r["stdio"]
	_pid = int(r.get("pid", 0))
	running = true
	_thread = Thread.new()
	_thread.start(_read_loop.bind(_pipe))

func stop() -> void:
	if _pid > 0:
		OS.kill(_pid)
	_pid = 0
	running = false
	if _thread != null:
		var th := _thread
		_thread = null
		# the engine was stopped, so its output closes and the reader ends straight away
		th.wait_to_finish()
	_pipe = null
	devices = 0
	hd = false
	status_changed.emit()

func _read_loop(pipe: FileAccess) -> void:
	while pipe != null and pipe.is_open():
		var line := pipe.get_line()
		if line == "" and pipe.eof_reached():
			break
		_on_line.call_deferred(line.strip_edges())
		if pipe.get_error() != OK and pipe.get_error() != ERR_FILE_EOF:
			break

func _on_line(line: String) -> void:
	var p := line.split(" ", false)
	if p.is_empty():
		return
	match p[0]:
		"DEVICES":
			devices = int(p[1]) if p.size() > 1 else 0
			hd = p.size() > 3 and p[3] == "1"
			status_changed.emit()
		"MOMENT":
			moment.emit(float(p[1]) if p.size() > 1 else 0.0)

# ------------------------------------------------------------------ diagnostics
## Controllers as the system sees them, for Settings > haptiX > Controllers:
## [{path, name, conn ("USB cable" | "2.4 GHz dongle" | "Bluetooth" | "Other"), rumble, note, id}]
var pads: Array = []
var scanned := false
var _scan_thread: Thread = null

static func _q(s: String) -> String:
	return "'" + s.replace("'", "'\\''") + "'"

func log_path() -> String:
	var home := OS.get_environment("HOME")
	var dir := (home if home != "" else OS.get_user_data_dir()).path_join(".local/share/forge/logs")
	DirAccess.make_dir_recursive_absolute(dir)
	return dir.path_join("haptix.log")

func _log(text: String) -> void:
	var p := log_path()
	var f := FileAccess.open(p, FileAccess.READ_WRITE) if FileAccess.file_exists(p) else FileAccess.open(p, FileAccess.WRITE)
	if f == null:
		return
	# keep the log small: start over past 256 KB
	if f.get_length() > 262144:
		f.close()
		f = FileAccess.open(p, FileAccess.WRITE)
		if f == null:
			return
	f.seek_end()
	f.store_line("[%s] %s" % [Time.get_datetime_string_from_system(), text])
	f.close()

## Look for controllers (on a worker thread); `done` is called on the main thread.
func scan(done: Callable = Callable()) -> void:
	if not available():
		pads = []
		scanned = true
		if done.is_valid():
			done.call()
		return
	if _scan_thread != null:
		return
	_scan_thread = Thread.new()
	_scan_thread.start(func():
		var out := []
		OS.execute(_engine, PackedStringArray(["--list"]), out, true)
		_scan_done.call_deferred(out[0] if not out.is_empty() else "", done))

func _scan_done(text: String, done: Callable) -> void:
	if _scan_thread != null:
		_scan_thread.wait_to_finish()
		_scan_thread = null
	var list := []
	var notes := {}
	for line in text.split("\n", false):
		if line.begins_with("PAD "):
			var f := line.substr(4).split("\t")
			if f.size() < 5:
				continue
			list.append({"path": f[0], "bus": f[1], "rumble": f[2] == "1", "id": f[3], "name": f[4]})
		elif line.begins_with("NOTE "):
			var sp := line.substr(5).split(" ", false, 1)
			if sp.size() == 2:
				notes[sp[0]] = sp[1]
	for p in list:
		p["conn"] = _conn(p)
		p["note"] = notes.get(p.path, "")
		p["hint"] = _hint(p)
	pads = list
	scanned = true
	_log("scan: " + (", ".join(list.map(func(p): return "%s [%s, %s, rumble %s]" % [p.name, p.conn, p.id, "yes" if p.rumble else "no"])) if not list.is_empty() else "no controllers"))
	status_changed.emit()
	if done.is_valid():
		done.call()

static func _conn(p: Dictionary) -> String:
	match str(p.bus):
		"bluetooth":
			return "Bluetooth"
		"usb":
			var n := str(p.name).to_lower()
			for w in ["wireless", "receiver", "dongle", "2.4", "adapter"]:
				if w in n:
					return "2.4 GHz dongle"
			return "USB cable"
	return "Other"

## A plain-language fix when a controller can't vibrate.
static func _hint(p: Dictionary) -> String:
	if p.rumble:
		if "permission" in str(p.get("note", "")):
			return "Found, but FORGE isn't allowed to vibrate it. Run a FORGE system update."
		return ""
	var n := str(p.name).to_lower()
	if p.bus == "bluetooth":
		if "gamesir" in n or "cyclone" in n or "nova" in n or "t4" in n:
			return "GameSir pads have no vibration over Bluetooth on Linux. Use the 2.4 GHz dongle or a USB cable in XInput mode (Home light green; hold View + Menu to switch)."
		return "This controller has no vibration over Bluetooth in its current mode. Try its USB cable or wireless dongle, or switch it to XInput / Xbox mode."
	return "Its current mode has no vibration. Switch it to XInput / Xbox mode (see its manual), or try another cable."

## Play a short test vibration on one controller. done(ok: bool, message: String)
func test_pad(path: String, done: Callable) -> void:
	var th := Thread.new()
	th.start(func():
		var out := []
		OS.execute(_engine, PackedStringArray(["--pulse", path]), out, true)
		var s: String = out[0].strip_edges() if not out.is_empty() else "PULSE FAIL no answer from haptiX"
		_test_done.call_deferred(th, path, s, done))

func _test_done(th: Thread, path: String, s: String, done: Callable) -> void:
	th.wait_to_finish()
	var ok := s.begins_with("PULSE OK")
	var msg := "Vibrating" if ok else s.trim_prefix("PULSE FAIL").strip_edges()
	_log("test %s: %s" % [path, s])
	done.call(ok, msg)

func _exit_tree() -> void:
	if _pid > 0:
		OS.kill(_pid)
	_pid = 0

# ------------------------------------------------------------------ menu haptics
## Designed patterns: [[weak, strong, ms, gap_ms_after], ...]
const PATTERNS := {
	"move": [[0.30, 0.0, 16, 0]],
	"tick": [[0.36, 0.0, 18, 0]],
	"confirm": [[0.0, 0.75, 26, 10], [0.45, 0.0, 34, 0]],
	"back": [[0.30, 0.0, 18, 55], [0.22, 0.0, 16, 0]],
	"open": [[0.20, 0.10, 30, 0]],
	"toggle_on": [[0.45, 0.0, 22, 18], [0.0, 0.35, 24, 0]],
	"toggle_off": [[0.0, 0.30, 22, 18], [0.25, 0.0, 18, 0]],
	"slider": [[0.24, 0.0, 12, 0]],
	"error": [[0.0, 0.6, 40, 60], [0.0, 0.6, 40, 60], [0.0, 0.6, 40, 0]],
	"notify": [[0.26, 0.0, 28, 80], [0.38, 0.0, 36, 0]],
	"lock": [[0.0, 0.55, 50, 0], [0.0, 0.25, 70, 0]],
	"launch": [[0.0, 0.30, 70, 0], [0.0, 0.50, 70, 0], [0.0, 0.75, 70, 0], [0.30, 0.95, 120, 0]],
	"achievement": [[0.4, 0.2, 40, 60], [0.6, 0.4, 50, 60], [0.8, 0.6, 90, 0]],
}

func ui(kind: String) -> void:
	if not Config.get_b("feedback.haptics"):
		return
	var pat: Array = PATTERNS.get(kind, PATTERNS["tick"])
	_play(pat)

func _play(pat: Array) -> void:
	for step in pat:
		raw(float(step[0]), float(step[1]), int(step[2]))
		var wait := int(step[2]) + int(step[3])
		if wait > 0 and step != pat.back():
			await get_tree().create_timer(wait / 1000.0).timeout

## One vibration on every connected controller, shaped so cheap motors feel crisp:
## a minimum strength they really spin at, and a short spin-up kick.
func raw(weak: float, strong: float, ms: int) -> void:
	if not Config.get_b("feedback.haptics"):
		return
	var k := Config.get_f("feedback.haptic_strength") * 1.6
	var w := _shape(weak * k)
	var s := _shape(strong * k)
	for id in Input.get_connected_joypads():
		Input.start_joy_vibration(id, minf(1.0, w * 1.35), minf(1.0, s * 1.35), 0.012)
	if ms > 12:
		await get_tree().create_timer(0.012).timeout
		for id in Input.get_connected_joypads():
			Input.start_joy_vibration(id, w, s, (ms - 12) / 1000.0)

static func _shape(v: float) -> float:
	if v <= 0.01:
		return 0.0
	return clampf(0.16 + 0.84 * pow(clampf(v, 0.0, 1.0), 0.8), 0.0, 1.0)
