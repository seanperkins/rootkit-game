class_name Synth extends RefCounted

## Every sound effect in the game, synthesized in code at boot.
##
## PURE, the way `scripts/build/` is pure — `AudioStreamWAV` is a `Resource`, so
## nothing here touches the scene tree and a suite can assert waveform, length,
## filter stability, determinism and envelope tail headless.

enum Wave { SINE, SQUARE, SAW, NOISE }

## One rate for every sound. 22050 Hz with band-limited wavetables keeps boot
## synthesis fast (~1 s) with zero aliasing.
const SAMPLE_RATE := 22050

## How many distinct buffers are generated per event id.
const VARIANTS := 6

## 16-bit signed PCM, mono.
const AMPLITUDE := 32767.0

## Default spec. `build` merges over this, so a table row states only what it
## changes. New DSP controls default to zero-cost off states so legacy callers
## keep identical behavior and fast constant-pitch paths.
const DEFAULTS := {
	"vibrato_rate": 0.0,
	"vibrato_depth": 0.0,
	"wave": Wave.SINE,
	"f0": 440.0,        # start frequency
	"f1": 440.0,        # end frequency, swept linearly (or exponentially if sweep_exp)
	"dur": 0.12,
	"attack": 0.005,
	"decay": 0.03,
	"sustain": 0.5,     # level, not time
	"release": 0.06,
	"noise": 0.0,       # 0..1 mixed over the tone
	"gain": 0.7,
	# Semitone offsets, one per variant, cycled.
	"steps": [0],
	# Extended DSP controls (all off at defaults):
	"sweep_exp": false, # exponential pitch sweep f0 * pow(f1 / f0, frac)
	"detune": 0.0,      # cents; dual-oscillator +-detune/2 mixed 0.5/0.5
	"sub": 0.0,         # 0..1; -1 octave pure sine sub-oscillator mixed underneath
	"lp_f0": 0.0,       # 2-pole resonant SVF low-pass start cutoff Hz (0 = off)
	"lp_f1": 0.0,       # low-pass end cutoff Hz (0 while lp_f0 > 0 holds lp_f0)
	"lp_q": 0.7,        # low-pass resonance Q (clamped >= 0.5)
	"hp_f": 0.0,        # 1-pole high-pass cutoff Hz (0 = off)
	"drive": 0.0,       # 0..1; soft tanh analog saturation before env * gain
	"notes": [],        # sequential semitone offsets evenly dividing dur
	"chord": [],        # simultaneous semitone offsets normalized by 1/sqrt(N)
}

