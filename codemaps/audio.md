> Generated: 2026-12-07 | Token-lean format for LLM context

# Audio and feel

Hybrid **dark cyberpunk / darksynth** audio architecture:
- **Music:** 8 reproducible 44.1 kHz stereo `.ogg` loops (`audio/music/*.ogg`, rendered by `tools/render_music.py`) crossfaded adaptively by `music.gd`, harmonized with a live beat-quantized 120 BPM A-Phrygian action ensemble.
- **SFX:** 100% procedural pure GDScript `Synth` DSP (`AudioStreamWAV` cached at boot) routed through a two-tier priority `Sfx` voice pool and Godot `AudioServer` bus DSP (`BusFx`).

Direction of coupling: **the simulation never holds a node reference.** `run.gd` writes
event ids into `feel.sfx` and voice bits into `feel.voice_pending`; `sfx.gd` and `music.gd`
drain/poll in the opposite direction so the tick stays headless-testable.

```
run.gd ──emit(id)────────> feel.sfx           ──drained by──> sfx.gd   ──> Synth.build_bank() ──> SFX Bus (Comp+Reverb)
run.gd ──emit_voice(i)───> feel.voice_pending ──drained by──> music.gd ──> Voice Pool         ──> Music Bus (Reverb+LPF)
run.gd <──threat() / subnet / boss_present() / paused ─────── music.gd ──> 3 Stereo .ogg Stems ──┘
meta_screen.gd ──> hub_ambient.ogg (Music Bus) + ui_hover/click/buy/error (SFX Bus) ──> Master Bus (Limiter)
```

## `scripts/run/feel.gd` — `Feel`, PURE `RefCounted`

Shake trauma (`MAX_OFFSET 26`, `TRAUMA_DECAY 1.6`, `offset = MAX_OFFSET * trauma² * noise()`),
damage numbers (`NUMBER_CAP 24`, `NUMBER_LIFE 0.75 s`), directional impact bursts (`IMPACT_CAP 24`,
`0.24 s`), per-slot recoil (`kick(slot)`), outbound `sfx` queue, and 10-voice harmonic ensemble bitmask
(`VOICE_CHASE(0)..VOICE_RANGED(5)`, `VOICE_PLAYER0(6)..VOICE_PLAYER3(9)`). Hitstop is deterministic
(`run.hitstop_ticks`); nothing writes `Engine.time_scale`.

## `scripts/audio/bus_fx.gd` — `BusFx`, `RefCounted`

Idempotently creates `"SFX"` and `"Music"` buses and installs Godot built-in DSP chains once per bus:
- **`Master`:** `AudioEffectLimiter` (`ceiling_db = -0.5`, `threshold_db = -2.0`).
- **`SFX`:** `AudioEffectCompressor` (`threshold = -10.0`, `ratio = 3.0`, `attack_us = 2000`, `release_ms = 80`) + subtle `AudioEffectReverb` (`room_size = 0.22`, `wet = 0.08`).
- **`Music`:** `AudioEffectReverb` (`room_size = 0.45`, `wet = 0.14`) + dynamic `AudioEffectLowPassFilter` (`cutoff_hz` `MUSIC_CUTOFF_OPEN = 20500.0` ↔ `MUSIC_CUTOFF_DUCKED = 950.0` via `set_music_cutoff(hz)` / `get_music_cutoff()`).

## `scripts/audio/synth.gd` — `Synth`, PURE `RefCounted`

Synthesizes 22050 Hz 16-bit signed mono `AudioStreamWAV` (`VARIANTS = 6` distinct buffers per id,
band-limited wavetables across `BANDS = 6` octaves, cached in static `_bank_cache`).

| Spec key (`DEFAULTS`) | Purpose |
|---|---|
| `wave`, `f0`, `f1`, `dur`, `attack`, `decay`, `sustain`, `release`, `noise`, `gain`, `steps` | Core oscillator, ADSR (auto-normalized if crowded), noise mix, semitone variant steps |
| `vibrato_rate`, `vibrato_depth`, `sweep_exp` | Vibrato modulation and exponential pitch sweeps (`f0 * (f1/f0)^t`) for snappy transients |
| `detune`, `sub`, `drive` | Dual-osc unison detune (cents), `-1 oct` sine sub-oscillator, soft `tanh` saturation |
| `lp_f0`, `lp_f1`, `lp_q`, `hp_f` | Unconditionally stable TPT/Cytomic 2-pole resonant LPF envelope + 1-pole HPF |
| `notes`, `chord` | Sequential arpeggio steps (`notes`) and normalized simultaneous intervals (`chord`) |

