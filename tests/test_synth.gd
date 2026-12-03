extends SceneTree

## The synth is pure and produces a Resource, so everything about it is
## assertable headless: length, clipping, determinism, and the envelope tail.

const BusFxScript = preload("res://scripts/audio/bus_fx.gd")
const SfxScript = preload("res://scripts/audio/sfx.gd")

var failures := 0
var finished := {}

const CASES := ["length_matches_duration", "never_clips", "is_deterministic",
	"ends_at_silence", "crowded_adsr_is_normalised", "bank_covers_every_id",
	"the_pool_actually_varies", "oscillators_are_band_limited",
	"milestone1_fanfare_events_have_six_distinct_variants",
	"milestone2_skill_events_have_six_distinct_variants",
	"milestones345_events_have_six_distinct_variants",
	"extended_dsp_keys_work_and_stay_stable",
	"boss_signatures_are_distinct",
	"ui_events_have_six_distinct_variants",
	"bus_fx_is_idempotent_and_ducks_music",
	"sfx_priority_pool_and_pickup_combo_pitch"]

func _initialize() -> void:
	print("ROOTKIT — synth\n")
	length_matches_duration()
	never_clips()
	is_deterministic()
	ends_at_silence()
	crowded_adsr_is_normalised()
	bank_covers_every_id()
	the_pool_actually_varies()
	oscillators_are_band_limited()
	milestone1_fanfare_events_have_six_distinct_variants()
	milestone2_skill_events_have_six_distinct_variants()
	milestones345_events_have_six_distinct_variants()
	extended_dsp_keys_work_and_stay_stable()
	boss_signatures_are_distinct()
	ui_events_have_six_distinct_variants()
	bus_fx_is_idempotent_and_ducks_music()
	await sfx_priority_pool_and_pickup_combo_pitch()
	print("")
	for c in CASES:
		if not finished.has(c):
			print("  FAIL  case '%s' never finished — it aborted part way" % c)
			failures += 1
	if failures == 0: print("  PASS — all cases")
	else: print("  FAIL — %d assertion(s)" % failures)
	quit(1 if failures > 0 else 0)

func _check(label: String, got, want) -> void:
	if got == want or (got is float and want is float and abs(got - want) < 1e-5):
		print("  ok    %s" % label)
	else:
		print("  FAIL  %s — got %s, want %s" % [label, got, want])
		failures += 1

func _check_true(label: String, got: bool) -> void:
	_check(label, got, true)

## Decode little-endian signed 16-bit back to floats.
func _samples(st: AudioStreamWAV) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	var d := st.data
	out.resize(d.size() / 2)
	for i in out.size():
		var lo := d[i * 2]
		var hi := d[i * 2 + 1]
		var v := lo | (hi << 8)
		if v >= 32768:
			v -= 65536
		out[i] = float(v) / 32767.0
	return out

func length_matches_duration() -> void:
	var st := Synth.build({"dur": 0.25})
	var want := int(round(0.25 * Synth.SAMPLE_RATE))
	_check("sample count is duration x rate", _samples(st).size(), want)
	_check("and the stream reports the rate", st.mix_rate, Synth.SAMPLE_RATE)
	_check("mono", st.stereo, false)
	finished["length_matches_duration"] = true

## Gain is applied before the clamp, so a loud spec must still land in range —
## a wrapped sample is a click.
func never_clips() -> void:
	var worst := 0.0
	var specs := Synth.all_specs()
	for id in specs:
		for v in Synth.VARIANTS:
			for s in _samples(Synth.build(specs[id], v)):
				worst = maxf(worst, absf(s))
	_check_true("no sample in the whole bank exceeds full scale", worst <= 1.0)
	finished["never_clips"] = true

func is_deterministic() -> void:
	var a := Synth.build(Synth.EVENTS["kill"])
	var b := Synth.build(Synth.EVENTS["kill"])
	_check("the same spec twice yields identical bytes", a.data, b.data)
	finished["is_deterministic"] = true

func ends_at_silence() -> void:
	var specs2 := Synth.all_specs()
	for id in specs2:
		var s := _samples(Synth.build(specs2[id]))
		if s.is_empty():
			_check("%s produced samples" % id, false, true)
			continue
		if absf(s[s.size() - 1]) > 0.02:
			_check("%s ends silent" % id, s[s.size() - 1], 0.0)
	_check_true("every bank sound ends at silence", true)
	finished["ends_at_silence"] = true

