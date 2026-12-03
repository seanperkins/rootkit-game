# Milestone 3: Crits, Status Synergies, Chests, Data Caches & Merged Shards — Design Spec

Date: 2026-12-03
Status: Approved (Roadmap Milestone 3 of 5)

## Goal & Constraints
Add explosive power spikes, mid-subnet recovery/exploration, and shard vacuum satisfaction while preserving 60 Hz lockstep determinism, pure layers, `STATE_FIELDS` completeness, and `perf_milestone0` budgets.

- Bump `SessionRules.PROTOCOL := 10`, `SessionRules.SNAPSHOT_VERSION := 7` when Milestone 3 integrates into `run.gd`.
- Pure `scripts/run/caches.gd` (`class_name ArenaCaches extends RefCounted`) touches no scene tree or engine singletons beyond `RefCounted`/`RandomNumberGenerator`.
- All new simulation state is registered in `STATE_FIELDS` (`SH`) and validated transactionally on `restore_state()`.

## 1. Critical Hits & Status Synergies
- **`PlayerStats.BASE`**: add `&"crit_chance": 0.08`, `&"crit_mult": 1.75`.
- **`SaveGame` & `meta_screen.gd`**:
  - Add 10th shop buff `"branch_predict"` (`BUFF_MAX = 10`, pricing `60 + 30 * rank`), `SHEET_EFFECT[&"branch_predict"] = {&"crit_chance": 0.025}` (up to +25% → 33% total crit chance).
  - Add `["branch_predict", "Branch Predict", "+2.5% crit chance"]` to `meta_screen.BUFFS`.
- **Crit rolls in `run._hit()`**:
  - When `damage > 0` and target is not shielded Sentinel, roll `_sim_rng.randf() < _sheet[owner_slot][&"crit_chance"]`:
    - Multiply damage by `_sheet[owner_slot][&"crit_mult"]`.
    - Presentation: emit bold gold damage number `"%d!" % roundi(dmg)` and literal `feel.emit("crit_hit")`.
- **Cross-exploit status combos**:
  - **Exposed Corruption (`CORRUPT_DMG_BONUS := 1.25`):** In `_hit()`, if `enemies.corruption[target] > 0.0`, multiply damage by `1.25`.
  - **Shatter on Slowed Kill (`SHATTER_RADIUS := 90.0`, `SHATTER_HP_FRAC := 0.35`):** When an enemy dies in `_steps78_drain` while `_slow_left[i] > 0.0`, queue `SHATTER_HP_FRAC * _spawn_hp[i]` damage onto nearby living enemies within `SHATTER_RADIUS` (skipping `_arriving`, `_submerged`, shielded Sentinel, and closed targets) via `HitQueue`, plus cyan `FxKind.BLAST` + literal `feel.emit("shatter")`.

## 2. Pure `ArenaCaches` Subsystem (`scripts/run/caches.gd`)
Manages three deterministic arena object pools per subnet (all flat primitive arrays, zero nodes):
1. **Destructible Data Caches (`MAX_CACHES := 12`):**
   - `enum DropKind { REPAIR, MAGNET, EMP, SALVAGE }`
   - Parallel arrays: `cache_pos: PackedVector2Array`, `cache_hp: PackedFloat32Array`, `cache_max_hp: PackedFloat32Array`, `cache_alive: PackedByteArray`, `cache_drop: PackedByteArray`, `cache_count: int`.
   - `populate(count: int, base_hp: float, placer: Callable, rng: RandomNumberGenerator)` spawns `count` caches (default `10`) on open terrain with deterministic drop kinds (weighted: 30% Repair, 25% Magnet, 25% EMP, 20% Salvage).
   - `damage_cache(index: int, amount: float) -> bool`: reduces `cache_hp[index]`; when `<= 0`, marks dead, spawns a ground pickup of `cache_drop[index]` at `cache_pos[index]`, returns `true`.
   - `damage_in_radius(center: Vector2, radius: float, amount: float) -> PackedInt32Array`: damages all live caches overlapping `radius + CACHE_RADIUS (18.0)`, returning indices broken this call.
