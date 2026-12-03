# Milestone 2: Active Dash & Program Identities — Design Spec

Date: 2026-12-03
Status: Approved (Roadmap Milestone 2 of 5)

## Goal & Constraints
Give every player one deterministic, high-agency active skill button (`skill`) and distinct Program passives across all four Programs (`operator`, `ghost`, `bulwark`, `virus`), synced identically over lockstep co-op with zero external assets and full manifest/snapshot validation.

- Bump `SessionRules.PROTOCOL := 9` and `SessionRules.SNAPSHOT_VERSION := 6`.
- Pure layers (`ProgramTable`, `Lockstep`, `Protocol`, `Synth`) remain scene-tree-free.
- All new simulation state in `run.gd` is registered in `STATE_FIELDS` (`SH`) and validated on `restore_state()`.
- `tests/test_facing.gd` `_fx.append` pin and `tests/test_audio_events.gd` literal `feel.emit` scan stay green.

## 1. Lockstep Input Flags (`project.godot`, `Lockstep`, `Protocol`, `Transport`)
- **`project.godot`**: Add `[input]` action `skill` bound to Space (`32`), Shift (`4194325`), `E` (`69`), and Gamepad LB (`9`) / RB (`10`) / X (`2`).
- **`Lockstep`**:
  - `const FLAG_SKILL := 1`
  - `var _flags: PackedByteArray` sized `RING * MAX_PLAYERS`.
  - `submit(slot, tick, move, card, target, offer, aim := Vector2.ZERO, flags: int = 0) -> bool` stores `flags & 0xFF`.
  - `take(..., out_aims := PackedVector2Array(), out_flags := PackedByteArray()) -> bool` writes `_flags[idx]` when `out_flags.size() >= MAX_PLAYERS` (0 when missing).
  - `prime` / `prime_slot` zero `_flags[idx]`.
  - `snapshot_window(after)` includes `"flags": PackedByteArray`; `merge_window(raw, after)` validates `TYPE_PACKED_BYTE_ARRAY` and matching length `n`, restoring `_flags[idx]`.
- **`Protocol`**:
  - `INPUT_BODY := 29` (28 + 1 byte `u8 flags`), `RELAY_RECORD := 34` (33 + 1 byte).
  - `encode_input(..., aim := Vector2.ZERO, flags: int = 0)`, `_put_record(..., flags: int = 0)` appends `b.put_u8(flags & 0xFF)`, `_get_record` returns `"flags": b.get_u8()`.
  - `encode_relay` reads optional 8th element `int(r[7]) if r.size() > 7 else 0`; `decode_relay` appends `rec["flags"]` as 8th element.
- **`Transport`**:
  - `send_input(slot, tick, move, card, target, offer, aim := Vector2.ZERO, flags: int = 0)` stages and sends `flags`.
  - `_handle` INPUT / RELAY and `_held` boundary replay pass `flags` verbatim into `lockstep.submit`.

## 2. Program Active Skills & Passives (`data/program_table.gd`, `scripts/run/run.gd`)

| Program | Active Skill | Cooldown | Effect | Passive |
|---|---|---|---|---|
| `operator` | `OVERCLOCK` | `8.0 s` | `2.5 s` active surge: all exploits tick cooldowns at `1.6×` rate (`_fire_acc += dt * 1.6`, `_fire_cd -= dt * 1.6`) + cyan `FxKind.RIPPLE` | `+1` free Reroll on run start (stacks with `draft_control`) and `+0.10` `xp_gain` |
| `ghost` | `PHASE BLINK` | `4.5 s` | `0.22 s` dash at `3.2×` move speed along movement/facing (`_skill_dir[s]`), sets `player_iframe[s] = maxf(player_iframe[s], 0.28)` + `FxKind.DASH` | `+20%` weapon damage (`×1.20` in `_hit`) while moving (`player_vel[s].length_squared() >= (eff_speed * 0.65)^2`) |
| `bulwark` | `KINETIC SLAM` | `7.0 s` | Instant `180 px` radial shockwave dealing `28.0 * subnet` damage + `520.0` knockback to nearby enemies, grants `24.0` shield (stacking up to `max(shield, 24)` or `+24` capped at `eff_integrity`), `FxKind.PULSE` | While `player_shield[s] > 0`, taking a hit reflects `18.0 * subnet` damage to attacking enemies within `140 px` (through `HitQueue`) |
| `virus` | `CORRUPT PULSE` | `7.5 s` | Instant `220 px` wave applying `18.0 * threshold_mult` corruption to nearby enemies (through `HitQueue`), extends every live botnet unit's `_botnet_life` by `+3.0 s`, `FxKind.RIPPLE` | `+4` shared botnet cap + passive `2.5/s` corruption aura within `110 px` (applied every `0.5 s` tick interval via `HitQueue`) |