## id -> spec. Fire ids are added per VectorKind by `build_bank`, so a new
## vector kind cannot mint an id the bank has never heard of.
const EVENTS := {
	# Three weight classes for combat hits — light papery tick, punchy mid
	# thwack, and deep sub-weighted armored impact.
	"hit_light": {
		"wave": Wave.SQUARE, "f0": 920.0, "f1": 420.0, "sweep_exp": true,
		"dur": 0.035, "decay": 0.014, "sustain": 0.15, "release": 0.015,
		"noise": 0.34, "hp_f": 380.0, "lp_f0": 5400.0, "lp_f1": 1600.0,
		"lp_q": 1.5, "drive": 0.20, "gain": 0.15,
		"steps": [0, -2, 2, -4, 4, -5],
	},
	"hit_medium": {
		"wave": Wave.SAW, "f0": 560.0, "f1": 230.0, "sweep_exp": true,
		"dur": 0.052, "decay": 0.02, "sustain": 0.20, "release": 0.02,
		"noise": 0.40, "sub": 0.25, "lp_f0": 3600.0, "lp_f1": 820.0,
		"lp_q": 2.0, "drive": 0.35, "gain": 0.18,
		"steps": [0, -2, 2, -4, 3, -5],
	},
	"hit_heavy": {
		"wave": Wave.SAW, "f0": 310.0, "f1": 92.0, "sweep_exp": true,
		"dur": 0.09, "decay": 0.03, "sustain": 0.30, "release": 0.04,
		"noise": 0.48, "sub": 0.55, "lp_f0": 2400.0, "lp_f1": 380.0,
		"lp_q": 2.4, "drive": 0.55, "gain": 0.23,
		"steps": [0, -2, 1, -3, 2, -5],
	},
	# Crunchy cyber-dissolve with sub punch.
	"kill": {
		"wave": Wave.SAW, "f0": 290.0, "f1": 66.0, "sweep_exp": true,
		"dur": 0.13, "noise": 0.62, "sub": 0.50,
		"lp_f0": 4200.0, "lp_f1": 360.0, "lp_q": 2.5, "drive": 0.50,
		"gain": 0.29, "steps": [0, -2, -4, 2, -6, -1],
	},
	"flip": {
		"wave": Wave.SAW, "f0": 440.0, "f1": 1180.0, "sweep_exp": true,
		"detune": 12.0, "dur": 0.18, "sustain": 0.60,
		"lp_f0": 1200.0, "lp_f1": 5800.0, "lp_q": 3.0, "gain": 0.42,
		"steps": [0, 3, 7, 5, 10, 12],
	},
	# Crisp glassy synth pluck; Sfx layers ascending pentatonic combo pitch.
	"pickup": {
		"wave": Wave.SQUARE, "f0": 780.0, "f1": 1140.0, "sweep_exp": true,
		"dur": 0.042, "decay": 0.012, "release": 0.02,
		"hp_f": 360.0, "lp_f0": 6200.0, "lp_f1": 2600.0, "lp_q": 1.6,
		"gain": 0.095, "steps": [0, 3, 5, 7, 10, 12],
	},
	# 4-note A-Phrygian rising darksynth arpeggio fanfare.
	"level_up": {
		"wave": Wave.SAW, "f0": 220.0, "f1": 220.0, "notes": [0, 3, 7, 12],
		"chord": [0, 12], "detune": 16.0, "sub": 0.35,
		"lp_f0": 1400.0, "lp_f1": 6400.0, "lp_q": 2.2, "drive": 0.35,
		"dur": 0.38, "attack": 0.008, "decay": 0.04, "sustain": 0.85,
		"release": 0.09, "gain": 0.60,
	},
	"card_select": {
		"wave": Wave.SQUARE, "f0": 680.0, "f1": 1020.0, "sweep_exp": true,
		"hp_f": 260.0, "lp_f0": 5200.0, "lp_f1": 2400.0, "lp_q": 1.6,
		"dur": 0.07, "gain": 0.40,
	},
	"card_decline": {
		"wave": Wave.SQUARE, "f0": 460.0, "f1": 220.0, "sweep_exp": true,
		"lp_f0": 2800.0, "lp_f1": 680.0, "lp_q": 1.8, "drive": 0.25,
		"dur": 0.09, "gain": 0.35,
	},
	# 4-note detuned supersaw chord fanfare + sub impact.
	"fusion_complete": {
		"wave": Wave.SAW, "f0": 220.0, "f1": 220.0, "notes": [0, 7, 10, 12],
		"chord": [0, 7, 12], "detune": 24.0, "sub": 0.65,
		"lp_f0": 900.0, "lp_f1": 7200.0, "lp_q": 2.6, "drive": 0.45,
		"dur": 0.56, "attack": 0.01, "decay": 0.06, "sustain": 0.85,
		"release": 0.14, "gain": 0.60, "steps": [0, 2, 4, 5, 7, 12],
	},
	# 2-note bright fifth chime.
	"card_rare": {
		"wave": Wave.SAW, "f0": 440.0, "f1": 440.0, "notes": [0, 7],
		"detune": 12.0, "lp_f0": 2400.0, "lp_f1": 5800.0, "lp_q": 1.8,
		"dur": 0.22, "attack": 0.008, "decay": 0.04, "sustain": 0.78,
		"release": 0.07, "gain": 0.44, "steps": [0, 3, 5, 7, 10, 12],
	},
	# 3-note shimmering triad fanfare.
	"card_epic": {
		"wave": Wave.SAW, "f0": 440.0, "f1": 440.0, "notes": [0, 3, 7],
		"chord": [0, 12], "detune": 18.0,
		"lp_f0": 1800.0, "lp_f1": 6800.0, "lp_q": 2.2,
		"vibrato_rate": 10.0, "vibrato_depth": 0.012, "drive": 0.25,
		"dur": 0.36, "attack": 0.008, "decay": 0.05, "sustain": 0.80,
		"release": 0.10, "gain": 0.50, "steps": [0, 2, 5, 7, 9, 12],
	},
	# Operator skills: distinct cyberpunk synth signatures.
	"skill_operator": {
		"wave": Wave.SAW, "f0": 220.0, "f1": 660.0, "sweep_exp": true,
		"chord": [0, 7], "detune": 18.0, "dur": 0.28,
		"attack": 0.01, "decay": 0.07, "sustain": 0.60, "release": 0.11,
		"lp_f0": 900.0, "lp_f1": 5800.0, "lp_q": 2.6, "drive": 0.45,
		"gain": 0.48, "steps": [0, 2, 4, 7, 9, 12],
	},
	"skill_ghost": {
		"wave": Wave.SINE, "f0": 1540.0, "f1": 340.0, "sweep_exp": true,
		"detune": 22.0, "dur": 0.19,
		"attack": 0.005, "decay": 0.05, "sustain": 0.38, "release": 0.09,
		"noise": 0.32, "hp_f": 480.0, "lp_f0": 6800.0, "lp_f1": 1100.0,
		"lp_q": 3.4, "gain": 0.44, "steps": [0, 3, 5, 7, 10, 12],
	},
	"skill_bulwark": {
		"wave": Wave.SAW, "f0": 240.0, "f1": 48.0, "sweep_exp": true,
		"sub": 0.85, "dur": 0.34,
		"attack": 0.005, "decay": 0.09, "sustain": 0.50, "release": 0.15,
		"noise": 0.55, "lp_f0": 2600.0, "lp_f1": 240.0, "lp_q": 2.4,
		"drive": 0.65, "gain": 0.58, "steps": [0, -2, -4, 2, -5, -7],
	},
	"skill_virus": {
		"wave": Wave.SAW, "f0": 440.0, "f1": 185.0, "sweep_exp": true,
		"detune": 14.0, "dur": 0.30,
		"attack": 0.01, "decay": 0.08, "sustain": 0.52, "release": 0.13,
		"noise": 0.18, "vibrato_rate": 24.0, "vibrato_depth": 0.055,
		"lp_f0": 3800.0, "lp_f1": 520.0, "lp_q": 4.5, "drive": 0.50,
		"gain": 0.46, "steps": [0, -1, 3, -3, 5, -5],
	},
	"crit_hit": {
		"wave": Wave.SAW, "f0": 1280.0, "f1": 2120.0, "sweep_exp": true,
		"chord": [0, 7], "dur": 0.095,
		"attack": 0.003, "decay": 0.03, "sustain": 0.32, "release": 0.04,
		"noise": 0.12, "hp_f": 650.0, "lp_f0": 7800.0, "lp_f1": 3200.0,
		"lp_q": 2.2, "drive": 0.30, "gain": 0.36,
		"steps": [0, 2, 4, 7, 9, 12],
	},
	"shatter": {
		"wave": Wave.NOISE, "f0": 2200.0, "f1": 460.0, "sweep_exp": true,
		"dur": 0.19, "attack": 0.004, "decay": 0.05, "sustain": 0.35,
		"release": 0.09, "noise": 0.80, "hp_f": 1400.0,
		"lp_f0": 8400.0, "lp_f1": 2200.0, "lp_q": 3.2, "drive": 0.30,
		"gain": 0.44, "steps": [0, -2, 3, -4, 5, -6],
	},
	"cache_break": {
		"wave": Wave.SQUARE, "f0": 440.0, "f1": 110.0, "sweep_exp": true,
		"sub": 0.45, "dur": 0.17, "attack": 0.004, "decay": 0.05,
		"sustain": 0.32, "release": 0.07, "noise": 0.52,
		"lp_f0": 3800.0, "lp_f1": 550.0, "lp_q": 2.2, "drive": 0.45,
		"gain": 0.46, "steps": [0, -2, 2, -3, 4, -5],
	},
	# Warm rising 3-note chime.
	"pickup_repair": {
		"wave": Wave.SINE, "f0": 440.0, "f1": 440.0, "notes": [0, 5, 12],
		"detune": 10.0, "dur": 0.26, "attack": 0.008, "decay": 0.04,
		"sustain": 0.80, "release": 0.08, "lp_f0": 4800.0, "lp_f1": 6400.0,
		"lp_q": 1.0, "gain": 0.46, "steps": [0, 2, 4, 5, 7, 12],
	},
	"pickup_magnet": {
		"wave": Wave.SAW, "f0": 280.0, "f1": 1320.0, "sweep_exp": true,
		"detune": 16.0, "dur": 0.28, "attack": 0.015, "decay": 0.07,
		"sustain": 0.55, "release": 0.11, "vibrato_rate": 16.0,
		"vibrato_depth": 0.04, "lp_f0": 700.0, "lp_f1": 6200.0, "lp_q": 3.6,
		"gain": 0.44, "steps": [0, 3, 5, 7, 10, 12],
	},
	"pickup_emp": {
		"wave": Wave.SAW, "f0": 1080.0, "f1": 55.0, "sweep_exp": true,
		"sub": 0.80, "dur": 0.36, "attack": 0.005, "decay": 0.09,
		"sustain": 0.48, "release": 0.16, "noise": 0.42,
		"lp_f0": 6800.0, "lp_f1": 260.0, "lp_q": 3.0, "drive": 0.65,
		"gain": 0.58, "steps": [0, -2, -4, 2, -5, -7],
	},
	# 5-note jackpot flourish.
	"chest_open": {
		"wave": Wave.SAW, "f0": 330.0, "f1": 330.0, "notes": [0, 3, 7, 10, 12],
		"detune": 16.0, "sub": 0.30, "dur": 0.44,
		"attack": 0.008, "decay": 0.05, "sustain": 0.82, "release": 0.11,
		"lp_f0": 1600.0, "lp_f1": 6800.0, "lp_q": 2.2, "drive": 0.30,
		"gain": 0.54, "steps": [0, 2, 4, 7, 9, 12],
	},
	"courier_arrive": {
		"wave": Wave.SQUARE, "f0": 780.0, "f1": 1560.0, "sweep_exp": true,
		"detune": 10.0, "dur": 0.22, "attack": 0.008, "decay": 0.05,
		"sustain": 0.55, "release": 0.09, "vibrato_rate": 20.0,
		"vibrato_depth": 0.03, "hp_f": 420.0, "lp_f0": 6800.0, "lp_f1": 3200.0,
		"lp_q": 2.0, "gain": 0.42, "steps": [0, 3, 5, 7, 10, 12],
	},
	# Bright 3-note bounty chime.
	"courier_kill": {
		"wave": Wave.SQUARE, "f0": 520.0, "f1": 520.0, "notes": [0, 4, 12],
		"detune": 12.0, "dur": 0.30, "attack": 0.006, "decay": 0.04,
		"sustain": 0.80, "release": 0.08, "lp_f0": 2600.0, "lp_f1": 6800.0,
		"lp_q": 1.8, "drive": 0.25, "gain": 0.52,
		"steps": [0, 2, 5, 7, 9, 12],
	},
	"wave_alert": {
		"wave": Wave.SAW, "f0": 220.0, "f1": 440.0, "sweep_exp": true,
		"chord": [0, 1], "detune": 14.0, "dur": 0.38,
		"attack": 0.02, "decay": 0.08, "sustain": 0.65, "release": 0.15,
		"vibrato_rate": 12.0, "vibrato_depth": 0.04,
		"lp_f0": 800.0, "lp_f1": 3400.0, "lp_q": 2.8, "drive": 0.40,
		"gain": 0.46, "steps": [0, 1, 3, 5, 7, 8],
	},
	"hurt": {
		"wave": Wave.SAW, "f0": 280.0, "f1": 92.0, "sweep_exp": true,
		"sub": 0.55, "noise": 0.42, "dur": 0.20, "sustain": 0.55,
		"lp_f0": 3200.0, "lp_f1": 340.0, "lp_q": 2.2, "drive": 0.55,
		"gain": 0.65,
	},
	"low_integrity": {
		"wave": Wave.SAW, "f0": 180.0, "f1": 140.0, "sweep_exp": true,
		"sub": 0.45, "dur": 0.50, "attack": 0.05, "sustain": 0.70,
		"release": 0.25, "lp_f0": 950.0, "lp_f1": 420.0, "lp_q": 2.4,
		"gain": 0.50,
	},
	"miniboss_charge": {
		"wave": Wave.SAW, "f0": 110.0, "f1": 680.0, "sweep_exp": true,
		"detune": 16.0, "sub": 0.45, "dur": 0.85,
		"attack": 0.28, "decay": 0.10, "sustain": 0.85, "release": 0.20,
		"noise": 0.18, "lp_f0": 450.0, "lp_f1": 4600.0, "lp_q": 3.0,
		"drive": 0.45, "gain": 0.54,
	},
	"miniboss_arrive": {
		"wave": Wave.SAW, "f0": 360.0, "f1": 62.0, "sweep_exp": true,
		"sub": 0.75, "dur": 0.36, "noise": 0.70, "sustain": 0.52,
		"lp_f0": 4200.0, "lp_f1": 300.0, "lp_q": 2.6, "drive": 0.65,
		"gain": 0.78,
	},
	"miniboss_kill": {
		"wave": Wave.SAW, "f0": 380.0, "f1": 75.0, "sweep_exp": true,
		"chord": [0, 7], "sub": 0.60, "dur": 0.42, "noise": 0.45,
		"sustain": 0.62, "release": 0.16, "lp_f0": 4600.0, "lp_f1": 280.0,
		"lp_q": 2.5, "drive": 0.55, "gain": 0.78,
	},

	# --- Boss 1: Sentinel (crystalline high-Q metallic resonant sweeps + chord chime) ---
	"sentinel_charge": {
		"wave": Wave.SAW, "f0": 220.0, "f1": 1320.0, "sweep_exp": true,
		"chord": [0, 7, 14], "detune": 10.0, "dur": 0.88,
		"attack": 0.30, "sustain": 0.88, "release": 0.18,
		"hp_f": 340.0, "lp_f0": 800.0, "lp_f1": 7800.0, "lp_q": 5.5,
		"gain": 0.58,
	},
	"sentinel_arrive": {
		"wave": Wave.SQUARE, "f0": 1760.0, "f1": 440.0, "sweep_exp": true,
		"chord": [0, 7, 12], "dur": 0.46, "attack": 0.005,
		"sustain": 0.65, "release": 0.18, "noise": 0.28,
		"hp_f": 260.0, "lp_f0": 8200.0, "lp_f1": 1400.0, "lp_q": 5.0,
		"drive": 0.35, "gain": 0.78,
	},
	"sentinel_kill": {
		"wave": Wave.SAW, "f0": 880.0, "f1": 220.0, "sweep_exp": true,
		"notes": [12, 7, 3, 0], "chord": [0, 7], "dur": 0.70,
		"attack": 0.01, "sustain": 0.75, "release": 0.25, "noise": 0.20,
		"hp_f": 220.0, "lp_f0": 7600.0, "lp_f1": 900.0, "lp_q": 4.8,
		"drive": 0.30, "gain": 0.82,
	},

	# --- Boss 2: Worm.exe (heavy sub-oscillator squelchy resonant saw rumble + vibrato) ---
	"worm_charge": {
		"wave": Wave.SAW, "f0": 68.0, "f1": 290.0, "sweep_exp": true,
		"sub": 0.85, "detune": 20.0, "vibrato_rate": 16.0, "vibrato_depth": 0.06,
		"dur": 0.90, "attack": 0.32, "sustain": 0.90, "release": 0.18,
		"lp_f0": 300.0, "lp_f1": 2800.0, "lp_q": 5.2, "drive": 0.65,
		"gain": 0.64,
	},
	"worm_arrive": {
		"wave": Wave.SAW, "f0": 260.0, "f1": 45.0, "sweep_exp": true,
		"sub": 0.90, "vibrato_rate": 22.0, "vibrato_depth": 0.07,
		"dur": 0.48, "attack": 0.008, "sustain": 0.70, "release": 0.16,
		"noise": 0.45, "lp_f0": 3200.0, "lp_f1": 280.0, "lp_q": 4.8,
		"drive": 0.75, "gain": 0.86,
	},
	"worm_kill": {
		"wave": Wave.SAW, "f0": 340.0, "f1": 38.0, "sweep_exp": true,
		"sub": 0.90, "detune": 24.0, "vibrato_rate": 18.0, "vibrato_depth": 0.08,
		"dur": 0.72, "attack": 0.01, "sustain": 0.72, "release": 0.28,
		"noise": 0.50, "lp_f0": 4200.0, "lp_f1": 180.0, "lp_q": 5.0,
		"drive": 0.75, "gain": 0.88,
	},

	# --- Boss 3: Root (ominous detuned cathedral tritone chord + massive sub drop) ---
	"root_charge": {
		"wave": Wave.SAW, "f0": 82.0, "f1": 164.0, "sweep_exp": true,
		"chord": [0, 6, 12], "detune": 28.0, "sub": 0.85, "dur": 0.92,
		"attack": 0.35, "sustain": 0.92, "release": 0.20,
		"lp_f0": 260.0, "lp_f1": 3600.0, "lp_q": 3.0, "drive": 0.60,
		"gain": 0.68,
	},
	"root_arrive": {
		"wave": Wave.SAW, "f0": 220.0, "f1": 55.0, "sweep_exp": true,
		"chord": [0, 6, 12], "detune": 30.0, "sub": 1.0, "dur": 0.52,
		"attack": 0.006, "sustain": 0.78, "release": 0.20, "noise": 0.35,
		"lp_f0": 4800.0, "lp_f1": 220.0, "lp_q": 2.8, "drive": 0.80,
		"gain": 0.90,
	},
	"root_kill": {
		"wave": Wave.SAW, "f0": 220.0, "f1": 42.0, "sweep_exp": true,
		"chord": [0, 6, 12], "detune": 32.0, "sub": 1.0, "dur": 0.78,
		"attack": 0.01, "sustain": 0.78, "release": 0.32, "noise": 0.42,
		"lp_f0": 5400.0, "lp_f1": 160.0, "lp_q": 3.2, "drive": 0.80,
		"gain": 0.92,
	},

	"spire_capture": {
		"wave": Wave.SAW, "f0": 440.0, "f1": 880.0, "sweep_exp": true,
		"chord": [0, 7], "detune": 12.0, "dur": 0.35,
		"lp_f0": 1400.0, "lp_f1": 6200.0, "lp_q": 2.8, "gain": 0.50,
	},
	"sentinel_exposed": {
		"wave": Wave.SAW, "f0": 1120.0, "f1": 140.0, "sweep_exp": true,
		"chord": [0, 7], "hp_f": 200.0, "lp_f0": 7200.0, "lp_f1": 520.0,
		"lp_q": 4.2, "drive": 0.35, "dur": 0.62, "gain": 0.54,
	},
	"worm_regen": {
		"wave": Wave.SAW, "f0": 95.0, "f1": 290.0, "sweep_exp": true,
		"sub": 0.65, "vibrato_rate": 18.0, "vibrato_depth": 0.05,
		"lp_f0": 420.0, "lp_f1": 2400.0, "lp_q": 4.0, "drive": 0.45,
		"dur": 0.40, "gain": 0.48,
	},
	"root_phase": {
		"wave": Wave.SAW, "f0": 165.0, "f1": 495.0, "sweep_exp": true,
		"chord": [0, 6, 12], "detune": 22.0, "sub": 0.60,
		"lp_f0": 600.0, "lp_f1": 5400.0, "lp_q": 3.2, "drive": 0.55,
		"dur": 0.42, "gain": 0.54,
	},
	"teleport_charge": {
		"wave": Wave.SAW, "f0": 90.0, "f1": 1100.0, "sweep_exp": true,
		"detune": 18.0, "sub": 0.40, "dur": 0.88,
		"attack": 0.15, "sustain": 0.62, "release": 0.15,
		"lp_f0": 420.0, "lp_f1": 6800.0, "lp_q": 3.5, "gain": 0.40,
	},
	"teleport_arrive": {
		"wave": Wave.SAW, "f0": 1400.0, "f1": 220.0, "sweep_exp": true,
		"chord": [0, 7], "sub": 0.55, "dur": 0.58,
		"attack": 0.01, "sustain": 0.42, "release": 0.36,
		"lp_f0": 7200.0, "lp_f1": 600.0, "lp_q": 3.0, "drive": 0.30,
		"gain": 0.58,
	},
	"gate_open": {
		"wave": Wave.SAW, "f0": 220.0, "f1": 660.0, "sweep_exp": true,
		"chord": [0, 7, 12], "detune": 16.0, "sub": 0.45, "dur": 0.50,
		"attack": 0.08, "sustain": 0.80, "release": 0.20,
		"lp_f0": 700.0, "lp_f1": 5400.0, "lp_q": 2.4, "gain": 0.56,
	},
	"collapse": {
		"wave": Wave.NOISE, "f0": 180.0, "f1": 52.0, "sweep_exp": true,
		"sub": 0.65, "dur": 0.78, "attack": 0.18, "noise": 0.90,
		"sustain": 0.70, "release": 0.28, "lp_f0": 3600.0, "lp_f1": 260.0,
		"lp_q": 2.2, "drive": 0.55, "gain": 0.64,
	},
	# Triumphant darksynth chord arpeggio.
	"win": {
		"wave": Wave.SAW, "f0": 220.0, "f1": 220.0, "notes": [0, 7, 12, 15, 19],
		"chord": [0, 7, 12], "detune": 20.0, "sub": 0.50,
		"lp_f0": 1400.0, "lp_f1": 7600.0, "lp_q": 2.0, "drive": 0.35,
		"dur": 0.72, "attack": 0.015, "decay": 0.06, "sustain": 0.88,
		"release": 0.18, "gain": 0.68,
	},
	# Descending power-down minor/tritone drop.
	"death": {
		"wave": Wave.SAW, "f0": 220.0, "f1": 110.0, "sweep_exp": true,
		"notes": [0, -2, -6, -12], "chord": [0, 6], "detune": 18.0, "sub": 0.70,
		"lp_f0": 4200.0, "lp_f1": 240.0, "lp_q": 2.8, "noise": 0.25,
		"drive": 0.55, "dur": 0.88, "attack": 0.01, "decay": 0.08,
		"sustain": 0.80, "release": 0.25, "gain": 0.78,
	},

	# --- Menu UI SFX (6 distinct variants each via steps) ---
	"ui_hover": {
		"wave": Wave.SQUARE, "f0": 1400.0, "f1": 1850.0, "sweep_exp": true,
		"hp_f": 800.0, "lp_f0": 6200.0, "lp_f1": 3400.0, "lp_q": 1.2,
		"dur": 0.022, "attack": 0.002, "decay": 0.008, "sustain": 0.15,
		"release": 0.010, "gain": 0.16, "steps": [0, 1, -1, 2, -2, 3],
	},
	"ui_click": {
		"wave": Wave.SQUARE, "f0": 960.0, "f1": 420.0, "sweep_exp": true,
		"hp_f": 280.0, "lp_f0": 5600.0, "lp_f1": 1400.0, "lp_q": 1.8,
		"noise": 0.18, "drive": 0.25, "dur": 0.045,
		"attack": 0.002, "decay": 0.015, "sustain": 0.20, "release": 0.020,
		"gain": 0.30, "steps": [0, 2, -2, 3, -3, 5],
	},
	"ui_buy": {
		"wave": Wave.SAW, "f0": 440.0, "f1": 440.0, "notes": [0, 7],
		"detune": 12.0, "lp_f0": 2200.0, "lp_f1": 6400.0, "lp_q": 2.0,
		"drive": 0.25, "dur": 0.18, "attack": 0.005, "decay": 0.03,
		"sustain": 0.78, "release": 0.06, "gain": 0.42,
		"steps": [0, 2, 3, 5, 7, 12],
	},
	"ui_error": {
		"wave": Wave.SAW, "f0": 165.0, "f1": 155.0, "notes": [0, -1],
		"chord": [0, 6], "lp_f0": 1800.0, "lp_f1": 700.0, "lp_q": 2.4,
		"drive": 0.55, "dur": 0.17, "attack": 0.004, "decay": 0.03,
		"sustain": 0.70, "release": 0.05, "gain": 0.40,
		"steps": [0, -1, 1, -2, 2, -3],
	},
}