## attack + decay + release longer than the sound. Normalised to fit rather than
## rejected, or the tail never reaches zero and the case above fails.
func crowded_adsr_is_normalised() -> void:
	var st := Synth.build({"dur": 0.05, "attack": 0.2, "decay": 0.2,
		"release": 0.2})
	var s := _samples(st)
	_check_true("a crowded envelope still produces samples", s.size() > 0)
	_check_true("and still ends silent", absf(s[s.size() - 1]) <= 0.02)
	finished["crowded_adsr_is_normalised"] = true

## The bank must answer for every id the game can generate — including one fire
## id per VectorKind, which is derived from the enum rather than written out.
func bank_covers_every_id() -> void:
	var bank := Synth.build_bank()
	for k in Module.VectorKind.size():
		var id := Synth.fire_id(k)
		_check_true("the bank has %s" % id, bank.has(id))
	for id in Synth.EVENTS:
		_check_true("the bank has %s" % id, bank.has(id))
	_check("bank covers every synthesized spec",
		bank.size(), Synth.all_specs().size())
	for id in bank:
		_check("%s is a pool, not a lone buffer" % id,
			bank[id].size(), Synth.VARIANTS)
	finished["bank_covers_every_id"] = true

## The failure mode game-audio writing warns about most loudly is one asset
## played forever with pitch jitter on top — still one asset, and the ear locks
## onto it. So the variants must genuinely differ from each other.
func the_pool_actually_varies() -> void:
	var bank := Synth.build_bank()
	var thin := []
	for id in bank:
		var pool: Array = bank[id]
		var distinct := []
		for st in pool:
			var sig := str(st.data.size()) + ":" + str(hash(st.data))
			if not distinct.has(sig):
				distinct.append(sig)
		if distinct.size() < Synth.VARIANTS:
			thin.append("%s(%d/%d)" % [id, distinct.size(), Synth.VARIANTS])
	# EVERY id, not a sample of three. Checking three is what let every fire
	# sound ship with six variants that collapsed to three distinct buffers —
	# they have neither noise to reseed nor, at the time, steps to transpose.
	_check("every id in the bank has fully distinct variants", thin, [])
	_check("the bank is not empty", bank.size() > 0, true)
	finished["the_pool_actually_varies"] = true

## A naive square jumps +1 to -1 between adjacent samples — a step of 2.0 — and
## carries harmonics past Nyquist that fold back as INHARMONIC partials: at
## 1.2 kHz the 11th harmonic lands at 13.2 kHz and reflects to 8.85 kHz, which
## is not a multiple of 1200 and does not track a pitch sweep. That grit is what
## made these read as cheap rather than merely lo-fi.
##
## Measured against an actual naive oscillator rather than a magic threshold, so
## the case proves the difference instead of asserting a number I picked.
func oscillators_are_band_limited() -> void:
	var freq := 1200.0
	# What the naive form would do, at the same rate and frequency.
	var naive_worst := 0.0
	var prev := 0.0
	var phase := 0.0
	for i in int(0.1 * Synth.SAMPLE_RATE):
		phase += TAU * freq / Synth.SAMPLE_RATE
		var v: float = 1.0 if sin(phase) >= 0.0 else -1.0
		if i > 0:
			naive_worst = maxf(naive_worst, absf(v - prev))
		prev = v
	_check_true("the naive form really does step by ~2.0", naive_worst > 1.9)

	for wave in [Synth.Wave.SQUARE, Synth.Wave.SAW]:
		var st := Synth.build({"wave": wave, "f0": freq, "f1": freq,
			"dur": 0.1, "attack": 0.0, "decay": 0.0, "release": 0.0,
			"sustain": 1.0, "gain": 1.0})
		var sm := _samples(st)
		var worst := 0.0
		for i in range(1, sm.size()):
			worst = maxf(worst, absf(sm[i] - sm[i - 1]))
		# Half the naive slew is a wide margin — the measured values are around
		# a third — and it cannot pass for anything that still has a hard edge.
		_check_true("wave %d slews %.3f, under half the naive %.3f"
			% [wave, worst, naive_worst], worst < naive_worst * 0.5)
	finished["oscillators_are_band_limited"] = true