### Simulation State & Determinism (`scripts/run/run.gd`)
- `var _skill_cd: PackedFloat32Array` (`MAX_PLAYERS`, `SH`, validated finite `>= 0.0` and `<= 30.0`)
- `var _skill_active: PackedFloat32Array` (`MAX_PLAYERS`, `SH`, validated finite `>= 0.0` and `<= 10.0`)
- `var _skill_dir: PackedVector2Array` (`MAX_PLAYERS`, `SH`, validated finite unit/zero vector)
- `var _virus_aura_acc: PackedFloat32Array` (`MAX_PLAYERS`, `SH`, validated finite `0.0 <= v <= 1.0`)
- `var skill_override: bool = false` (`NOT_IN_MANIFEST` — headless test seam beside `input_override`/`aim_override`)
- `var _skill_pressed_local: bool = false` (`NOT_IN_MANIFEST` — latched from `Input.is_action_just_pressed("skill")` or `Input.is_action_pressed("skill")` in `_poll_local_input`, cleared on submit)
- `var _rec_flags: PackedByteArray` (`MAX_PLAYERS`, `NOT_IN_MANIFEST` — per-tick take scratch)
- `var _flags: PackedByteArray` (`MAX_PLAYERS`, `SH` — applied flags for the current tick, validated `0..1`, cleared on `_park`/`_return`)
- Reset `_skill_cd`, `_skill_active`, `_skill_dir`, `_virus_aura_acc` on `_allocate_slots`, `_advance_subnet` (cooldowns reset to `0.0` on new subnet), `_park`, and `_return`.
- **Execution order:** In `_step2_integrate(dt)`:
  - Decrement `_skill_cd[s]` and `_skill_active[s]` by `dt`.
  - If `(_flags[s] & Lockstep.FLAG_SKILL) != 0` and `_skill_cd[s] <= 0.0`: trigger `_activate_skill(s)`.
  - While Ghost `_skill_active[s] > 0.0`: move at `_skill_dir[s] * eff_speed * 3.2` (colliding cleanly via `terrain.slide` and `_leash`), overriding normal move speed.
  - Virus passive aura ticks every `0.5 s` during `FIGHTING`, queuing `1.25` corruption to enemies within `110 px` (skipping `_arriving`/`_submerged`/shielded Sentinel).
  - Operator passive `+1` free reroll applied in `_derive_roster` after `offers.init_slot_charges`; `+0.10` `xp_gain` applied in `ProgramTable.apply_sheet`.
- Public UI helpers on `run.gd`:
  - `skill_cd_remaining(slot: int) -> float`
  - `skill_cd_max(slot: int) -> float`
  - `skill_is_active(slot: int) -> bool`
  - `skill_name(slot: int) -> String`

## 3. Audio & HUD (`scripts/audio/synth.gd`, `scripts/run/ui.gd`)
- Add 4 `Synth.EVENTS` entries (`skill_operator`, `skill_ghost`, `skill_bulwark`, `skill_virus`) with 6 distinct `steps` variants each; emit via literal `feel.emit("skill_...")` calls in `_activate_skill(s)`.
- Add compact `Skill` indicator line + cooldown readout in `ui.gd` `Status` panel (e.g., `[SHIFT/SPACE] OVERCLOCK: READY` or `4.2s` or `ACTIVE`), dirty-checked in `_refresh()` so zero extra redraws occur when unchanged.
- Update `tests/test_facing.gd` `_fx.append` pin for the new skill VFX emit sites (`RIPPLE` +2, `DASH` +1, `PULSE` +1).

## 4. Verification
- New suite `tests/test_program_skills.gd` (registered in `tools/run_tests.sh`): tests all 4 active skills, all 4 passives, lockstep `FLAG_SKILL` sync across 2 peers (`MultiplayerHarness`), snapshot round-trip + hostile skill-state rejection, and HUD `Skill` readout.
- Run `test_program_skills`, `test_lockstep`, `test_transport_loopback`, `test_manifest`, `test_snapshot_hostile`, `test_synth`, `test_audio_events`, `test_facing`, `test_hud`, `test_determinism_rules`, `test_meta_derivation`, `test_meta_layout`, `perf_milestone0`.
