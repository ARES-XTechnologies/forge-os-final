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
	var r := OS.execute_with_pipe(_engine, args)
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
