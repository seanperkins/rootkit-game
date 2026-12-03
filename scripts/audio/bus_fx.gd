class_name BusFx extends RefCounted

## Idempotent AudioServer bus layout and real-time DSP effect chain.
##
## There are no autoloads and no static bus-layout resource in this project;
## scenes shuttle between the shell and runs all session. Every entry point
## calls `ensure_all()`, which creates the `SFX` and `Music` buses once and
## installs each bus's built-in effects only if an effect of that type is not
## already present.

const SFX_BUS := "SFX"
const MUSIC_BUS := "Music"
const MUSIC_CUTOFF_OPEN := 20500.0
const MUSIC_CUTOFF_DUCKED := 950.0
const MUSIC_CUTOFF_MIN := 200.0

static func ensure_bus(bus_name: String) -> int:
	var idx := AudioServer.get_bus_index(bus_name)
	if idx >= 0:
		return idx
	AudioServer.add_bus()
	idx = AudioServer.bus_count - 1
	AudioServer.set_bus_name(idx, bus_name)
	AudioServer.set_bus_send(idx, "Master")
	return idx

static func _has_limiter(bus_idx: int) -> bool:
	for i in AudioServer.get_bus_effect_count(bus_idx):
		if AudioServer.get_bus_effect(bus_idx, i) is AudioEffectLimiter:
			return true
	return false

static func _has_compressor(bus_idx: int) -> bool:
	for i in AudioServer.get_bus_effect_count(bus_idx):
		if AudioServer.get_bus_effect(bus_idx, i) is AudioEffectCompressor:
			return true
	return false

static func _has_reverb(bus_idx: int) -> bool:
	for i in AudioServer.get_bus_effect_count(bus_idx):
		if AudioServer.get_bus_effect(bus_idx, i) is AudioEffectReverb:
			return true
	return false

static func _music_lpf(bus_idx: int = -1) -> AudioEffectLowPassFilter:
	var idx := bus_idx if bus_idx >= 0 else AudioServer.get_bus_index(MUSIC_BUS)
	if idx < 0:
		return null
	for i in AudioServer.get_bus_effect_count(idx):
		var fx := AudioServer.get_bus_effect(idx, i)
		if fx is AudioEffectLowPassFilter:
			return fx
	return null

static func ensure_all() -> void:
	var master_idx := AudioServer.get_bus_index("Master")
	if master_idx >= 0 and not _has_limiter(master_idx):
		var lim := AudioEffectLimiter.new()
		lim.ceiling_db = -0.5
		lim.threshold_db = -2.0
		AudioServer.add_bus_effect(master_idx, lim)

	var sfx_idx := ensure_bus(SFX_BUS)
	if not _has_compressor(sfx_idx):
		var comp := AudioEffectCompressor.new()
		comp.threshold = -10.0
		comp.ratio = 3.0
		comp.attack_us = 2000.0
		comp.release_ms = 80.0
		AudioServer.add_bus_effect(sfx_idx, comp)
	if not _has_reverb(sfx_idx):
		var sfx_rev := AudioEffectReverb.new()
		sfx_rev.room_size = 0.22
		sfx_rev.damping = 0.65
		sfx_rev.wet = 0.08
		sfx_rev.dry = 0.96
		AudioServer.add_bus_effect(sfx_idx, sfx_rev)

	var music_idx := ensure_bus(MUSIC_BUS)
	if not _has_reverb(music_idx):
		var mus_rev := AudioEffectReverb.new()
		mus_rev.room_size = 0.45
		mus_rev.damping = 0.55
		mus_rev.wet = 0.14
		mus_rev.dry = 0.92
		AudioServer.add_bus_effect(music_idx, mus_rev)
	if _music_lpf(music_idx) == null:
		var lpf := AudioEffectLowPassFilter.new()
		lpf.cutoff_hz = MUSIC_CUTOFF_OPEN
		lpf.resonance = 0.6
		AudioServer.add_bus_effect(music_idx, lpf)

static func set_music_cutoff(hz: float) -> void:
	var lpf := _music_lpf()
	if lpf == null:
		return
	lpf.cutoff_hz = clampf(hz, MUSIC_CUTOFF_MIN, MUSIC_CUTOFF_OPEN)

static func get_music_cutoff() -> float:
	var lpf := _music_lpf()
	if lpf == null:
		return MUSIC_CUTOFF_OPEN
	return lpf.cutoff_hz