## The fire sound for one vector kind. Derived from the enum rather than written
## out, so `Module.VectorKind` being append-only keeps the id set complete.
static func fire_id(kind: int) -> String:
	return "fire_%d" % kind

## Per-kind fire timbres, indexed by Module.VectorKind:
##   0 BROADCAST, 1 PACKET, 2 CHAIN, 3 BEAM, 4 CONE, 5 PULSE, 6 MINE, 7 ORBIT.
const FIRE_SPECS := [
	{"wave": Wave.SAW, "f0": 820.0, "f1": 340.0, "sweep_exp": true,
		"lp_f0": 4200.0, "lp_f1": 900.0, "lp_q": 2.2, "drive": 0.25,
		"dur": 0.065, "gain": 0.23, "steps": [0, -2, 3, -5, 5, -7]},
	{"wave": Wave.SQUARE, "f0": 1120.0, "f1": 560.0, "sweep_exp": true,
		"hp_f": 260.0, "lp_f0": 5200.0, "lp_f1": 1400.0, "lp_q": 1.8,
		"dur": 0.05, "gain": 0.21, "steps": [0, 3, -2, 7, -5, 2]},
	{"wave": Wave.SAW, "f0": 580.0, "f1": 1280.0, "sweep_exp": true,
		"detune": 14.0, "lp_f0": 4800.0, "lp_f1": 1800.0, "lp_q": 2.8,
		"drive": 0.35, "dur": 0.07, "gain": 0.22, "steps": [0, 5, -3, 2, -7, 3]},
	{"wave": Wave.SAW, "f0": 1480.0, "f1": 420.0, "sweep_exp": true,
		"detune": 10.0, "lp_f0": 6200.0, "lp_f1": 1100.0, "lp_q": 2.6,
		"drive": 0.30, "dur": 0.09, "gain": 0.22, "steps": [0, -5, 3, -2, 7, -3]},
	{"wave": Wave.SAW, "f0": 620.0, "f1": 160.0, "sweep_exp": true,
		"noise": 0.70, "sub": 0.45, "lp_f0": 5500.0, "lp_f1": 700.0,
		"lp_q": 1.9, "drive": 0.45, "dur": 0.085, "gain": 0.26,
		"steps": [0, -2, 2, -4, 4, -6]},
	{"wave": Wave.SAW, "f0": 260.0, "f1": 520.0, "sweep_exp": true,
		"sub": 0.65, "lp_f0": 1800.0, "lp_f1": 3400.0, "lp_q": 2.4,
		"drive": 0.35, "dur": 0.10, "gain": 0.27, "steps": [0, 3, 7, -2, 5, -5]},
	{"wave": Wave.SQUARE, "f0": 240.0, "f1": 115.0, "sweep_exp": true,
		"sub": 0.55, "lp_f0": 2400.0, "lp_f1": 600.0, "lp_q": 2.0,
		"drive": 0.40, "dur": 0.085, "gain": 0.26, "steps": [0, -3, 2, -5, 3, -7]},
	{"wave": Wave.SINE, "f0": 960.0, "f1": 1360.0, "sweep_exp": true,
		"detune": 16.0, "hp_f": 420.0, "lp_f0": 6400.0, "lp_f1": 3200.0,
		"lp_q": 1.4, "dur": 0.055, "gain": 0.18, "steps": [0, 2, -3, 5, -2, 7]},
]