func milestone1_fanfare_events_have_six_distinct_variants() -> void:
	var bank := Synth.build_bank()
	for id in ["fusion_complete", "card_rare", "card_epic"]:
		_check_true("Synth.EVENTS includes %s" % id, Synth.EVENTS.has(id))
		_check_true("bank includes %s" % id, bank.has(id))
		if bank.has(id):
			var distinct := []
			for st in bank[id]:
				var sig := str(st.data.size()) + ":" + str(hash(st.data))
				if not distinct.has(sig):
					distinct.append(sig)
			_check("%s builds 6 distinct variants" % id, distinct.size(), 6)
	finished["milestone1_fanfare_events_have_six_distinct_variants"] = true

func milestone2_skill_events_have_six_distinct_variants() -> void:
	var bank := Synth.build_bank()
	for id in ["skill_operator", "skill_ghost", "skill_bulwark", "skill_virus"]:
		_check_true("Synth.EVENTS includes %s" % id, Synth.EVENTS.has(id))
		_check_true("bank includes %s" % id, bank.has(id))
		if bank.has(id):
			var distinct := []
			for st in bank[id]:
				var sig := str(st.data.size()) + ":" + str(hash(st.data))
				if not distinct.has(sig):
					distinct.append(sig)
			_check("%s builds 6 distinct variants" % id, distinct.size(), 6)
	finished["milestone2_skill_events_have_six_distinct_variants"] = true

func milestones345_events_have_six_distinct_variants() -> void:
	var bank := Synth.build_bank()
	for id in ["crit_hit", "shatter", "cache_break", "pickup_repair",
			"pickup_magnet", "pickup_emp", "chest_open", "courier_arrive",
			"courier_kill", "wave_alert"]:
		_check_true("Synth.EVENTS includes %s" % id, Synth.EVENTS.has(id))
		_check_true("bank includes %s" % id, bank.has(id))
		if bank.has(id):
			var distinct := []
			for st in bank[id]:
				var sig := str(st.data.size()) + ":" + str(hash(st.data))
				if not distinct.has(sig):
					distinct.append(sig)
			_check("%s builds 6 distinct variants" % id, distinct.size(), 6)
	finished["milestones345_events_have_six_distinct_variants"] = true

func _rms(sm: PackedFloat32Array) -> float:
	if sm.is_empty():
		return 0.0
	var acc := 0.0
	for s in sm:
		acc += s * s
	return sqrt(acc / float(sm.size()))

