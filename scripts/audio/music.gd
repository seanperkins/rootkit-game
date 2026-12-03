extends Node

## Adaptive darksynth music player + beat-quantized ensemble voices.
##
## Plays phase-locked 44.1 kHz stereo Ogg Vorbis stems (120 BPM, A Phrygian)
## routed through BusFx (`Music` bus reverb + pause/card-draft LPF ducking),
## crossfading the high-energy and boss layers against `run.threat()` and
## `run.boss_present()` while preserving playback position across subnet swaps.
## Falls back cleanly to the procedural Synth bed if any stem is unavailable.
##
## Direction of coupling matters. This node polls `run`; `run` never references
## this node. Same rule the Sfx node follows, for the same reason — the tick
## stays reachable headless.

const BusFxScript = preload("res://scripts/audio/bus_fx.gd")

const BUS := "Music"

## Phrygian on A. The flat second is what makes it read as menace rather than
## as sadness, and it is the mode most associated with this kind of fiction.
const ROOT_HZ := 55.0
const SCALE := [0, 1, 3, 5, 7, 8, 10]

## Four bars, as scale degrees. i - i - VI - v: it does not resolve, which is
## the point; a run has no cadence until ICE dies.
const PROGRESSION := [0, 0, 5, 4]

const BPM_CALM := 88.0
const BPM_HOT := 124.0
const BPM_STEMS := 120.0
const STEM_LOOP_SEC := 16.0

## Eighth notes.
const STEPS_PER_BAR := 8
const VOICES := 8

const STEM_DIR := "res://audio/music/"
const STEM_KEYS := [
	"hub_ambient",
	"subnet1_base", "subnet1_high",
	"subnet2_base", "subnet2_high",
	"subnet3_base", "subnet3_high",
	"boss_layer",
]
const RUN_STEM_KEYS := [
	"subnet1_base", "subnet1_high",
	"subnet2_base", "subnet2_high",
	"subnet3_base", "subnet3_high",
	"boss_layer",
]

var run: Node2D:
	set(value):
		if is_instance_valid(run): run.feel.drain_voice()
		run = value
		if is_instance_valid(run): run.feel.drain_voice()

const VOICE_DEGREES := [0, 0, 4, 0, 2, 4, 0, 2, 4, 7]
const VOICE_OCTAVES := [0, 1, 2, 0, 1, 2, 1, 1, 1, 1]
var _ensemble: Array[AudioStreamPlayer] = []
var _voice_bank: Dictionary = {}
var _ensemble_allowed := false
static var _listeners: Array[WeakRef] = []

var _bass: Array[AudioStreamWAV] = []
var _arp: Array[AudioStreamWAV] = []
var _pedal: Array[AudioStreamWAV] = []
var _tick: AudioStreamWAV

var _players: Array[AudioStreamPlayer] = []
var _next := 0

var _stem_base: AudioStreamPlayer
var _stem_high: AudioStreamPlayer
var _stem_boss: AudioStreamPlayer
var _active_subnet := 0
var _stems_started := false
var _stem_high_gain := 0.0
var _stem_boss_gain := 0.0
var _cutoff_hz := BusFxScript.MUSIC_CUTOFF_OPEN

var _clock := 0.0
var _step := 0
var _bpm := BPM_CALM
## Smoothed, and only sampled at bar lines: threat swings every tick as the
## swarm dies and respawns, and an arrangement that followed it sample by sample
## would flutter.
var _threat := 0.0
var _bar_threat := 0.0
var _rng := RandomNumberGenerator.new()

static var _stems_cache: Dictionary = {}
static var _stems_loaded := false

static func ensure_bus() -> int:
	BusFxScript.ensure_all()
	return AudioServer.get_bus_index(BUS)

static func load_stem(path: String) -> AudioStreamOggVorbis:
	var key := path.get_file().get_basename()
	if _stems_cache.has(key):
		return _stems_cache[key]
	var stream: AudioStreamOggVorbis = null
	if ResourceLoader.exists(path):
		var loaded := load(path)
		if loaded is AudioStreamOggVorbis:
			stream = loaded
	if stream == null and FileAccess.file_exists(path):
		stream = AudioStreamOggVorbis.load_from_file(path)
	if stream != null:
		stream.loop = true
		if key in STEM_KEYS:
			_stems_cache[key] = stream
	return stream

