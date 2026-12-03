> Generated: 2026-12-03 | Token-lean format for LLM context

# Combat, terrain and the run loop

## Core spatial & combat primitives

- **`FlowField` (`scripts/core/flow_field.gd`):** Boss/miniboss pathing (`RADIUS 24`, `SIDE 49`, 4-way preallocated-queue BFS over `terrain.solid`/`voided`, 8-way read). Rebuilds at most 1 LIVE slot/tick round-robin on cell crossing when `boss_present()`.
- **`Grid` (`scripts/core/grid.gd`):** Uniform spatial grid over party bounding box (`GRID_WINDOW 3200` solo, up to `MAX_WINDOW 7200`). O(N) counting sort with Pass-1 `_item_cell` cache; `query_radius_into` filters by mask during walk.
- **`Population` (`scripts/combat/population.gd`):** Flat packed arrays (`pos vel force integrity corruption type_index radius generation state`). `despawn(i)` swap-removes tail into `i`; parallel per-enemy arrays must reset in `_spawn_enemy_state` and relocate in `_relocate_enemy(i, last)` at every despawn site (`_step9_recycle`, `_step2d_collapse`; verified by `test_arrivals`). `_hostile_life` relocates on `hostiles.despawn`.
- **`HitQueue` (`scripts/combat/hit_queue.gd`):** Single-adjudication per tick (`OPEN -> MARKED -> CLOSED`, flip beats death). `drain_pass(pop, thresholds, max_hp, execute, immune_type)` supports `execute_below` with miniboss & `EnemyTable.BOSS_IDS` immunity. `ON_HIT`, `ON_KILL`, `ON_DAMAGE_TAKEN` fire from distinct loops.

## `OfferManager` (`scripts/run/offer_manager.gd`, PURE `RefCounted`)

Owns all per-slot offer state (`seq`, `open`, `queue`, `round_open`, `rerolls_left`, `banishes_left`, `banished`, registered in `STATE_FIELDS` under `"offers"`).
- **Rarities:** `STANDARD (0, +1 rank, 77%)`, `RARE (1, +2 ranks "OVERCLOCKED", 18%)`, `EPIC (2, +3 ranks "ZERO-DAY", 5%)`; `SALVAGE_CODE (-1)` is always `STANDARD`. Overflow past `max_rank` pays `OVERFLOW_SALVAGE (+20)` per excess rank.
- **Reroll & Banish:** Starting charges `starting_rerolls(draft_rank)` (odd ranks +1, 2..7; Operator +1) and `starting_banishes(draft_rank)` (even ranks +1, 2..7). Free rerolls spend `rerolls_left` without escalating `paid_rerolls`; paid rerolls cost `REROLL_COSTS = [15, 30, 45]` from **unbanked** `run.spendable_salvage()` (`maxi(0, salvage - max_banked_watermark)`). Banish accepts any valid regular or held fused code via `is_banishable_code()`, excludes it from future pools, bumps `seq`, and replaces that slot in-place.
- **Level-up rounds & promotion:** `_open_round` enrolls all LIVE slots (`in_round = true`; `FUSION` if fusion-ready else `LEVEL`) before `_settle_offers()`. Declining a level-round `FUSION` (`in_round == true`) converts in-place into `OfferKind.LEVEL` (keeping `in_round`, never locking out normal drafts). `_promote_next` revalidates stale queued `FUSION`/card offers using shared mode-aware `_eligible_pool` and allocates a fresh `seq` on open.

## `ArenaCaches` (`scripts/run/caches.gd`, PURE `RefCounted`)

Manages three deterministic per-subnet pools (serialized via `@caches` in `STATE_FIELDS`, validated by `ArenaCaches.validate_state`):
- **Destructible Data Caches (`MAX_CACHES 12`, `CACHE_RADIUS 18`):** `populate()` spawns 10 (6 at Sec 5) on open ground; weapons & projectiles damage them; breaking drops weighted pickups (`30% REPAIR`, `25% MAGNET`, `25% EMP`, `20% SALVAGE`).
- **Ground Pickups (`MAX_PICKUPS 24`, `PICKUP_LIFE 45 s`):**
  - `REPAIR`: heals collector + LIVE teammates within `260 px` by `25%` max HP.
  - `MAGNET`: sets `_magnet_slot` / `_magnet_timer = 3.0` (`SH`) pulling ALL arena shards at `620 px/s`.
  - `EMP`: `40 * subnet` AoE damage + clears enemy `hostiles` within `320 px`.
  - `SALVAGE`: `+60 * subnet` shared salvage.