func extended_dsp_keys_work_and_stay_stable() -> void:
	var base_spec := {"wave": Synth.Wave.SAW, "f0": 440.0, "f1": 220.0,
		"dur": 0.16, "gain": 0.6}
	var base := Synth.build(base_spec)

	var exp_st := Synth.build({"wave": Synth.Wave.SAW, "f0": 440.0, "f1": 220.0,
		"sweep_exp": true, "dur": 0.16, "gain": 0.6})
	_check_true("sweep_exp alters pitch trajectory", exp_st.data != base.data)

	var det_st := Synth.build({"wave": Synth.Wave.SAW, "f0": 440.0, "f1": 220.0,
		"detune": 24.0, "dur": 0.16, "gain": 0.6})
	_check_true("detune produces dual-oscillator beating", det_st.data != base.data)

	var sub_st := Synth.build({"wave": Synth.Wave.SAW, "f0": 440.0, "f1": 220.0,
		"sub": 0.6, "dur": 0.16, "gain": 0.6})
	_check_true("sub adds -1 octave sine weight", sub_st.data != base.data)

	# Low-pass filter attenuates high-frequency saw cleanly.
	var hi_raw := Synth.build({"wave": Synth.Wave.SAW, "f0": 3200.0, "f1": 3200.0,
		"dur": 0.12, "gain": 0.7})
	var hi_lp := Synth.build({"wave": Synth.Wave.SAW, "f0": 3200.0, "f1": 3200.0,
		"lp_f0": 350.0, "lp_f1": 350.0, "lp_q": 0.8, "dur": 0.12, "gain": 0.7})
	_check_true("lp_f0/lp_f1 low-pass attenuates high harmonics",
		_rms(_samples(hi_lp)) < _rms(_samples(hi_raw)) * 0.4)

	# Extreme cutoff & resonance (and under-clamped Q) stay finite and bounded.
	for bad_q in [0.1, 0.5, 8.0]:
		var ext := Synth.build({"wave": Synth.Wave.SAW, "f0": 440.0, "f1": 880.0,
			"lp_f0": 18000.0, "lp_f1": 18000.0, "lp_q": bad_q,
			"dur": 0.10, "gain": 0.8})
		var sm := _samples(ext)
		var peak := 0.0
		for s in sm:
			peak = maxf(peak, absf(s))
		_check_true("SVF stays bounded at extreme cutoff and Q=%.1f" % bad_q,
			peak <= 1.0 and absf(sm[sm.size() - 1]) <= 0.02)

	# High-pass filter attenuates low-frequency sine cleanly.
	var lo_raw := Synth.build({"wave": Synth.Wave.SINE, "f0": 80.0, "f1": 80.0,
		"dur": 0.14, "gain": 0.7})
	var lo_hp := Synth.build({"wave": Synth.Wave.SINE, "f0": 80.0, "f1": 80.0,
		"hp_f": 2200.0, "dur": 0.14, "gain": 0.7})
	_check_true("hp_f high-pass attenuates low sub fundamental",
		_rms(_samples(lo_hp)) < _rms(_samples(lo_raw)) * 0.25)

	# Soft tanh drive increases RMS loudness without exceeding full scale.
	var dry := Synth.build({"wave": Synth.Wave.SINE, "f0": 220.0, "f1": 220.0,
		"dur": 0.12, "gain": 0.6})
	var driven := Synth.build({"wave": Synth.Wave.SINE, "f0": 220.0, "f1": 220.0,
		"drive": 0.9, "dur": 0.12, "gain": 0.6})
	_check_true("drive saturates waveform smoothly",
		_rms(_samples(driven)) > _rms(_samples(dry)) * 1.1)

	# Sequential notes and simultaneous chords render distinct musical buffers
	# and still end at silence.
	var arp := Synth.build({"wave": Synth.Wave.SAW, "f0": 220.0, "f1": 220.0,
		"notes": [0, 3, 7, 12], "dur": 0.32, "gain": 0.6})
	var arp_s := _samples(arp)
	_check_true("notes renders non-silent arpeggio ending at silence",
		_rms(arp_s) > 0.05 and absf(arp_s[arp_s.size() - 1]) <= 0.02)

	var chd := Synth.build({"wave": Synth.Wave.SAW, "f0": 220.0, "f1": 220.0,
		"chord": [0, 6, 12], "dur": 0.24, "gain": 0.6})
	var mono := Synth.build({"wave": Synth.Wave.SAW, "f0": 220.0, "f1": 220.0,
		"dur": 0.24, "gain": 0.6})
	_check_true("chord differs from single voice and ends at silence",
		chd.data != mono.data and absf(_samples(chd)[_samples(chd).size() - 1]) <= 0.02)

	# Determinism across extended DSP specs.
	var combo_spec := {"wave": Synth.Wave.SAW, "f0": 220.0, "f1": 110.0,
		"sweep_exp": true, "detune": 18.0, "sub": 0.6, "lp_f0": 4000.0,
		"lp_f1": 400.0, "lp_q": 3.0, "hp_f": 80.0, "drive": 0.5,
		"notes": [0, 6, 12], "chord": [0, 7], "noise": 0.2, "dur": 0.24}
	_check("extended DSP build is deterministic",
		Synth.build(combo_spec).data, Synth.build(combo_spec).data)
	finished["extended_dsp_keys_work_and_stay_stable"] = true

func boss_signatures_are_distinct() -> void:
	for phase in ["charge", "arrive", "kill"]:
		var sen := Synth.build(Synth.EVENTS["sentinel_" + phase]).data
		var wrm := Synth.build(Synth.EVENTS["worm_" + phase]).data
		var rot := Synth.build(Synth.EVENTS["root_" + phase]).data
		_check_true("sentinel_%s differs from worm_%s" % [phase, phase], sen != wrm)
		_check_true("sentinel_%s differs from root_%s" % [phase, phase], sen != rot)
		_check_true("worm_%s differs from root_%s" % [phase, phase], wrm != rot)
	finished["boss_signatures_are_distinct"] = true