static func _ensure_stems_cache() -> void:
	if _stems_loaded:
		return
	_stems_loaded = true
	for key in STEM_KEYS:
		load_stem(STEM_DIR + key + ".ogg")

static func _gain_to_db(gain: float) -> float:
	if gain < 0.001:
		return -60.0
	return linear_to_db(maxf(gain, 0.0001))

func _has_stems() -> bool:
	for key in RUN_STEM_KEYS:
		if not _stems_cache.has(key) or _stems_cache[key] == null:
			return false
	return true

static func apply_volume(linear: float) -> void:
	var idx := AudioServer.get_bus_index(BUS)
	if idx < 0:
		return
	# Clear on BOTH mute edges, even if both happen between beat steps.
	if AudioServer.is_bus_mute(idx) != (linear <= 0.0):
		var keep: Array[WeakRef] = []
		for listener in _listeners:
			var node = listener.get_ref()
			if node != null:
				node._discard_ensemble()
				keep.append(listener)
		_listeners = keep
	AudioServer.set_bus_mute(idx, linear <= 0.0)
	AudioServer.set_bus_volume_db(idx, linear_to_db(maxf(linear, 0.0001)))

static func semitones(degree: int, octave: int = 0) -> int:
	return SCALE[posmod(degree, SCALE.size())] + 12 * (octave + int(floor(float(degree) / SCALE.size())))

static func voice_pitch(index: int, root: int) -> float:
	if index == Feel.VOICE_CHASE: return 1.0
	return pow(2.0, float(semitones(root + VOICE_DEGREES[index], VOICE_OCTAVES[index]) - 12 * VOICE_OCTAVES[index]) / 12.0)

func _hz(degree: int, octave: int) -> float:
	var semis: float = float(SCALE[degree % SCALE.size()]) \
		+ 12.0 * float(octave + degree / SCALE.size())
	return ROOT_HZ * pow(2.0, semis / 12.0)

static var _streams_cache: Dictionary = {}

func _ready() -> void:
	_rng.randomize()
	ensure_bus()
	BusFxScript.set_music_cutoff(BusFxScript.MUSIC_CUTOFF_OPEN)
	_cutoff_hz = BusFxScript.MUSIC_CUTOFF_OPEN
	_ensure_stems_cache()

	_stem_base = AudioStreamPlayer.new()
	_stem_base.bus = BUS
	_stem_base.volume_db = 0.0
	add_child(_stem_base)
	_stem_high = AudioStreamPlayer.new()
	_stem_high.bus = BUS
	_stem_high.volume_db = -60.0
	add_child(_stem_high)
	_stem_boss = AudioStreamPlayer.new()
	_stem_boss.bus = BUS
	_stem_boss.volume_db = -60.0
	add_child(_stem_boss)

	if _streams_cache.is_empty():
		var c_bass: Array[AudioStreamWAV] = []
		var c_arp: Array[AudioStreamWAV] = []
		var c_pedal: Array[AudioStreamWAV] = []
		for d in SCALE.size():
			# Bass: long, soft, low. The floor the rest sits on.
			c_bass.append(Synth.build({"wave": Synth.Wave.SAW,
				"f0": _hz(d, 0), "f1": _hz(d, 0) * 0.995, "dur": 1.1,
				"attack": 0.06, "decay": 0.25, "sustain": 0.55, "release": 0.5,
				"gain": 0.30}))
			# Arp: short plucks two octaves up.
			c_arp.append(Synth.build({"wave": Synth.Wave.SQUARE,
				"f0": _hz(d, 2), "f1": _hz(d, 2), "dur": 0.16,
				"attack": 0.004, "decay": 0.05, "sustain": 0.35, "release": 0.09,
				"gain": 0.13}))
		# The pedal is deliberately OUTSIDE the scale — a tritone against the root.
		# It is the sound of something being in the arena that should not be.
		for k in 2:
			c_pedal.append(Synth.build({"wave": Synth.Wave.SAW,
				"f0": ROOT_HZ * pow(2.0, (6.0 + 12.0 * float(k)) / 12.0),
				"f1": ROOT_HZ * pow(2.0, (6.0 + 12.0 * float(k)) / 12.0) * 1.01,
				"dur": 1.6, "attack": 0.4, "decay": 0.3, "sustain": 0.7,
				"release": 0.6, "noise": 0.12, "gain": 0.22}))
		var c_tick := Synth.build({"wave": Synth.Wave.NOISE, "f0": 180.0, "f1": 90.0,
			"dur": 0.06, "attack": 0.001, "decay": 0.02, "sustain": 0.2,
			"release": 0.03, "noise": 1.0, "gain": 0.16})
		_streams_cache = {"bass": c_bass, "arp": c_arp, "pedal": c_pedal, "tick": c_tick}
	_bass = _streams_cache["bass"]
	_arp = _streams_cache["arp"]
	_pedal = _streams_cache["pedal"]
	_tick = _streams_cache["tick"]

	for i in VOICES:
		var p := AudioStreamPlayer.new()
		p.bus = BUS
		add_child(p)
		_players.append(p)
	_voice_bank = Synth.build_bank()
	for i in Feel.VOICE_COUNT:
		var player := AudioStreamPlayer.new()
		player.bus = BUS
		add_child(player)
		_ensemble.append(player)
	_listeners.append(weakref(self))
	apply_volume(float(SaveGame.prefs().get("volume_music", 0.5)))
	_discard_ensemble()
	_ensemble_allowed = ensemble_allowed()
	_bpm = BPM_STEMS if _has_stems() else BPM_CALM
	if _has_stems() and is_instance_valid(run) and run.alive and not run.won and not run._session.ended:
		_sync_stems(0.0)