## Harmonic ensemble voices. Every buffer stays strictly under the fastest
## eighth note (60/124 * 0.5 - 0.025 ~= 0.217 s) including variant spread.
const VOICE_SPECS := {
	"voice_chase": {"wave": Wave.NOISE, "f0": 880.0, "f1": 880.0, "dur": 0.075, "attack": 0.003, "decay": 0.025, "sustain": 0.15, "release": 0.04, "gain": 0.10, "steps": [0]},
	"voice_charger": {"wave": Wave.SAW, "f0": 110.0, "f1": 110.0, "dur": 0.15, "attack": 0.014, "decay": 0.035, "sustain": 0.65, "release": 0.07, "gain": 0.16, "steps": [0]},
	"voice_flanker": {"wave": Wave.SQUARE, "f0": 220.0, "f1": 220.0, "dur": 0.095, "attack": 0.004, "decay": 0.025, "sustain": 0.25, "release": 0.045, "gain": 0.10, "steps": [0]},
	"voice_support": {"wave": Wave.SINE, "f0": 55.0, "f1": 55.0, "dur": 0.19, "attack": 0.035, "decay": 0.04, "sustain": 0.85, "release": 0.07, "gain": 0.23, "steps": [0]},
	"voice_ambusher": {"wave": Wave.SQUARE, "f0": 110.0, "f1": 110.0, "dur": 0.17, "attack": 0.02, "decay": 0.045, "sustain": 0.45, "release": 0.065, "gain": 0.12, "steps": [0]},
	"voice_ranged": {"wave": Wave.SAW, "f0": 220.0, "f1": 220.0, "dur": 0.11, "attack": 0.004, "decay": 0.025, "sustain": 0.6, "release": 0.045, "gain": 0.13, "steps": [0]},
	"voice_player": {"wave": Wave.SAW, "f0": 110.0, "f1": 110.0, "dur": 0.17, "attack": 0.012, "decay": 0.035, "sustain": 0.65, "release": 0.07, "gain": 0.12, "vibrato_rate": 5.0, "vibrato_depth": 0.004, "steps": [0]},
}