### Event bank highlights (`EVENTS` + `FIRE_SPECS` + `VOICE_SPECS`)
- **Musical fanfares (`notes`/`chord`):** `level_up`, `card_rare`, `card_epic`, `fusion_complete`, `chest_open`, `pickup_repair`, `courier_kill`, `win`, `death`.
- **Distinct 3-boss signatures:** `sentinel_*` (high-Q crystalline resonant sweeps + chord), `worm_*` (heavy sub-saw squelchy rumble + vibrato), `root_*` (detuned cathedral tritone chord `[0, 6, 12]` + sub-drop).
- **Skills, combat & pickups:** `skill_operator`, `skill_ghost`, `skill_bulwark`, `skill_virus`, `crit_hit`, `shatter`, `cache_break`, `pickup_repair`, `pickup_magnet`, `pickup_emp`, `courier_arrive`, `wave_alert`, 8 `FIRE_SPECS`, `hit_light/medium/heavy`, `kill`, `flip`, `pickup`.
- **Menu UI SFX:** `ui_hover`, `ui_click`, `ui_buy`, `ui_error`.

`test_synth` enforces duration, non-clipping (`<= 1.0`), determinism, silent tail (`<= 0.02`),
band-limiting, distinct boss waveforms, and 6 distinct variants for every bank id.
`test_audio_events` greps `run.gd` for literal `feel.emit("...")` sites plus `HIT_SOUNDS`.

## `scripts/audio/sfx.gd` — `Sfx`, `Node`

- Calls `BusFx.ensure_all()` and applies saved `volume_sfx` (mute at `0`, `linear_to_db(maxf(v, 0.0001))`).
- **Two-tier voice pool (`VOICES = 20`):** `GENERAL_VOICES = 14` + `PRIORITY_VOICES = 6` (`PRIORITY_IDS`: fanfares, skills, boss events, pickups, `win`/`death`, `ui_*`) so high-rate hits/fire never truncate hero sounds.
- **Hit-SFX dedup:** `run._steps78_drain` emits each `HIT_SOUNDS` weight class at most once per cascade pass.
- **Rate limiter (`RATE_LIMIT`):** Drops overflow (`hit_*` 11/s, `kill` 12/s, `pickup` 7/s, `flip` 8/s, `DEFAULT_RATE 20/s`).
- **Ascending XP combo pitch:** Consecutive `"pickup"` plays within `PICKUP_STREAK_MS = 400` step up `PICKUP_SCALE = [0, 2, 3, 5, 7, 10, 12, 15]` semitones via `pickup_streak_pitch(streak)`.
- **`play_ui(id)`:** Plays on priority pool at unity pitch (`35 ms` debounce on `"ui_hover"`).

## `scripts/audio/music.gd` & `tools/render_music.py`

- **`tools/render_music.py`** (Python 3 + embedded C99 darksynth DSP + `ffmpeg` Ogg Vorbis) renders **8 seamless 8-bar (`16.000 s`) 44.1 kHz stereo loops** at **120 BPM in A Phrygian (`A1 = 55 Hz`, `i-i-VI-v | i-i-VI-bII`)** with 2-bar pre-roll wrap:
  `hub_ambient.ogg`, `subnet1_base/high.ogg` (Edge driving bass/kick/snare/lead), `subnet2_base/high.ogg` (Relay 303 acid/industrial), `subnet3_base/high.ogg` (Core supersaw climax), `boss_layer.ogg` (tritone brass + industrial toms).
- **`Music` (`scripts/audio/music.gd`):**
  - Resilient `load_stem(path)` checks `ResourceLoader.exists()` → `load()` with `AudioStreamOggVorbis.load_from_file()` fallback, sets `loop = true`, caches in `_stems_cache`.
  - Runs 3 phase-locked stereo `AudioStreamPlayer`s (`_stem_base`, `_stem_high`, `_stem_boss`): swaps `base`/`high` on `run.subnet` change preserving playback position (`seek(pos)`), smoothly crossfades `_stem_high` across `threat 0.25..0.75` (pulled back when `CLEARED`) and `_stem_boss` on `run.boss_present()`, and smoothly ducks `BusFx.set_music_cutoff()` to `950 Hz` while `run.paused` or `run.user_paused` (`20500 Hz` active, reset in `_exit_tree()`).
  - Keeps beat-quantized 120 BPM A-Phrygian `_ensemble` voices (`SCALE`, `PROGRESSION`, `VOICE_DEGREES`, `VOICE_OCTAVES`, `ensemble_allowed()`, mute-edge clearing) playing in key on top of the stems, with procedural bed fallback if stems are absent.
  - Stops stems on terminal `WIN`/`LOSS`/`ended`.
- **Menu audio (`meta_screen.gd`):** Loops `hub_ambient.ogg` on `"Music"` bus (open LPF) and plays `ui_hover`/`ui_click`/`ui_buy`/`ui_error` via `_ui_sfx` on `"SFX"` bus.

## Suites

`test_feel`, `test_synth`, `test_audio_events`, `test_ensemble`, `test_audio_mix`, plus hitstop cases in `test_run`.
