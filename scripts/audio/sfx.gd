extends Node

## The only part of the audio path that touches the scene tree.
##
## The simulation NEVER holds a reference to this node. `run.gd` appends event
## ids to `feel.sfx` — a plain string list on a pure RefCounted — and this node
## drains it. That boundary is deliberate and it is the most expensive thing
## here to reverse: hooks reach into every combat, economy and lifecycle path,
## and coupling them to a node would take the whole tick out of headless reach.

const BusFxScript = preload("res://scripts/audio/bus_fx.gd")

const BUS := "SFX"

## Per-id ceiling, plays per second. Overflow is DROPPED, never queued.
const RATE_LIMIT := {
	"hit_light": 11.0,
	"hit_medium": 11.0,
	"hit_heavy": 11.0,
	"kill": 12.0,
	"pickup": 7.0,
	"flip": 8.0,
}
const DEFAULT_RATE := 20.0

## Two-tier voice pool: 14 general combat voices + 6 protected priority voices
## so dense hit/pickup storms never steal a voice from hero fanfares or bosses.
const GENERAL_VOICES := 14
const PRIORITY_VOICES := 6
const VOICES := GENERAL_VOICES + PRIORITY_VOICES

## Ascending minor-pentatonic XP shard combo pitch steps (semitones).
const PICKUP_SCALE := [0, 2, 3, 5, 7, 10, 12, 15]
const PICKUP_STREAK_MS := 400
const UI_HOVER_DEBOUNCE_MS := 35

## Hero, boss, skill, rare-pickup and UI sounds routed to the protected pool.
const PRIORITY_IDS := {
	"level_up": true,
	"fusion_complete": true,
	"chest_open": true,
	"skill_operator": true,
	"skill_ghost": true,
	"skill_bulwark": true,
	"skill_virus": true,
	"miniboss_arrive": true,
	"miniboss_kill": true,
	"sentinel_arrive": true,
	"sentinel_kill": true,
	"sentinel_exposed": true,
	"worm_arrive": true,
	"worm_kill": true,
	"root_arrive": true,
	"root_kill": true,
	"root_phase": true,
	"teleport_charge": true,
	"teleport_arrive": true,
	"pickup_repair": true,
	"pickup_magnet": true,
	"pickup_emp": true,
	"courier_arrive": true,
	"courier_kill": true,
	"win": true,
	"death": true,
	"ui_hover": true,
	"ui_click": true,
	"ui_buy": true,
	"ui_error": true,
}

var feel: Feel
var _bank: Dictionary = {}
var _players: Array[AudioStreamPlayer] = []
var _priority_players: Array[AudioStreamPlayer] = []
var _next := 0
var _priority_next := 0
var _last_played: Dictionary = {}
var _pickup_streak := 0
var _last_pickup_ms := -999999
var _last_ui_hover_ms := -999999
var _rng := RandomNumberGenerator.new()

## Idempotently creates the SFX/Music buses and installs bus DSP effects.
static func ensure_bus() -> int:
	BusFxScript.ensure_all()
	return AudioServer.get_bus_index(BUS)

## Linear 0..1 to decibels. linear_to_db(0.0) is -INF, so the floor keeps a
## non-finite float out of an engine setter; true silence goes through the mute
## flag instead.
static func apply_volume(linear: float) -> void:
	var idx := AudioServer.get_bus_index(BUS)
	if idx < 0:
		return
	AudioServer.set_bus_mute(idx, linear <= 0.0)
	AudioServer.set_bus_volume_db(idx, linear_to_db(maxf(linear, 0.0001)))

func _ready() -> void:
	_rng.randomize()
	ensure_bus()
	_bank = Synth.build_bank()
	for i in GENERAL_VOICES:
		var p := AudioStreamPlayer.new()
		p.bus = BUS
		add_child(p)
		_players.append(p)
	for i in PRIORITY_VOICES:
		var p := AudioStreamPlayer.new()
		p.bus = BUS
		add_child(p)
		_priority_players.append(p)
	apply_volume(float(SaveGame.prefs().get("volume_sfx", 0.8)))

func _process(_dt: float) -> void:
	if feel == null:
		return
	for id in feel.drain_sfx():
		play(id)

## Pitch multiplier for the Nth consecutive XP shard pickup in a streak.
func pickup_streak_pitch(streak: int) -> float:
	var idx := clampi(streak, 0, PICKUP_SCALE.size() - 1)
	return pow(2.0, float(PICKUP_SCALE[idx]) / 12.0)

func play(id: String) -> void:
	if not _bank.has(id):
		return
	var now_ms := Time.get_ticks_msec()
	var now := float(now_ms) / 1000.0
	var gap := 1.0 / float(RATE_LIMIT.get(id, DEFAULT_RATE))
	if now - float(_last_played.get(id, -999.0)) < gap:
		return
	_last_played[id] = now
	var is_priority := PRIORITY_IDS.has(id)
	var p: AudioStreamPlayer
	if is_priority and not _priority_players.is_empty():
		p = _priority_players[_priority_next]
		_priority_next = (_priority_next + 1) % _priority_players.size()
	else:
		if _players.is_empty():
			return
		p = _players[_next]
		_next = (_next + 1) % _players.size()
	var pool: Array = _bank[id]
	p.stream = pool[_rng.randi() % pool.size()]
	if id == "pickup":
		if now_ms - _last_pickup_ms <= PICKUP_STREAK_MS:
			_pickup_streak = mini(_pickup_streak + 1, PICKUP_SCALE.size() - 1)
		else:
			_pickup_streak = 0
		_last_pickup_ms = now_ms
		p.pitch_scale = pickup_streak_pitch(_pickup_streak)
	elif is_priority:
		p.pitch_scale = _rng.randf_range(0.985, 1.015)
	else:
		p.pitch_scale = _rng.randf_range(0.94, 1.07)
	p.play()

## Crisp menu/UI feedback routed to the priority pool at unity pitch.
## Only `ui_hover` carries a short debounce so rapid pointer movement stays tidy.
func play_ui(id: String) -> void:
	if not _bank.has(id) or _priority_players.is_empty():
		return
	var now_ms := Time.get_ticks_msec()
	if id == "ui_hover":
		if now_ms - _last_ui_hover_ms < UI_HOVER_DEBOUNCE_MS:
			return
		_last_ui_hover_ms = now_ms
	var p: AudioStreamPlayer = _priority_players[_priority_next]
	_priority_next = (_priority_next + 1) % _priority_players.size()
	var pool: Array = _bank[id]
	p.stream = pool[_rng.randi() % pool.size()]
	p.pitch_scale = 1.0
	p.play()
