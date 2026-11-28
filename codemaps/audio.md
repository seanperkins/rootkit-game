> Generated: 2026-11-28 | Token-lean format for LLM context

# Audio and feel

Every sound in the game is synthesized in code at boot. No `.ogg`, no `.wav` on
disk — the same rule that keeps image assets and font files out of the repo.

Direction of coupling: **the simulation never holds a node reference.** `run.gd`
appends event ids to `feel.sfx` and sets voice bits in `feel.voice_pending`;
`sfx.gd` drains `feel.sfx` and `music.gd` drains `feel.voice_pending` and polls
`run.threat()`. That reverse dependency keeps the simulation reachable headless.

```
run.gd ──emit(id)────────> feel.sfx           ──drained by──> sfx.gd   ──> Synth.build_bank()
run.gd ──emit_voice(i)───> feel.voice_pending ──drained by──> music.gd ──> Synth.build_voice_bank()
run.gd <──threat() / boss_present()───────────────────────── music.gd ──> Synth.build(note spec)
```

## `scripts/run/feel.gd` — `Feel`, PURE `RefCounted`

Shake trauma, damage numbers, directional impact bursts, per-slot recoil,
outbound SFX events, and harmonic ensemble voice latches. No scene tree, no clock.

**Hitstop is not here:** `run.hitstop_ticks` (`SessionRules.HITSTOP_TICKS = 4`)
freezes the world for a fixed number of ticks above the guard across every peer.
Nothing writes `Engine.time_scale`; `test_determinism_rules` greps for it.

| Const | Value | Note |
|---|---|---|
| `MAX_OFFSET` | 26.0 | peak camera displacement at trauma 1.0 |
| `TRAUMA_DECAY` | 1.6 | per second |
| `NUMBER_CAP` / `NUMBER_LIFE` / `NUMBER_RISE` | 24 / 0.75 s / 42.0 | oldest evicted, pruned in `step` |
| `IMPACT_CAP` / `IMPACT_LIFE` | 24 / 0.24 s | oldest evicted; presentation only |
| `VOICE_COUNT` | 10 | `VOICE_CHASE(0)..VOICE_RANGED(5)`, `VOICE_PLAYER0(6)..VOICE_PLAYER3(9)` |

`offset = MAX_OFFSET * trauma² * noise()`, trauma clamped to 1.0, `noise()` returns
magnitude ≤ 1 (injectable via `set_noise`). The `shake` preference scales the
composed offset in `run.gd` outside the square. `recoil` has one value per player
slot (`kick(slot)` sets 1.0, decays at 9/s above the guard).

API: `add_trauma`, `shake_offset`, `add_number`, `add_impact`, `kick(slot)`,
`emit(id)`, `drain_sfx()`, `emit_voice(index)`, `drain_voice() -> int` (bitmask),
`step(unscaled_dt)`, `set_noise(callable)`. `VOICE_IDS` maps indices 0..9 to
`"voice_chase".."voice_player3"`.

## `scripts/audio/synth.gd` — `Synth`, PURE `RefCounted`

Builds `AudioStreamWAV` (`Resource`, pure) from a spec dictionary.

| Const | Value |
|---|---|
| `SAMPLE_RATE` | 22050 (16-bit signed PCM, mono) |
| `VARIANTS` | 6 buffers per event id |
| `TABLE_SIZE` / `BASE_HZ` / `BANDS` | 2048 / 55.0 / 6 |

Spec keys (`DEFAULTS`): `wave` (SINE/SQUARE/SAW/NOISE), `f0`, `f1` (swept),
`dur`, `attack`, `decay`, `sustain`, `release`, `noise`, `gain`, `steps`,
`vibrato_rate`, `vibrato_depth`.

- **Band-limited oscillators:** Square and saw sum harmonics under Nyquist into
  per-octave wavetables (~0.95 s bank build vs 12 s per-sample). `Synth.build()`
  hoists spec fields and caches the wavetable once for constant-pitch specs
  (`f0 == f1` and `vibrato_depth == 0`). `test_synth` compares slew against a
  naive oscillator.
- **Variation pools:** `steps` cycles semitone offsets per variant so the ear
  never locks onto one buffer; `test_synth` checks **every** id has distinct
  variants.