func _play(stream: AudioStreamWAV, pitch: float = 1.0) -> void:
	if stream == null:
		return
	var p: AudioStreamPlayer = _players[_next]
	_next = (_next + 1) % _players.size()
	p.stream = stream
	p.pitch_scale = pitch
	p.play()

func _sync_stems(udt: float) -> void:
	if not _has_stems() or not is_instance_valid(run):
		return
	var target_sub := clampi(int(run.subnet), 1, 3)
	if not _stems_started:
		_active_subnet = target_sub
		_stem_base.stream = _stems_cache["subnet%d_base" % target_sub]
		_stem_high.stream = _stems_cache["subnet%d_high" % target_sub]
		_stem_boss.stream = _stems_cache["boss_layer"]
		_stem_base.volume_db = 0.0
		_stem_high.volume_db = _gain_to_db(_stem_high_gain)
		_stem_boss.volume_db = _gain_to_db(_stem_boss_gain)
		_stem_base.play(0.0)
		_stem_high.play(0.0)
		_stem_boss.play(0.0)
		_stems_started = true
	elif target_sub != _active_subnet:
		var pos := fposmod(_stem_base.get_playback_position(), STEM_LOOP_SEC)
		_active_subnet = target_sub
		_stem_base.stream = _stems_cache["subnet%d_base" % target_sub]
		_stem_high.stream = _stems_cache["subnet%d_high" % target_sub]
		_stem_base.play(pos)
		_stem_high.play(pos)
		if not _stem_boss.playing:
			_stem_boss.play(pos)

	var high_target := 0.0
	if run.phase == run.Phase.FIGHTING:
		high_target = clampf((_threat - 0.25) / 0.50, 0.0, 1.0)
	_stem_high_gain = lerpf(_stem_high_gain, high_target, minf(udt * 2.5, 1.0))
	_stem_high.volume_db = _gain_to_db(_stem_high_gain)

	var boss_target := 1.0 if run.boss_present() else 0.0
	_stem_boss_gain = lerpf(_stem_boss_gain, boss_target, minf(udt * 2.0, 1.0))
	_stem_boss.volume_db = _gain_to_db(_stem_boss_gain)

func _stop_stems() -> void:
	if _stem_base != null and _stem_base.playing:
		_stem_base.stop()
	if _stem_high != null and _stem_high.playing:
		_stem_high.stop()
	if _stem_boss != null and _stem_boss.playing:
		_stem_boss.stop()
	_stems_started = false

