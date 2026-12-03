# Dark Cyberpunk Audio Overhaul — Design Spec

Date: 2026-12-03
Status: Approved

## Goal & Constraints
Upgrade ROOTKIT from dry mono prototype tones to a cohesive **dark cyberpunk / darksynth** audio experience (Carpenter Brut / Perturbator / Hotline Miami / Synthetik feel):
- **Hybrid architecture:** Reproducible offline-rendered 44.1 kHz stereo `.ogg` darksynth music stems (`tools/render_music.py` -> `audio/music/*.ogg`) paired with an upgraded pure GDScript `Synth` DSP engine, priority-protected `Sfx` voice pool with ascending XP combo pitch, real-time Godot `AudioServer` bus DSP (limiter, compression, stereo space, pause/offer low-pass ducking), and Hub/Menu ambience + UI SFX.
- Preserve strict simulation decoupling (`run.gd` never holds an audio node reference; `feel.sfx` / `feel.voice_pending` / `run.threat()` stay the only boundary).
- Keep `Synth` pure `RefCounted` (headless testable) and keep `test_synth`, `test_audio_events`, `test_ensemble`, and `test_determinism_rules` 100% green.

## 1. Upgraded Pure `Synth` DSP (`scripts/audio/synth.gd`)
Extend `DEFAULTS` with optional, backwards-compatible DSP keys (when left at defaults, existing deterministic behavior and fast constant-pitch paths remain intact):
- `sweep_exp: bool = false` — exponential pitch sweep `f0 * pow(f1 / f0, t)` for snappy transients.
- `detune: float = 0.0` — dual-oscillator unison detune in cents (`±detune * 0.5`).
- `sub: float = 0.0` — `-1 octave` pure sine sub-oscillator mix (`0..1`).
- `lp_f0: float = 0.0`, `lp_f1: float = 0.0`, `lp_q: float = 0.7` — 2-pole resonant Chamberlin state-variable low-pass filter with cutoff envelope (`lp_f0` -> `lp_f1`, clamped safely below `0.42 * SAMPLE_RATE`).
- `hp_f: float = 0.0` — 1-pole high-pass filter cutoff in Hz (for crisp hats, shatters, UI ticks).
- `drive: float = 0.0` — soft `tanh` analog saturation (`0..1`) applied before `env * gain`.
- `notes: Array = []` — sequential semitone arpeggio notes evenly partitioning `dur`, each with its own micro-attack/release so fanfares play distinct musical steps.
- `chord: Array = []` — simultaneous semitone intervals mixed and normalized for rich power-fifth / triad / tritone stabs.

### Timbre Upgrades
- **Musical fanfares (`notes` / `chord`):** `level_up` (4-note A-Phrygian rising arp), `card_rare` (2-note bright fifth), `card_epic` (3-note shimmering triad), `fusion_complete` (4-note detuned supersaw chord fanfare + sub impact), `chest_open` (5-note jackpot flourish), `pickup_repair` (warm rising 3-note chime), `courier_kill` (bright 3-note bounty), `win` (triumphant chord arp), `death` (descending power-down minor/tritone drop).
- **Distinct Boss Signatures:**
  - `sentinel_charge` / `sentinel_arrive` / `sentinel_kill`: crystalline high-Q metallic resonant sweeps + chord chime.
  - `worm_charge` / `worm_arrive` / `worm_kill`: heavy sub-oscillator squelchy resonant saw rumble + vibrato.
  - `root_charge` / `root_arrive` / `root_kill`: detuned cathedral tritone chord (`[0, 6, 12]`) + massive sub drop.
- **Combat Polish:** Exponential sweeps + LPF envelopes across `FIRE_SPECS` (all 8 vectors), `hit_light` / `hit_medium` / `hit_heavy`, `kill`, `crit_hit`, `shatter`, `cache_break`, `skill_*`, and `pickup_*`.
- **Menu UI SFX (4 new `EVENTS`):** `"ui_hover"`, `"ui_click"`, `"ui_buy"`, `"ui_error"` (6 distinct variants each).

## 2. Bus DSP Chain (`scripts/audio/bus_fx.gd`)
`class_name BusFx extends RefCounted`: idempotently creates `"SFX"` and `"Music"` buses and installs Godot built-in `AudioEffect` chains once per bus (checked by effect count/type so scene transitions never duplicate effects):
- **`Master`:** `AudioEffectLimiter` (`ceiling_db = -0.5`, `threshold_db = -2.0`).
- **`SFX`:** `AudioEffectCompressor` (`threshold = -10.0`, `ratio = 3.0`, `attack_us = 2000.0`, `release_ms = 80.0`) + subtle `AudioEffectReverb` (`room_size = 0.22`, `damping = 0.65`, `wet = 0.08`, `dry = 0.96`).
- **`Music`:** `AudioEffectReverb` (`room_size = 0.45`, `damping = 0.55`, `wet = 0.14`, `dry = 0.92`) + `AudioEffectLowPassFilter` (`cutoff_hz = 20500.0`, `resonance = 0.6`).
- Helper `BusFx.set_music_cutoff(hz: float) -> void` smoothly updates the `"Music"` bus LPF cutoff for pause/card-draft ducking (`20500.0 Hz` active <-> `950.0 Hz` ducked).