- **Static caches:** `build_bank()` and `build_voice_bank()` (`VOICE_SPECS`)
  cache in statics to avoid re-synthesizing on menu↔run swaps. Fire ids derive
  from `Module.VectorKind` (`FIRE_SPECS`), so new vectors always have bank entries.

## `scripts/audio/sfx.gd` — `Sfx`, `Node`

`ensure_bus()` idempotently creates `"SFX"` via `add_bus` + `set_bus_name` when
`get_bus_index("SFX") < 0`. `_ready()` applies saved `volume_sfx` through
`apply_volume()` (honoring mute at 0; `linear_to_db(maxf(v, 0.0001))` avoids `-INF`).

| Const | Value |
|---|---|
| `VOICES` | 16, round-robin, pitch jitter 0.94–1.07 |
| `RATE_LIMIT` | `hit_light/medium/heavy` 11, `kill` 12, `pickup` 7, `flip` 8 |
| `DEFAULT_RATE` | 20.0 (overflow dropped, never queued) |

### Event ids (`Synth.EVENTS` + `FIRE_SPECS`)

- Combat/UI: fire (one per `VectorKind`), `hit_light` / `hit_medium` / `hit_heavy`,
  `kill`, `flip`, `pickup`, `level_up`, `card_select`, `card_decline`, `hurt`,
  `low_integrity`, `gate_open`, `collapse`, `win`, `death`.
- Minibosses: `miniboss_charge`, `miniboss_arrive`, `miniboss_kill`.
- Themed bosses & transfer: `sentinel_charge` / `sentinel_arrive` / `sentinel_kill`,
  `worm_charge` / `worm_arrive` / `worm_kill`, `root_charge` / `root_arrive` / `root_kill`,
  `spire_capture`, `sentinel_exposed`, `worm_regen`, `root_phase`,
  `teleport_charge`, `teleport_arrive`.

Hit weight comes from `run._hit_weight[type]`, resolved at boot from **base**
integrity (6–16 / 34–70 / 170–700) so subnet scaling does not turn every grunt
into a heavy hit. `test_audio_events` greps `run.gd` for emit sites and separately
scans `HIT_SOUNDS` (indirect lookup tables must be registered there).

## `scripts/audio/music.gd` — generative music & harmonic ensemble

No tracks or stems. An eighth-note beat clock polls `run.threat()` at bar lines
and triggers synthesized notes; its 17 synthesized WAVs are cached once in
`static var _streams_cache`.

| Const | Value |
|---|---|
| `ROOT_HZ` | 55.0 (A1) |
| `SCALE` | `[0, 1, 3, 5, 7, 8, 10]` (Phrygian; ♭2 reads as menace) |
| `PROGRESSION` | `[0, 0, 5, 4]` (i–i–VI–v, unresolved) |
| `BPM_CALM` / `BPM_HOT` | 88 / 124 (sampled at bar lines only to avoid warble) |
| `STEPS_PER_BAR` / `VOICES` | 8 / 8 |

| Layer | Gate |
|---|---|
| `bass` | always (bar line) |
| `pulse` | `threat > 0.12`, quarter notes |
| `offbeat` | `threat > 0.55` |
| `arp` | `threat > 0.32`; density every 4th → 2nd → every eighth |
| `pedal` | `run.boss_present()` — tritone outside scale |

- **Harmonic action ensemble:** `Music` also runs a beat-quantized `_ensemble`
  voice pool over `Synth.build_voice_bank()`, pitched to the active chord via
  `VOICE_DEGREES`, `VOICE_OCTAVES`, `semitones()` and `voice_pitch()`. On each
  step it drains `feel.drain_voice()` when `ensemble_allowed()` (both Master and
  Music buses unmuted/audible); `_listeners` flushes queued ensemble voices on
  mute edges via `notify_volume_change()`.
- `run.threat()` is not raw enemy count: a cleared subnet returns 0.08; a live
  boss floors it at 0.78.

## Preferences

`volume_master`, `volume_sfx`, `volume_music`, `shake` (0–2, zero supported),
`damage_numbers`. Stored in `save.json` v3, clamped on read and write
(`codemaps/data.md`). `SettingsPanel._ready()` calls `apply()` at startup so
saved `volume_master` takes effect immediately on boot.

## Suites

`test_feel`, `test_synth`, `test_audio_events`, `test_ensemble`, plus hitstop
cases in `test_run`.