func _process(dt: float) -> void:
	_sync_ensemble()
	if not is_instance_valid(run):
		return
	# The frame delta, clamped. The hitstop no longer touches a process-global
	# time scale — it freezes the world for whole ticks while presentation clocks
	# like this one keep running — so there is nothing to divide back out.
	var udt: float = minf(dt, 0.1)

	_threat = lerpf(_threat, run.threat(), minf(udt * 1.5, 1.0))

	# Silence rather than a sad cadence: the run summary is the beat, and music
	# under it would be scoring a defeat the player already feels.
	if not run.alive or run.won or run._session.ended:
		_stop_stems()
		return

	var ducked: bool = run.paused or run.user_paused
	var cutoff_target := BusFxScript.MUSIC_CUTOFF_DUCKED if ducked else BusFxScript.MUSIC_CUTOFF_OPEN
	_cutoff_hz = lerpf(_cutoff_hz, cutoff_target, minf(udt * 8.0, 1.0))
	BusFxScript.set_music_cutoff(_cutoff_hz)

	if _has_stems():
		_sync_stems(udt)

	_clock += udt
	var spb := 60.0 / _bpm * 0.5
	while _clock >= spb:
		_clock -= spb
		_on_step()
		spb = 60.0 / _bpm * 0.5

func _on_step() -> void:
	_sync_ensemble()
	# Hitch policy: the first catch-up step takes the pending mask; later
	# steps in that same burst are empty. Events are never backdated.
	var mask: int = run.feel.drain_voice() if is_instance_valid(run) else 0
	if not is_instance_valid(run): return
	var in_bar := _step % STEPS_PER_BAR
	if in_bar == 0:
		# Sampled once a bar. Tempo included — a continuously-lerped BPM
		# audibly warbles.
		_bar_threat = _threat
		_bpm = BPM_STEMS if _has_stems() else lerpf(BPM_CALM, BPM_HOT, _bar_threat)

	var bar := (_step / STEPS_PER_BAR) % PROGRESSION.size()
	var root: int = PROGRESSION[bar]
	if ensemble_allowed():
		for index in Feel.VOICE_COUNT:
			if mask & (1 << index) == 0: continue
			var pool: Array = _voice_bank[Feel.VOICE_IDS[index]]
			var player := _ensemble[index]
			player.stream = pool[_rng.randi() % pool.size()]
			player.pitch_scale = voice_pitch(index, root)
			player.play()

	if not _has_stems():
		# BASS — always. This is the layer that makes it music rather than an
		# effects bed, so it plays at zero threat too.
		if in_bar == 0:
			_play(_bass[root % _bass.size()])

		# PULSE — the heartbeat. Quarter notes, in from the first sign of pressure.
		if _bar_threat > 0.12 and in_bar % 2 == 0:
			_play(_tick, 1.0 if in_bar == 0 else 0.92)

		# OFFBEAT — doubles the pulse once things are busy.
		if _bar_threat > 0.55 and in_bar % 2 == 1:
			_play(_tick, 0.84)

		# ARP — the melodic layer, and the clearest signal that a wave is on you.
		# Density rises with threat rather than switching on: at 0.4 it is every
		# fourth eighth, at 1.0 it is every one.
		if _bar_threat > 0.32:
			var every: int = 4 if _bar_threat < 0.55 else (2 if _bar_threat < 0.8 else 1)
			if in_bar % every == 0:
				var d: int = root + [0, 2, 4, 2, 5, 4, 2, 0][in_bar]
				_play(_arp[d % _arp.size()],
					1.0 if _rng.randf() > 0.2 else 2.0)

		# PEDAL — a tritone against the root, held under a boss fight. Outside the
		# scale on purpose: it is the arrangement saying something is wrong.
		if run.boss_present() and in_bar == 0:
			_play(_pedal[_rng.randi() % _pedal.size()])

	_step += 1

func ensemble_allowed() -> bool:
	if not is_instance_valid(run): return false
	var bus := AudioServer.get_bus_index(BUS)
	return bus >= 0 and not AudioServer.is_bus_mute(bus) and run.alive and not run.won \
		and not run._session.ended and not run._session.terminated and not run.paused \
		and run.transfer_ticks == 0 and not (run.user_paused and run._session.role == NetworkSession.Role.SOLO)

func _discard_ensemble() -> void:
	if is_instance_valid(run): run.feel.drain_voice()
	for player in _ensemble: player.stop()

func _sync_ensemble() -> void:
	var allowed := ensemble_allowed()
	if not allowed or allowed != _ensemble_allowed: _discard_ensemble()
	_ensemble_allowed = allowed

func _exit_tree() -> void:
	_stop_stems()
	BusFxScript.set_music_cutoff(BusFxScript.MUSIC_CUTOFF_OPEN)
	_discard_ensemble()
	var keep: Array[WeakRef] = []
	for listener in _listeners:
		var node = listener.get_ref()
		if node != null and node != self: keep.append(listener)
	_listeners = keep