static func all_specs() -> Dictionary:
	var out := EVENTS.duplicate(true)
	out.merge(VOICE_SPECS, true)
	for k in Module.VectorKind.size():
		var spec: Dictionary = (FIRE_SPECS[k] if k < FIRE_SPECS.size()
			else FIRE_SPECS[0]).duplicate()
		out[fire_id(k)] = spec
	return out

## Built ONCE per process and cached.
static var _bank_cache: Dictionary = {}

## id -> Array[AudioStreamWAV], VARIANTS deep. sfx.gd picks one per play.
static func build_bank() -> Dictionary:
	if not _bank_cache.is_empty():
		return _bank_cache
	var out := {}
	var specs := all_specs()
	for id in specs:
		var pool: Array[AudioStreamWAV] = []
		for v in VARIANTS:
			pool.append(build(specs[id], v))
		out[id] = pool
	_bank_cache = out
	return out

## BAND-LIMITED square, saw, and sine wavetables built once.
## Stored as flat PackedFloat32Arrays of BANDS * TABLE_STRIDE (with an extra
## wrap-around guard sample per band so linear interpolation needs no modulo).
const TABLE_SIZE := 2048
const TABLE_STRIDE := TABLE_SIZE + 1
const BASE_HZ := 55.0
const BANDS := 6

static var _flat_tables: Dictionary = {}
static var _sine_table := PackedFloat32Array()

static func _band_of(freq: float) -> int:
	if freq < 110.0:
		return 0
	if freq < 220.0:
		return 1
	if freq < 440.0:
		return 2
	if freq < 880.0:
		return 3
	if freq < 1760.0:
		return 4
	return 5

static func _get_sine_table() -> PackedFloat32Array:
	if _sine_table.is_empty():
		_sine_table.resize(TABLE_STRIDE)
		var scale := TAU / float(TABLE_SIZE)
		for i in TABLE_SIZE:
			_sine_table[i] = sin(float(i) * scale)
		_sine_table[TABLE_SIZE] = _sine_table[0]
	return _sine_table

