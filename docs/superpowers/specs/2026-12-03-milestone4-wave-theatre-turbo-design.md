# Milestone 4: Wave Theatre, Data Courier & Turbo Mode — Design Spec

Date: 2026-12-03
Status: Approved (Roadmap Milestone 4 of 5)

## Goal & Constraints
Punctuate subnets with recognizable genre set-piece waves (closing rings, diagonal stampedes, and a fleeing Data Courier treasure enemy) plus an optional Turbo / Quick-Intrusion mode (3-minute subnets), keeping default mode (`turbo = false`) 100% deterministic and within `perf_milestone0` budgets.

## 1. EnemyTable — Data Courier (`data/enemy_table.gd`)
- Append `COURIER` to `enum Behaviour { CHASE, CHARGER, FLANKER, SUPPORT, AMBUSHER, RANGED, COURIER }`.
- Append row `15`: `EnemyType.new(&"data_courier", 15, Color(1.9, 1.55, 0.25), 45.0, 145.0, 1e18, 0.0, 10, Behaviour.COURIER)`.
  - Boss identity still resolves exclusively through `BOSS_IDS`, so appending row 15 does not shift any boss or miniboss indices.

## 2. Choreographed Wave Set-Pieces (`scripts/run/spawn_director.gd`, `scripts/run/run.gd`)
- Add `enum EventKind { NONE, RING, STAMPEDE, COURIER }` and deterministic timers/flags on `SpawnDirector` (all primitive `var`s registered in `STATE_FIELDS` `SH` under `"director"`):
  - `ring_done: bool` (fires once per subnet at `elapsed >= 65.0` standard / `40.0` turbo): spawns `20` `daemon` enemies in a `360 px` closing ring around a LIVE slot.
  - `stampede_done: bool` (fires once per subnet at `elapsed >= 155.0` standard / `95.0` turbo): spawns `16` `tracer`/`worm` enemies in a tight diagonal column sweeping across the arena toward a LIVE slot with a brief telegraph `FxKind.BEAM`.
  - `courier_done: bool` (fires once per subnet at `elapsed >= 110.0` standard / `65.0` turbo): spawns 1 `data_courier` at `SPAWN_RING` distance with `_ai_timer[i] = 25.0` (flee lifetime).
  - `step_events(dt: float, turbo: bool = false) -> PackedInt32Array` returns any `EventKind` values triggered this tick; `reset()` clears `ring_done`, `stampede_done`, `courier_done`.
- **Courier AI (`_courier` in `run.gd`):**
  - Flees directly away from `_nearest_live(pos)` using `terrain.slide` + `avoid`, counting down `_ai_timer[i]`.
  - When `_ai_timer[i] <= 0.0`, despawns cleanly (via `_relocate_enemy` + `enemies.despawn`) with no chest drop.
  - When killed by players before escaping: spawns a **Loot Chest** (`caches.spawn_chest(pos, subnet)`), grants `+150 * subnet` shared salvage, emits `feel.emit("courier_kill")`, gold `FxKind.BLAST`, and HUD alert `DATA COURIER INTERCEPTED`.
  - While a courier is alive, `ui.gd` `ObjectivePanel` shows `COURIER <dir> <dist>m` alongside the objective.
- **Audio (`Synth.EVENTS`):** `"courier_arrive"`, `"courier_kill"`, `"wave_alert"` (6 distinct `steps` variants each).

## 3. Quick / Turbo Intrusion Mode (`data/session_rules.gd`, `scripts/net/network_session.gd`, `scripts/meta/save_game.gd`, `scripts/meta/meta_screen.gd`)
- **`SessionRules`**:
  - `const TURBO_SUBNET_SECONDS := 180.0`
  - `const TURBO_RATE_MULT := 1.35`
  - `const TURBO_XP_BONUS := 8` (adds `+8/20` = `+40%` exact integer twentieths XP per pickup)
  - `const TURBO_MINIBOSS_TIMES := [45.0, 90.0, 130.0, 160.0]`
- **`NetworkSession`**:
  - Descriptor carries `turbo: bool` (default `false` in `validate_descriptor` when omitted for full backwards compatibility).
  - `solo_descriptor(..., turbo := false)` and `lobby_descriptor(..., turbo := false)` freeze `turbo` across all peers.
- **`SaveGame` & `meta_screen.gd`**:
  - Add `"turbo": 0.0` (`0..1`) to `prefs` + `PREF_RANGES`.
  - Add a Turbo toggle button on the Hub and Multiplayer lobby (frozen while connected as client, host controls for lobby).
- **`run.gd` & `SpawnDirector`**:
  - Read `turbo` from `_session.descriptor`. When `true`, subnet duration is `180.0 s`, wave rate multiplies by `1.35`, miniboss times use `TURBO_MINIBOSS_TIMES`, and `_gain_xp` adds `TURBO_XP_BONUS` twentieths.