## 3. Priority Voices & Ascending Combo Pitch (`scripts/audio/sfx.gd`)
- Two-tier voice pool (`VOICES := 20`: `14` general voices + `6` protected priority voices).
- `PRIORITY_IDS` (`level_up`, `fusion_complete`, `chest_open`, `skill_*`, `*_arrive`, `*_kill`, `win`, `death`, `pickup_repair`, `pickup_magnet`, `pickup_emp`, `sentinel_exposed`, `root_phase`, `teleport_*`, `ui_*`) route to the 6 protected voices so high-rate combat blips never truncate hero moments.
- Ascending XP shard combo pitch: consecutive `"pickup"` calls within `400 ms` step through `PICKUP_SCALE := [0, 2, 3, 5, 7, 10, 12, 15]` semitones (`pow(2.0, semis / 12.0)`), clamping at the top and resetting after `400 ms` idle.
- Add `play_ui(id: String)` (bypassing rate limit jitter for crisp menu feedback at `pitch_scale = 1.0`).

## 4. Stereo Darksynth Music Stems (`tools/render_music.py` -> `audio/music/*.ogg`)
Zero-dependency Python DSP script generating 8 seamless 8-bar (`16.000 s`) 44.1 kHz stereo Ogg Vorbis loops locked to **120 BPM in A Phrygian (`A1 = 55 Hz`)**:
- `hub_ambient.ogg`: sub-drone, slow resonant stereo pad, distant terminal pulse (no drums).
- `subnet1_base.ogg` & `subnet1_high.ogg`: Edge driving sidechain-pumped 16th bass + punchy kick/hats -> gated snare + detuned saw lead/arp.
- `subnet2_base.ogg` & `subnet2_high.ogg`: Relay syncopated acid resonant bass + industrial percussion -> double-time hats + aggressive octave Phrygian lead.
- `subnet3_base.ogg` & `subnet3_high.ogg`: Core heavy sub-octave bass + 4-on-the-floor kick + dark brass pad -> roaring supersaw climax lead + snare fills.
- `boss_layer.ogg`: Distorted tritone brass drone + industrial sub-toms + high tension ostinato.

## 5. Adaptive `Music` Player & Menu Audio (`scripts/audio/music.gd`, `scripts/meta/meta_screen.gd`)
- **`music.gd`:**
  - Keeps ALL existing constants (`SCALE`, `PROGRESSION`, `BPM_CALM`, `BPM_HOT`, `VOICE_DEGREES`, `VOICE_OCTAVES`), `semitones()`, `voice_pitch()`, `ensemble_allowed()`, and `_ensemble` voices so `test_ensemble` passes 100%.
  - Adds 3 phase-locked stereo stem players (`_stem_base`, `_stem_high`, `_stem_boss`) on `"Music"` bus:
    - Loads the 8 `res://audio/music/*.ogg` stems (cached statically, `loop = true`), cleanly falling back to procedural bed if any stream fails to load.
    - Switches `base`/`high` stems when `run.subnet` changes while preserving playback position (`seek(pos)`).
    - Smoothly fades `_stem_high` across `threat 0.25..0.75` (pulled back during `CLEARED`/collapse) and `_stem_boss` when `run.boss_present()`.
    - Smoothly sweeps `BusFx.set_music_cutoff()` between `20500 Hz` (active) and `950 Hz` (`run.paused` or `run.user_paused`).
    - Stops stems cleanly on terminal `WIN`/`LOSS`/`ended`.
- **`meta_screen.gd`:**
  - Loops `audio/music/hub_ambient.ogg` on `"Music"` bus (setting `BusFx.set_music_cutoff(20500.0)` and applying saved `volume_music`).
  - Attaches an `Sfx` node and wires `ui_hover` (focus/mouse-enter), `ui_click` (buttons/toggles/navigation), `ui_buy` (successful shop purchase), and `ui_error` (unaffordable shop click / refused action).

## 6. Verification
- Expand `tests/test_synth.gd` for all new DSP keys, distinct boss waveforms, and `ui_*` specs.
- Create `tests/test_audio_mix.gd` (registered in `tools/run_tests.sh`) testing `BusFx` installation & cutoff ducking, `Sfx` priority pool & ascending pickup combo pitch, loading/looping of all 8 `.ogg` stems, and `Music` subnet/threat/boss stem fades & pause ducking.
- Run full `tools/run_tests.sh` (all 73 suites + `perf_milestone0`).