static func _flat_table(wave: int) -> PackedFloat32Array:
	if _flat_tables.has(wave):
		return _flat_tables[wave]
	var out := PackedFloat32Array()
	out.resize(BANDS * TABLE_STRIDE)
	var step := 1 if wave == Wave.SAW else 2
	for band in BANDS:
		var top := BASE_HZ * pow(2.0, float(band + 1))
		var max_h := maxi(int(floor((SAMPLE_RATE * 0.5) / maxf(top, 1.0))), 1)
		var norm := 0.0
		var h := 1
		while h <= max_h:
			norm += 1.0 / float(h)
			h += step
		norm = maxf(norm, 0.0001)
		var base := band * TABLE_STRIDE
		var ph_step := TAU / float(TABLE_SIZE)
		for i in TABLE_SIZE:
			var ph := float(i) * ph_step
			var acc := 0.0
			var n := 1
			while n <= max_h:
				acc += sin(ph * n) / float(n)
				n += step
			out[base + i] = acc / norm
		out[base + TABLE_SIZE] = out[base]
	_flat_tables[wave] = out
	return out

static func build(partial: Dictionary, variant: int = 0) -> AudioStreamWAV:
	var spec := DEFAULTS.duplicate()
	for k in partial:
		spec[k] = partial[k]

	var steps: Array = spec["steps"]
	if steps.size() > 1:
		var semis: float = float(steps[variant % steps.size()])
		var mul: float = pow(2.0, semis / 12.0)
		spec["f0"] = float(spec["f0"]) * mul
		spec["f1"] = float(spec["f1"]) * mul
	if variant > 0:
		var spread := float(variant) / float(maxi(VARIANTS - 1, 1))
		spec["decay"] = float(spec["decay"]) * (0.86 + 0.28 * spread)
		spec["dur"] = float(spec["dur"]) * (0.94 + 0.12 * spread)

	var n := int(round(float(spec["dur"]) * SAMPLE_RATE))
	n = maxi(n, 1)
	var rng := RandomNumberGenerator.new()

	# Precompute inline ADSR sample boundaries (crowded ADSR scaled to fit dur).
	var dur_s: float = spec["dur"]
	var env_a: float = spec["attack"]
	var env_d: float = spec["decay"]
	var env_r: float = spec["release"]
	var env_tot := env_a + env_d + env_r
	if env_tot > dur_s and env_tot > 0.0:
		var ek := dur_s / env_tot
		env_a *= ek; env_d *= ek; env_r *= ek
	var sustain_level: float = spec["sustain"]
	var n_a := int(env_a * float(SAMPLE_RATE))
	var n_d := int(env_d * float(SAMPLE_RATE))
	var n_ad := n_a + n_d
	var n_r := int(env_r * float(SAMPLE_RATE))
	var n_rel_start := (n - n_r) if env_r > 0.0 else n
	var inv_na := (1.0 / float(n_a)) if n_a > 0 else 0.0
	var d_slope := ((1.0 - sustain_level) / float(n_d)) if n_d > 0 else 0.0
	var r_slope := (sustain_level / float(maxi(n - 1 - n_rel_start, 1))) if env_r > 0.0 else 0.0

	# Strip disabled optional controls from seed_spec so untouched legacy specs
	# keep their exact historical noise seeds while active DSP features seed
	# deterministically from their parameters.
	var seed_spec := spec.duplicate()
	if float(spec["vibrato_depth"]) == 0.0:
		seed_spec.erase("vibrato_rate")
		seed_spec.erase("vibrato_depth")
	if not bool(spec["sweep_exp"]):
		seed_spec.erase("sweep_exp")
	if float(spec["detune"]) == 0.0:
		seed_spec.erase("detune")
	if float(spec["sub"]) == 0.0:
		seed_spec.erase("sub")
	if float(spec["lp_f0"]) <= 0.0 and float(spec["lp_f1"]) <= 0.0:
		seed_spec.erase("lp_f0")
		seed_spec.erase("lp_f1")
		seed_spec.erase("lp_q")
	if float(spec["hp_f"]) <= 0.0:
		seed_spec.erase("hp_f")
	if float(spec["drive"]) <= 0.0:
		seed_spec.erase("drive")
	var notes_arr: Array = spec["notes"]
	if notes_arr.is_empty():
		seed_spec.erase("notes")
	var chord_arr: Array = spec["chord"]
	if chord_arr.is_empty():
		seed_spec.erase("chord")
	rng.seed = hash(str(seed_spec)) + variant * 7919

	var data := PackedByteArray()
	data.resize(n * 2)

	var f0: float = spec["f0"]
	var f1: float = spec["f1"]
	var wave: int = int(spec["wave"])
	var nz: float = spec["noise"]
	var gain: float = spec["gain"]
	var vibrato_depth: float = spec["vibrato_depth"]
	var vibrato_rate: float = spec["vibrato_rate"]
	var sweep_exp: bool = bool(spec["sweep_exp"]) and f0 > 0.0 and f1 > 0.0 and f0 != f1
	var detune: float = float(spec["detune"])
	var sub: float = clampf(float(spec["sub"]), 0.0, 1.0)
	var lp_f0: float = float(spec["lp_f0"])
	var lp_f1: float = float(spec["lp_f1"])
	var lp_q: float = maxf(float(spec["lp_q"]), 0.5)
	var hp_f: float = float(spec["hp_f"])
	var drive: float = clampf(float(spec["drive"]), 0.0, 1.0)

	var lp_active := lp_f0 > 0.0 or lp_f1 > 0.0
	var hp_active := hp_f > 0.0
	var has_notes := not notes_arr.is_empty()
	var has_chord := not chord_arr.is_empty()
	var has_ext := sweep_exp or detune != 0.0 or sub > 0.0 or lp_active \
		or hp_active or drive > 0.0 or has_notes or has_chord

	var inv_n := 1.0 / float(n)
	var inv_sr := 1.0 / float(SAMPLE_RATE)
	var ts_f := float(TABLE_SIZE)
	var ts_mask := TABLE_SIZE - 1
	var hz_to_ts := ts_f * inv_sr
	var is_tbl_wave := wave == Wave.SQUARE or wave == Wave.SAW
	var sine_tbl := _get_sine_table()
	var flat_tbl := _flat_table(wave) if is_tbl_wave else sine_tbl

	# Fast path for basic specs (e.g. VOICE_SPECS and legacy callers).
	if not has_ext:
		var ph := 0.0
		var const_pitch := f0 == f1 and vibrato_depth == 0.0
		var const_off := _band_of(f0) * TABLE_STRIDE if is_tbl_wave else 0
		var const_step := f0 * hz_to_ts
		var vib_step := vibrato_rate * hz_to_ts
		var vib_ph := 0.0
		for i in n:
			var tone := 0.0
			if wave == Wave.NOISE:
				tone = rng.randf_range(-1.0, 1.0)
			elif const_pitch:
				ph += const_step
				var idx := const_off + (int(ph) & ts_mask)
				var a := flat_tbl[idx]
				tone = a + (flat_tbl[idx + 1] - a) * (ph - floor(ph))
			else:
				var freq := lerpf(f0, f1, float(i) * inv_n)
				if vibrato_depth != 0.0:
					vib_ph += vib_step
					freq *= 1.0 + vibrato_depth * sine_tbl[int(vib_ph) & ts_mask]
				ph += freq * hz_to_ts
				var off := 0
				if is_tbl_wave:
					if freq < 110.0: off = 0
					elif freq < 220.0: off = TABLE_STRIDE
					elif freq < 440.0: off = TABLE_STRIDE * 2
					elif freq < 880.0: off = TABLE_STRIDE * 3
					elif freq < 1760.0: off = TABLE_STRIDE * 4
					else: off = TABLE_STRIDE * 5
				tone = flat_tbl[off + (int(ph) & ts_mask)]
			if nz > 0.0 and wave != Wave.NOISE:
				tone = lerpf(tone, rng.randf_range(-1.0, 1.0), nz)
			var e := sustain_level
			if i < n_a:
				e = float(i) * inv_na
			elif i < n_ad:
				e = 1.0 - float(i - n_a) * d_slope
			elif i >= n_rel_start:
				e = maxf(0.0, float(n - 1 - i) * r_slope)
			var v := clampf(tone * e * gain, -1.0, 1.0)
			var s := int(v * AMPLITUDE)
			data[i * 2] = s & 0xFF
			data[i * 2 + 1] = (s >> 8) & 0xFF
		return _wrap_stream(data)

	# Extended DSP path.
	var has_detune := detune != 0.0 and wave != Wave.NOISE
	var det_mul := pow(2.0, (detune * 0.5) / 1200.0) if has_detune else 1.0
	var det_inv := 1.0 / det_mul

	var note_count := notes_arr.size() if has_notes else 1
	var note_muls := PackedFloat32Array()
	note_muls.resize(note_count)
	if has_notes:
		for k in note_count:
			note_muls[k] = pow(2.0, float(notes_arr[k]) / 12.0)
	else:
		note_muls[0] = 1.0
	var base_seg_n := maxi(1, n / note_count)

	var chord_count := chord_arr.size() if has_chord else 1
	var chord_muls := PackedFloat32Array()
	chord_muls.resize(chord_count)
	if has_chord:
		for c in chord_count:
			chord_muls[c] = pow(2.0, float(chord_arr[c]) / 12.0)
	else:
		chord_muls[0] = 1.0
	var chord_norm := 1.0 / sqrt(float(chord_count))

	# Unrolled scalar phase registers for 1..3 chord voices (covers all bank specs
	# with zero array indexing in the inner loop); fallback array for 4+ voices.
	var p0 := 0.0; var p1 := 0.0; var p2 := 0.0
	var q0 := 0.0; var q1 := 0.0; var q2 := 0.0
	var cm0: float = chord_muls[0]
	var cm1: float = chord_muls[1] if chord_count > 1 else 1.0
	var cm2: float = chord_muls[2] if chord_count > 2 else 1.0
	var off0 := 0; var off1 := 0; var off2 := 0
	var phases := PackedFloat64Array()
	var phases2 := PackedFloat64Array()
	if chord_count > 3:
		phases.resize(chord_count)
		if has_detune:
			phases2.resize(chord_count)

	var sub_ph := 0.0
	var vib_step := vibrato_rate * hz_to_ts
	var vib_ph := 0.0
	var has_vib := vibrato_depth != 0.0

	var exp_ratio := (f1 / f0) if sweep_exp else 1.0
	var exp_step := pow(exp_ratio, inv_n) if (sweep_exp and not has_notes) else 1.0
	var sweep_freq := f0

	# 2-pole resonant TPT/Cytomic State Variable Filter (unconditionally stable
	# across all cutoffs <= 0.40 * SAMPLE_RATE and all Q >= 0.5).
	var lp_max_hz := 0.40 * float(SAMPLE_RATE)
	var lp_start := clampf(lp_f0 if lp_f0 > 0.0 else lp_f1, 20.0, lp_max_hz)
	var lp_end := clampf(lp_f1 if lp_f1 > 0.0 else lp_start, 20.0, lp_max_hz)
	var lp_swept := lp_active and absf(lp_start - lp_end) > 0.5
	var lp_k := 1.0 / lp_q
	var lp_a1 := 0.0
	var lp_a2 := 0.0
	var lp_a3 := 0.0
	var lp_ic1 := 0.0
	var lp_ic2 := 0.0
	if lp_active:
		var g0 := tan(PI * lp_start * inv_sr)
		lp_a1 = 1.0 / (1.0 + g0 * (g0 + lp_k))
		lp_a2 = g0 * lp_a1
		lp_a3 = g0 * lp_a2
	var lp_step_mul := pow(lp_end / lp_start, 16.0 * inv_n) if lp_swept else 1.0
	var lp_fc := lp_start

	# 1-pole high-pass filter.
	var hp_a := 0.0
	var hp_x := 0.0
	var hp_y := 0.0
	if hp_active:
		var hp_rc := 1.0 / (TAU * clampf(hp_f, 10.0, 0.45 * float(SAMPLE_RATE)))
		hp_a = hp_rc / (hp_rc + inv_sr)

	# Soft tanh saturation.
	var drive_k := 1.0 + drive * 3.5
	var drive_norm := (1.0 / tanh(drive_k)) if drive > 0.0 else 1.0
	var has_drive := drive > 0.0
	var has_sub := sub > 0.0
	var has_nz := nz > 0.0 and wave != Wave.NOISE

	var sub_inv_norm := 1.0 / (1.0 + sub)
	var prev_note_idx := -1
	var seg_start := 0
	var seg_len := n
	var seg_exp_step := 1.0
	var seg_sweep_freq := f0
	var seg_na := 1
	var seg_nr := 1
	var seg_note_mul := 1.0
	var lin_step := (f1 - f0) * inv_n

	for i in n:
		var freq: float
		var note_env := 1.0

		if has_notes:
			var note_idx := mini(i / base_seg_n, note_count - 1)
			if note_idx != prev_note_idx:
				prev_note_idx = note_idx
				seg_start = note_idx * base_seg_n
				seg_len = (n - seg_start) if note_idx == note_count - 1 else base_seg_n
				seg_na = maxi(1, mini(int(0.004 * SAMPLE_RATE), seg_len / 5))
				seg_nr = maxi(1, mini(int(0.012 * SAMPLE_RATE), seg_len / 4))
				seg_sweep_freq = f0
				seg_note_mul = note_muls[note_idx]
				if sweep_exp:
					seg_exp_step = pow(exp_ratio, 1.0 / float(maxi(seg_len, 1)))
				p0 = 0.0; p1 = 0.0; p2 = 0.0
				q0 = 0.0; q1 = 0.0; q2 = 0.0
				if chord_count > 3:
					for c in chord_count:
						phases[c] = 0.0
						if has_detune:
							phases2[c] = 0.0
				sub_ph = 0.0
			var local_i := i - seg_start
			if local_i < seg_na:
				note_env = float(local_i) / float(seg_na)
			elif local_i >= seg_len - seg_nr:
				note_env = maxf(0.0, float(seg_len - 1 - local_i) / float(seg_nr))
			else:
				var mid_span := maxi(1, seg_len - seg_na - seg_nr)
				note_env = lerpf(1.0, 0.78, float(local_i - seg_na) / float(mid_span))
			if sweep_exp:
				freq = seg_sweep_freq * seg_note_mul
				seg_sweep_freq *= seg_exp_step
			elif f0 == f1:
				freq = f0 * seg_note_mul
			else:
				freq = lerpf(f0, f1, float(local_i) / float(maxi(seg_len, 1))) * seg_note_mul
		else:
			if sweep_exp:
				freq = sweep_freq
				sweep_freq *= exp_step
			else:
				freq = f0 + lin_step * float(i)

		if has_vib:
			vib_ph += vib_step
			freq *= 1.0 + vibrato_depth * sine_tbl[int(vib_ph) & ts_mask]

		# Refresh wavetable octave bands every 16 samples (0.7 ms) — eliminates
		# per-sample band branching while remaining 100% alias-free.
		if is_tbl_wave and ((i & 15) == 0 or (has_notes and i == seg_start)):
			var f_c0 := freq * cm0
			off0 = (0 if f_c0 < 110.0 else TABLE_STRIDE if f_c0 < 220.0 else TABLE_STRIDE * 2 if f_c0 < 440.0 else TABLE_STRIDE * 3 if f_c0 < 880.0 else TABLE_STRIDE * 4 if f_c0 < 1760.0 else TABLE_STRIDE * 5)
			if chord_count >= 2:
				var f_c1 := freq * cm1
				off1 = (0 if f_c1 < 110.0 else TABLE_STRIDE if f_c1 < 220.0 else TABLE_STRIDE * 2 if f_c1 < 440.0 else TABLE_STRIDE * 3 if f_c1 < 880.0 else TABLE_STRIDE * 4 if f_c1 < 1760.0 else TABLE_STRIDE * 5)
			if chord_count >= 3:
				var f_c2 := freq * cm2
				off2 = (0 if f_c2 < 110.0 else TABLE_STRIDE if f_c2 < 220.0 else TABLE_STRIDE * 2 if f_c2 < 440.0 else TABLE_STRIDE * 3 if f_c2 < 880.0 else TABLE_STRIDE * 4 if f_c2 < 1760.0 else TABLE_STRIDE * 5)

		var tone := 0.0
		if wave == Wave.NOISE:
			tone = rng.randf_range(-1.0, 1.0)
		elif chord_count == 1:
			var step := freq * hz_to_ts
			if has_detune:
				p0 += step * det_mul
				q0 += step * det_inv
				tone = 0.5 * (flat_tbl[off0 + (int(p0) & ts_mask)]
					+ flat_tbl[off0 + (int(q0) & ts_mask)])
			else:
				p0 += step
				tone = flat_tbl[off0 + (int(p0) & ts_mask)]
		elif chord_count == 2:
			var s0 := freq * cm0 * hz_to_ts
			var s1 := freq * cm1 * hz_to_ts
			if has_detune:
				p0 += s0 * det_mul; q0 += s0 * det_inv
				p1 += s1 * det_mul; q1 += s1 * det_inv
				tone = (0.5 * (flat_tbl[off0 + (int(p0) & ts_mask)] + flat_tbl[off0 + (int(q0) & ts_mask)]
					+ flat_tbl[off1 + (int(p1) & ts_mask)] + flat_tbl[off1 + (int(q1) & ts_mask)])) * chord_norm
			else:
				p0 += s0; p1 += s1
				tone = (flat_tbl[off0 + (int(p0) & ts_mask)]
					+ flat_tbl[off1 + (int(p1) & ts_mask)]) * chord_norm
		elif chord_count == 3:
			var s0 := freq * cm0 * hz_to_ts
			var s1 := freq * cm1 * hz_to_ts
			var s2 := freq * cm2 * hz_to_ts
			if has_detune:
				p0 += s0 * det_mul; q0 += s0 * det_inv
				p1 += s1 * det_mul; q1 += s1 * det_inv
				p2 += s2 * det_mul; q2 += s2 * det_inv
				tone = (0.5 * (flat_tbl[off0 + (int(p0) & ts_mask)] + flat_tbl[off0 + (int(q0) & ts_mask)]
					+ flat_tbl[off1 + (int(p1) & ts_mask)] + flat_tbl[off1 + (int(q1) & ts_mask)]
					+ flat_tbl[off2 + (int(p2) & ts_mask)] + flat_tbl[off2 + (int(q2) & ts_mask)])) * chord_norm
			else:
				p0 += s0; p1 += s1; p2 += s2
				tone = (flat_tbl[off0 + (int(p0) & ts_mask)]
					+ flat_tbl[off1 + (int(p1) & ts_mask)]
					+ flat_tbl[off2 + (int(p2) & ts_mask)]) * chord_norm
		else:
			var acc := 0.0
			for c in chord_count:
				var cf := freq * chord_muls[c]
				var off := (_band_of(cf) * TABLE_STRIDE) if is_tbl_wave else 0
				if has_detune:
					var pa := phases[c] + cf * det_mul * hz_to_ts
					var pb := phases2[c] + cf * det_inv * hz_to_ts
					phases[c] = pa
					phases2[c] = pb
					acc += 0.5 * (flat_tbl[off + (int(pa) & ts_mask)] + flat_tbl[off + (int(pb) & ts_mask)])
				else:
					var pa := phases[c] + cf * hz_to_ts
					phases[c] = pa
					acc += flat_tbl[off + (int(pa) & ts_mask)]
			tone = acc * chord_norm

		if has_sub:
			sub_ph += freq * 0.5 * hz_to_ts
			tone = (tone + sub * sine_tbl[int(sub_ph) & ts_mask]) * sub_inv_norm

		if has_nz:
			tone = lerpf(tone, rng.randf_range(-1.0, 1.0), nz)

		tone *= note_env

		if lp_active:
			if lp_swept and (i & 15) == 0 and i > 0:
				lp_fc = clampf(lp_fc * lp_step_mul, 20.0, lp_max_hz)
				var g := tan(PI * lp_fc * inv_sr)
				lp_a1 = 1.0 / (1.0 + g * (g + lp_k))
				lp_a2 = g * lp_a1
				lp_a3 = g * lp_a2
			var v3 := tone - lp_ic2
			var v1 := lp_a1 * lp_ic1 + lp_a2 * v3
			var v2 := lp_ic2 + lp_a2 * lp_ic1 + lp_a3 * v3
			lp_ic1 = 2.0 * v1 - lp_ic1
			lp_ic2 = 2.0 * v2 - lp_ic2
			tone = v2

		if hp_active:
			var hp_out := hp_a * (hp_y + tone - hp_x)
			hp_x = tone
			hp_y = hp_out
			tone = hp_out

		if has_drive:
			tone = tanh(tone * drive_k) * drive_norm

		var e := sustain_level
		if i < n_a:
			e = float(i) * inv_na
		elif i < n_ad:
			e = 1.0 - float(i - n_a) * d_slope
		elif i >= n_rel_start:
			e = maxf(0.0, float(n - 1 - i) * r_slope)
		var v := clampf(tone * e * gain, -1.0, 1.0)
		var s := int(v * AMPLITUDE)
		data[i * 2] = s & 0xFF
		data[i * 2 + 1] = (s >> 8) & 0xFF

	return _wrap_stream(data)

static func _wrap_stream(data: PackedByteArray) -> AudioStreamWAV:
	var stream := AudioStreamWAV.new()
	stream.format = AudioStreamWAV.FORMAT_16_BITS
	stream.mix_rate = SAMPLE_RATE
	stream.stereo = false
	stream.data = data
	return stream