2. **Ground Pickups (`MAX_PICKUPS := 24`):**
   - Parallel arrays: `pickup_pos: PackedVector2Array`, `pickup_kind: PackedByteArray`, `pickup_life: PackedFloat32Array`, `pickup_alive: PackedByteArray`, `pickup_count: int`.
   - `PICKUP_RADIUS := 28.0`, `PICKUP_LIFE := 45.0`.
   - `spawn_pickup(pos: Vector2, kind: int) -> int`, `step_pickups(dt: float)` ages life and expires dead pickups, `collect_near(player_pos: Vector2, pickup_radius: float) -> PackedInt32Array` returns collected drop kinds and marks them dead.
   - Pickup effects in `run.gd`:
     - `REPAIR`: heals collector and LIVE teammates within `260 px` by `25%` max HP via `_heal_player()`, emits `feel.emit("pickup_repair")`.
     - `MAGNET`: sets `_magnet_active_slot = slot` / `_magnet_timer = 3.0` (`SH` in `STATE_FIELDS`) pulling ALL live XP shards across the entire arena toward that LIVE slot at `620 px/s`, emits `feel.emit("pickup_magnet")`.
     - `EMP`: deals `40.0 * subnet` damage to all enemies within `320 px` via `HitQueue`, clears all enemy `hostiles` within `320 px`, emits cyan `FxKind.PULSE` + `feel.emit("pickup_emp")`.
     - `SALVAGE`: adds `+60 * subnet` to shared `salvage`, emits `feel.emit("pickup")`.
3. **Miniboss / Courier Loot Chests (`MAX_CHESTS := 8`):**
   - Parallel arrays: `chest_pos: PackedVector2Array`, `chest_subnet: PackedInt32Array`, `chest_alive: PackedByteArray`, `chest_count: int`.
   - `CHEST_RADIUS := 32.0`.
   - `spawn_chest(pos: Vector2, subnet: int) -> int`, `collect_chest_near(player_pos: Vector2) -> int` (returns chest subnet tier or `0`).
   - Collecting a chest in `run.gd`:
     - Grants `+100 * chest_subnet` shared salvage.
     - For every LIVE slot: if any exploit row is fusion-ready (`can_fuse`), queues `OfferKind.FUSION`; otherwise grants **1 instant deterministic rank-up** to a random non-maxed equipped module (from `_card_rng[s]`), recompiles, and falls back to `+50` salvage if all equipped modules are maxed.
     - Emits deterministic hitstop (`HITSTOP_TICKS`), gold `FxKind.BLAST`, `feel.emit("chest_open")`, `feel.add_trauma(0.45)`, and HUD alert signal `chest_opened(summary: String)`.

## 3. XP Shard Tiering & Merging (`scripts/run/run.gd`)
- Reuse `shards.integrity[i]` as exact integer XP value (`1.0`, `5.0`, or `25.0`) and `shards.type_index[i]` as visual tier (`0` = standard green 1 XP, `1` = cyan 5 XP block, `2` = gold 25 XP block).
- In `_step2_integrate` every `30` ticks (when `shards.count > 160`): run deterministic `_merge_shards()`:
  - Scan Tier-0 shards (`type_index == 0`); when 5+ Tier-0 shards fall within `64 px` of an anchor Tier-0 shard, despawn the other 4 (swap-remove) and promote the anchor to Tier-1 (`type_index = 1`, `integrity = 5.0`, `radius = 8.0`).
  - Similarly merge 5+ Tier-1 shards within `80 px` into Tier-2 (`type_index = 2`, `integrity = 25.0`, `radius = 10.0`).
- On shard pickup in `_step6_detect`: call `_gain_xp(maxi(1, roundi(shards.integrity[i])), s)`.

## 4. Audio & Rendering
- Add `Synth.EVENTS`: `"crit_hit"`, `"shatter"`, `"cache_break"`, `"pickup_repair"`, `"pickup_magnet"`, `"pickup_emp"`, `"chest_open"` (6 distinct `steps` variants each).
- Draw live caches (cracked neon server boxes with HP bar), ground pickups (distinct pulsing icons per `DropKind`), and gold Loot Chests procedurally in `run._draw()`; tint Tier-1/Tier-2 shards in `_update_renderers()`.

## 5. Verification
- New pure suite `tests/test_caches.gd` (registered in `tools/run_tests.sh`): tests `ArenaCaches` cache damage/break, pickup spawning/aging/collection, chest spawning/collection, and snapshot serialization.
- New integration suite `tests/test_crits_loot.gd` (registered in `tools/run_tests.sh`): tests crits, `branch_predict` shop buff, exposed-corruption `+25%`, slowed-kill shatter, cache breaking + all 4 pickup effects, miniboss chest drop + jackpot opening, shard merging (`5 × 1 -> 5`, `5 × 5 -> 25`), manifest classification, and hostile snapshot rejection.
