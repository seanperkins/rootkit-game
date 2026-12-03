# Dark Cyberpunk Audio Overhaul — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use ml:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Deliver dark cyberpunk / darksynth stereo `.ogg` adaptive music stems, upgraded resonant-filter/multi-note pure `Synth` SFX, priority voice pool + ascending XP combo pitch, real-time Godot bus DSP + pause ducking, and Hub ambience + UI SFX.

**Architecture:** Wave 1 runs two disjoint parallel swarm workers — `audio-stems` generates `tools/render_music.py` and the 8 seamless 44.1 kHz stereo `.ogg` stems under `audio/music/`, while `audio-synth-dsp` upgrades `scripts/audio/synth.gd`, adds `scripts/audio/bus_fx.gd`, upgrades `scripts/audio/sfx.gd`, and updates `tests/test_synth.gd`. Wave 2 (`audio-music-menu`) upgrades `scripts/audio/music.gd` and `scripts/meta/meta_screen.gd`, adds `tests/test_audio_mix.gd`, and verifies all 73 suites.

**Tech Stack:** Godot 4.7, GDScript, Godot `AudioServer`/`AudioEffect*`, Python 3 + `ffmpeg` Ogg Vorbis.

**Spec:** `docs/superpowers/specs/2026-12-03-audio-overhaul-design.md`

---

### Task 1 (`audio-stems`): Darksynth Stem Generator & 8 `.ogg` Loops
**Files:**
- Create: `tools/render_music.py`
- Create: `audio/music/{hub_ambient,subnet1_base,subnet1_high,subnet2_base,subnet2_high,subnet3_base,subnet3_high,boss_layer}.ogg`
- [ ] Write reproducible zero-dependency Python darksynth renderer (44.1 kHz stereo, 120 BPM, A Phrygian `A1 = 55 Hz`, 8 bars = `16.000 s`, SVF resonant filters, kick-driven sidechain ducking, detuned supersaws, punchy drums, stereo chorus/panning, seamless loop boundaries).
- [ ] Render all 8 `.ogg` stems via `ffmpeg` and verify duration (~16 s), sample rate (44100 Hz), stereo (2 ch), and healthy non-clipping RMS via `ffprobe`/Python.
- [ ] Commit `tools/render_music.py` and `audio/music/*.ogg`.

### Task 2 (`audio-synth-dsp`): Pure `Synth` DSP, `BusFx` & `Sfx` Overhaul
**Files:**
- Create: `scripts/audio/bus_fx.gd`
- Modify: `scripts/audio/synth.gd`, `scripts/audio/sfx.gd`, `tests/test_synth.gd`
- [ ] Add `sweep_exp`, `detune`, `sub`, `lp_f0/lp_f1/lp_q`, `hp_f`, `drive`, `notes`, `chord` to `Synth.DEFAULTS` & `Synth.build()`.
- [ ] Retune fanfares (`notes`/`chord`), distinct 3-boss signatures (`sentinel_*`, `worm_*`, `root_*`), combat/fire timbres, and add `ui_hover`, `ui_click`, `ui_buy`, `ui_error`.
- [ ] Implement `BusFx` (`Master` limiter, `SFX` compressor + subtle reverb, `Music` reverb + dynamic LPF + `set_music_cutoff`).
- [ ] Upgrade `Sfx` to 20 voices (14 general + 6 priority), ascending 8-step pentatonic XP combo pitch, and `play_ui()`.
- [ ] Expand `tests/test_synth.gd` and verify `tools/run_tests.sh test_synth test_audio_events test_ensemble test_feel test_determinism_rules`.
- [ ] Commit Task 2.

### Task 3 (`audio-music-menu`): Adaptive Stem `Music`, Menu Ambience & UI SFX
**Files:**
- Modify: `scripts/audio/music.gd`, `scripts/meta/meta_screen.gd`, `tools/run_tests.sh`
- Create: `tests/test_audio_mix.gd`
- [ ] Wire 3 phase-locked stereo stem players (`_stem_base`, `_stem_high`, `_stem_boss`) + `BusFx.set_music_cutoff` pause ducking into `music.gd` while keeping `test_ensemble` 100% intact.
- [ ] Wire `hub_ambient.ogg` loop and `ui_hover`/`ui_click`/`ui_buy`/`ui_error` SFX into `meta_screen.gd`.
- [ ] Write `tests/test_audio_mix.gd`, register in `tools/run_tests.sh`, verify `test_audio_mix test_ensemble test_synth test_audio_events test_meta test_meta_layout test_settings_overlay test_determinism_rules`.
- [ ] Commit Task 3.

### Task 4: Full 73-Suite Verification Gate
- [ ] Run `godot --headless --import --quit` to import `.ogg` assets & `BusFx`, then run complete `tools/run_tests.sh` (all 72 functional suites + `perf_milestone0`).
