# Milestone 5: Post-Run DPS Breakdown, Fusion Codex & Security Levels — Design Spec

Date: 2026-12-03
Status: Approved (Roadmap Milestone 5 of 5)

## Goal & Constraints
Deliver high-retention "one more run" replayability through per-exploit end-of-run telemetry, a persistent `X/20` Fusion Codex, and post-win Security Levels (Ascension 1–5) — keeping default Security Level 0 identical for all existing tests and perf pins.

## 1. Per-Exploit End-of-Run Telemetry (`scripts/run/run.gd`, `scripts/run/ui.gd`)
- Add presentation-only per-slot, per-exploit telemetry arrays on `run.gd` (classified in `NOT_IN_MANIFEST` as `"presentation-only end-screen telemetry"` — zero snapshot/hash cost):
  - `var _exploit_dmg: PackedFloat32Array` (`MAX_PLAYERS * Loadout.MAX_EXPLOITS`)
  - `var _exploit_kills: PackedInt32Array` (`MAX_PLAYERS * Loadout.MAX_EXPLOITS`)
  - `var _exploit_flips: PackedInt32Array` (`MAX_PLAYERS * Loadout.MAX_EXPLOITS`)
- Update `_exploit_dmg[gid]` in `_hit()` (applied damage) and `_exploit_kills[gid]` / `_exploit_flips[gid]` in `_steps78_drain()` from `killer_exploit` / `flipper_exploit`.
- Expose `exploit_report(slot: int) -> Array` returning one dict per non-empty exploit row: `{name, rank, damage, dps, kills, flips}`.
- Render a clean terminal breakdown table + proportional ASCII bar (`████░░`) per exploit row on `ui.gd`'s `_on_end()` screen (showing total damage, DPS over run duration, kills, flips).

## 2. Persistent Fusion Codex (`scripts/meta/save_game.gd`, `scripts/meta/meta_screen.gd`, `scripts/run/run.gd`)
- **`SaveGame`**:
  - Add `"discovered_fusions": []` to `_default()`.
  - `_sanitise()` validates `discovered_fusions` as an Array of unique Strings matching `RecipeTable.by_fused_id()` (hostile/unknown/non-string entries dropped).
  - Add `SaveGame.record_fusion(fused_id: StringName) -> bool` (appends `String(fused_id)` if valid & new, saves state, returns `true` when newly discovered) and `SaveGame.discovered_fusions() -> Array`.
- **`run.gd`**:
  - On `lo.fuse(ex_i, rec.fused)` when `slot == local_slot`: call `SaveGame.record_fusion(rec.fused.id)` so every fusion compiled by the local player permanently unlocks in the Codex.
- **`meta_screen.gd`**:
  - Add a **`CODEX (X/20)`** button on the Hub/Upgrades view opening a scrollable Fusion Codex panel:
    - Discovered fusions display fused name, exact 3-module recipe (`vector + trigger + payload`), and key stats.
    - Undiscovered fusions display `??? [LOCKED]` with vector hint so players have concrete discovery goals.

## 3. Security Levels / Ascension 1–5 (`data/session_rules.gd`, `scripts/net/network_session.gd`, `scripts/meta/save_game.gd`, `scripts/meta/meta_screen.gd`, `scripts/run/run.gd`)
- **`SessionRules`**:
  - `const MAX_SECURITY := 5`
  - Pure multiplier helpers (all return `1.0` / baseline at level `0`):
    - `security_hp_mult(lvl: int) -> float`: `[1.0, 1.15, 1.15, 1.25, 1.25, 1.35]`
    - `security_rate_mult(lvl: int) -> float`: `[1.0, 1.0, 1.15, 1.15, 1.20, 1.30]`
    - `security_speed_mult(lvl: int) -> float`: `[1.0, 1.0, 1.06, 1.06, 1.10, 1.14]`
    - `security_boss_hp_mult(lvl: int) -> float`: `[1.0, 1.0, 1.0, 1.25, 1.25, 1.40]`
    - `security_dmg_mult(lvl: int) -> float`: `[1.0, 1.0, 1.0, 1.0, 1.20, 1.30]`
    - `security_salvage_mult(lvl: int) -> float`: `[1.0, 1.20, 1.40, 1.60, 1.85, 2.25]`
    - `security_collapse_seconds(lvl: int) -> float`: `60.0 if lvl >= 4 else 75.0`
    - `security_miniboss_advance(lvl: int) -> float`: `10.0 if lvl >= 3 else 0.0`
    - `security_cache_count(lvl: int) -> int`: `6 if lvl >= 5 else 10`
- **`SaveGame`**:
  - Add `"max_security": 0` (sanitized integer `0..SessionRules.MAX_SECURITY`) and pref `"security_level": 0.0` (`0..5` in `PREF_RANGES`).
  - Add `SaveGame.record_win_security(played_level: int) -> int`: if `played_level >= max_security` and `max_security < SessionRules.MAX_SECURITY`, increments `max_security`, saves, and returns new `max_security`.
- **`NetworkSession`**:
  - Descriptor carries `security_level: int` (`0..MAX_SECURITY`, default `0` when omitted).
- **`run.gd` & `ui.gd`**:
  - Read `security_level` from `_session.descriptor`; apply all multipliers deterministically across HP, wave rate, speed, boss HP, contact/hostile damage, collapse timer, miniboss advance, cache count, and banked salvage (`roundi(ds * security_salvage_mult(security_level))`).
  - On terminal `WIN`: call `SaveGame.record_win_security(security_level)` for local slot.
  - Display `SEC <N>` (and `TURBO` when enabled) in `ui.gd` `ObjectivePanel` and `_on_end()`.
- **`meta_screen.gd`**:
  - Add Security Level selector (`SEC 0` .. `SEC <max_security>`) on Hub and Multiplayer lobby (clamped to `0..max_security`).