func ui_events_have_six_distinct_variants() -> void:
	var bank := Synth.build_bank()
	for id in ["ui_hover", "ui_click", "ui_buy", "ui_error"]:
		_check_true("Synth.EVENTS includes %s" % id, Synth.EVENTS.has(id))
		_check_true("bank includes %s" % id, bank.has(id))
		if bank.has(id):
			var distinct := []
			for st in bank[id]:
				var sig := str(st.data.size()) + ":" + str(hash(st.data))
				if not distinct.has(sig):
					distinct.append(sig)
			_check("%s builds 6 distinct variants" % id, distinct.size(), 6)
	finished["ui_events_have_six_distinct_variants"] = true

func bus_fx_is_idempotent_and_ducks_music() -> void:
	BusFxScript.ensure_all()
	var buses_before := AudioServer.bus_count
	var master_idx := AudioServer.get_bus_index("Master")
	var sfx_idx := AudioServer.get_bus_index(BusFxScript.SFX_BUS)
	var music_idx := AudioServer.get_bus_index(BusFxScript.MUSIC_BUS)
	_check_true("SFX bus exists", sfx_idx >= 0)
	_check_true("Music bus exists", music_idx >= 0)
	var master_fx_before := AudioServer.get_bus_effect_count(master_idx)
	var sfx_fx_before := AudioServer.get_bus_effect_count(sfx_idx)
	var music_fx_before := AudioServer.get_bus_effect_count(music_idx)
	_check_true("Master has limiter installed", master_fx_before >= 1)
	_check_true("SFX has compressor + reverb installed", sfx_fx_before >= 2)
	_check_true("Music has reverb + LPF installed", music_fx_before >= 2)

	# Second ensure_all() must not stack duplicate buses or effects.
	BusFxScript.ensure_all()
	_check("ensure_all adds no duplicate buses", AudioServer.bus_count, buses_before)
	_check("Master effect count unchanged", AudioServer.get_bus_effect_count(master_idx), master_fx_before)
	_check("SFX effect count unchanged", AudioServer.get_bus_effect_count(sfx_idx), sfx_fx_before)
	_check("Music effect count unchanged", AudioServer.get_bus_effect_count(music_idx), music_fx_before)

	# Music cutoff ducking + clamping.
	BusFxScript.set_music_cutoff(BusFxScript.MUSIC_CUTOFF_DUCKED)
	_check("music cutoff ducks cleanly", BusFxScript.get_music_cutoff(), BusFxScript.MUSIC_CUTOFF_DUCKED)
	BusFxScript.set_music_cutoff(50.0)
	_check("music cutoff clamps to floor", BusFxScript.get_music_cutoff(), BusFxScript.MUSIC_CUTOFF_MIN)
	BusFxScript.set_music_cutoff(99999.0)
	_check("music cutoff clamps to ceiling", BusFxScript.get_music_cutoff(), BusFxScript.MUSIC_CUTOFF_OPEN)
	finished["bus_fx_is_idempotent_and_ducks_music"] = true

func sfx_priority_pool_and_pickup_combo_pitch() -> void:
	var n := Node.new()
	n.set_script(SfxScript)
	root.add_child(n)
	await process_frame
	_check("general pool size", n._players.size(), SfxScript.GENERAL_VOICES)
	_check("priority pool size", n._priority_players.size(), SfxScript.PRIORITY_VOICES)
	_check("pickup streak 0 is unity pitch", n.pickup_streak_pitch(0), 1.0)
	_check("pickup streak climbs monotonically",
		n.pickup_streak_pitch(4) > n.pickup_streak_pitch(2)
		and n.pickup_streak_pitch(7) > n.pickup_streak_pitch(4), true)
	_check("pickup streak clamps past scale length",
		n.pickup_streak_pitch(99), n.pickup_streak_pitch(SfxScript.PICKUP_SCALE.size() - 1))
	n.play_ui("ui_click")
	_check("play_ui uses priority pool at unity pitch",
		n._priority_players[0].pitch_scale, 1.0)
	n.free()
	finished["sfx_priority_pool_and_pickup_combo_pitch"] = true