- **Loot Chests (`MAX_CHESTS 8`, `CHEST_RADIUS 32`):** Dropped by minibosses and killed Data Couriers. Collecting awards `+100 * subnet` salvage, grants every LIVE slot either a queued `FUSION` (if ready) or 1 instant random rank-up (`+50` salvage fallback), triggers hitstop + gold blast + `chest_opened` signal.

## `Terrain` (`scripts/run/terrain.gd`) & `SpawnDirector` (`scripts/run/spawn_director.gd`)

- **Terrain:** Generates only the active subnet (`subnet_number 1..3`, `current == 0`, `VariantLayout { NORMAL, HOT, COMPACT }`, `GATE_RADIUS 72`, `INV_CELL = 1/32`). Reserves 4 entry pads (`validate_spawners`), east hidden archive (`room_rect`, `room_unlocked`), 4 Sentinel `spire_points`, and `teleporter_pos()`. `HOT` scatters 12 extra 5×5 panels; `COMPACT` shrinks open ground ~40%.
- **SpawnDirector:** `SUBNET_SECONDS 300` (Turbo `180`), `HP_PER_SUBNET 1.55`, `HP_OVER_SUBNET 0.45`, `HP_ROWS 1.15`, `MINIBOSS_TIMES [80, 145, 200, 240]` (Turbo `[45, 90, 130, 160]`).
- **Wave Theatre (`step_events(turbo)`):** `ring_done` (65/40 s: 20-enemy 360 px closing ring), `courier_done` (110/65 s: fleeing `data_courier` with 25 s timer), `stampede_done` (155/95 s: 16-enemy diagonal column + beam telegraph) — all 3 flags in `STATE_FIELDS`.

## `scripts/run/run.gd` — combat, active skills, bosses & progression

- **Active Program skills (`_skill_cd`, `_skill_active`, `_skill_dir`, `_virus_aura_acc`, `_flags` in `SH`):**
  - `operator` (`OVERCLOCK`, 8 s): `2.5 s` `1.6×` exploit cadence surge; passive `+1` free reroll & `+10%` XP.
  - `ghost` (`PHASE BLINK`, 4.5 s): `0.22 s` `3.2×` dash + `0.28 s` i-frames; passive `+20%` damage while moving (`>= 65%` speed).
  - `bulwark` (`KINETIC SLAM`, 7 s): `180 px` shockwave (`28 * subnet` dmg, `520` knockback) + `24` shield; passive reflects `18 * subnet` dmg within `140 px` when hit while shielded.
  - `virus` (`CORRUPT PULSE`, 7.5 s): `220 px` corruption wave + `+3 s` botnet life; passive `+4` shared botnet cap + `110 px` `2.5/s` corruption aura.
- **Crits, Status Combos & Merged Shards:**
  - `_hit()` applies shielded-Sentinel guard, **Exposed Corruption** (`1.25×` when target `corruption > 0`), deterministic **Crits** (`crit_chance` / `crit_mult`, gold `"<N>!"` numbers, `"crit_hit"`), and accumulates presentation-only `_exploit_dmg[gid]` (`exploit_report(slot)`).
  - `_on_death()` triggers **Slowed-Kill Shatter** (`90 px`, `0.35 * _spawn_hp` AoE + `"shatter"`), drops miniboss/courier chests, and tracks `_exploit_kills`/`_exploit_flips`.
  - `_merge_shards()` (every 30 ticks when `shards.count > 160`, O(N) spatial bucket): merges 5 Tier-0 (1 XP) → Tier-1 (5 XP cyan) and 5 Tier-1 → Tier-2 (25 XP gold).
- **Enemy AI & Themed Bosses:**
  - Behaviours: `CHASE`, `CHARGER` (windup 0.7 / dash 0.85 at ×3.6 / recover 0.8), `FLANKER`, `SUPPORT`, `AMBUSHER`, `RANGED`, `COURIER` (flees nearest LIVE, escapes at 25 s, kill drops chest + `150 * subnet` salvage).
  - Bosses (`EnemyTable.BOSS_IDS`): Subnet 1 `sentinel_array` (4 capture spires), Subnet 2 `worm_exe_segment` (head + regenerating body segments), Subnet 3 `root_cause` (3 phases → terminal `WIN`).
- **XP, Banking, Security Levels & Progression:**
  - Exact integer-twentieths XP (`XP_SCALE = 20`, `_xp_rem` in `0..19` `SH`, `+8/20` in Turbo) passing collecting slot `s`.
  - `_bank_slot()` clamps `ds = maxi(0, salvage - banked)` with monotonic watermark, multiplied by `SessionRules.security_salvage_mult(security_level)`. Local fusions call `SaveGame.record_fusion()`; terminal `WIN` calls `SaveGame.record_win_security(security_level)`.
  - Security Levels `0..5` scale HP, boss HP, wave rate, speed, damage, collapse timer, miniboss advance, cache count, and salvage.
