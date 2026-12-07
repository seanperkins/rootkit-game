> Generated: 2026-12-07 | Token-lean format for LLM context

# Combat, terrain and the run loop

## Core spatial & combat primitives

| Class | Contract / hot path |
|---|---|
| `Grid` (`scripts/core/grid.gd`) | Counting-sort grid over the party window (`GRID_WINDOW 3200` solo → `MAX_WINDOW 7200`). The run indexes **enemies only** via `rebuild_enemies(pos, n, skip)`; early-out `query_first_enemy(p, r, exclude)`, `has_enemy_in_radius`, in-walk `separation_push`. `query_radius_into` returns 0 for a mask without `M_ENEMY` in that mode. General `rebuild(pos_arrays, …)` remains |
| `FlowField` (`scripts/core/flow_field.gd`) | Boss/miniboss pathing (`RADIUS 24`, `SIDE 49`), 4-way BFS with a packed `(ly<<8)\|lx` queue and separate non-voided/voided loops. ≤1 LIVE slot rebuild/tick, only when `boss_present()` |
| `Population` (`scripts/combat/population.gd`) | Flat packed arrays. `despawn(i)` swap-removes the tail; parallel per-enemy arrays reset in `_spawn_enemy_state` and move via `_relocate_enemy(i, last)` at every despawn site (`test_arrivals`) |
| `HitQueue` (`scripts/combat/hit_queue.gd`) | Single adjudication per tick (`OPEN → MARKED → CLOSED`, flip beats death). `drain_pass` adjudicates sparse marked/execute id lists; `resolved_ids[0..resolved_count)` is sorted ascending so death/flip RNG order matches a full scan. Rejects negative and non-ALIVE targets. `append_unowned_damage_batch` for botnet auras. Bosses/minibosses are execute-immune |

`ON_HIT`, `ON_KILL`, `ON_DAMAGE_TAKEN` fire from distinct loops. Hit SFX are deduplicated per
pass by weight class.

### Allocation-free hot paths in `run.gd`

- `_step2_integrate`: inlined CHASE (non-boss, non-miniboss) steering over flat `_enemy_speed` / `_enemy_behaviour` caches; other behaviours go through `_behave`.
- `_merge_shards` (every 30 ticks when `shards.count > SHARD_MERGE_THRESHOLD` 160): preallocated flat spatial hash (`MERGE_HASH_SIZE 4096`); 5 Tier-0 (1 XP) → Tier-1 (5 XP), 5 Tier-1 → Tier-2 (25 XP).
- Shard pull and pickup: AABB-culled direct scans, not grid queries.
- `_update_renderers`: static shards are dirty-tracked (`_shard_mm_pos/_tier/_count`).

### Grid ordering rule (INV-01)

`grid` is pure intra-tick derived state: nothing in `_step2_integrate` may query it. Bulwark/Virus
skill AoE, Virus aura, mine proximity, homing re-acquire and the shard pull run in
`_step3b_post_grid`, so a restored snapshot cannot read stale indices.

## `OfferManager` (`scripts/run/offer_manager.gd`, pure)

Per-slot offer state (`seq`, `open`, `queue`, `round_open`, `rerolls_left`, `banishes_left`, `banished`; `STATE_FIELDS["offers"]`).
- **Rarities:** `STANDARD` (+1 rank, 77%), `RARE` (+2 "OVERCLOCKED", 18%), `EPIC` (+3 "ZERO-DAY", 5%); `SALVAGE_CODE` is `STANDARD`. Overflow past `max_rank` pays `OVERFLOW_SALVAGE` (+20) per rank.
- **Reroll/Banish:** charges from `starting_rerolls` / `starting_banishes(draft_rank)` (Operator +1 reroll). Paid rerolls cost `REROLL_COSTS [15,30,45]` from unbanked `run.spendable_salvage()`. Banish replaces the card in place and bumps `seq`.
- **Rounds:** `_open_round` enrolls all LIVE slots (`FUSION` if ready else `LEVEL`); declining a round `FUSION` converts to `LEVEL`. `_promote_next` revalidates queued offers.

## `ArenaCaches` (`scripts/run/caches.gd`, pure)

Serialized as `@caches`, validated by `ArenaCaches.validate_state`.

| Pool | Behaviour |
|---|---|
| Data caches (`MAX_CACHES 12`, radius 18) | 10 per subnet (6 at Sec 5); drops REPAIR 30 / MAGNET 25 / EMP 25 / SALVAGE 20 |
| Pickups (`MAX_PICKUPS 24`, 45 s) | `REPAIR` 25% HP within 260 px · `MAGNET` 3 s pulls all shards at 620 px/s (cleared if holder dies/parks) · `EMP` `40×subnet` AoE + clears hostiles in 320 px · `SALVAGE` `+60×subnet` |
| Chests (`MAX_CHESTS 8`) | From minibosses and couriers: `+100×subnet`, each LIVE slot gets a queued fusion or a random rank-up (+50 salvage fallback); hitstop, gold blast, `chest_opened` |

## `Terrain` & `SpawnDirector`

- **Terrain** (`scripts/run/terrain.gd`): only the active subnet (`subnet_number 1..3`, `VariantLayout {NORMAL, HOT, COMPACT}`; HOT adds 12 5×5 panels, COMPACT ~40% less open ground), 4 entry pads, east archive, Sentinel `spire_points`, `teleporter_pos()`.
  - Fast paths: gate-block bounding box (`_has_blocks`) inside `is_solid`/`slide`/`avoid`; scanline `_reach`; `_place_spires` reuses `_fill_unreachable`'s flood; `build_distance_field` reverses BFS order into the collapse order.
- **SpawnDirector** (`scripts/run/spawn_director.gd`): `SUBNET_SECONDS 300` (Turbo 180), `HP_PER_SUBNET 1.55`, `HP_OVER_SUBNET 0.45`, `HP_ROWS 1.15`, `MINIBOSS_TIMES [80,145,200,240]`.
- **Wave theatre** (`step_events(turbo)`, flags hashed), standard/Turbo seconds: `ring_done` 65/40 (20-enemy 360 px closing ring) · `courier_done` 110/65 (`data_courier`) · `stampede_done` 155/95 (16-enemy diagonal column + beam telegraph).

## `run.gd` — skills, status, bosses, progression

| Program skill (cooldown) | Effect | Passive |
|---|---|---|
| `operator` OVERCLOCK (8 s) | 2.5 s 1.6× cadence | +1 reroll, +10% XP |
| `ghost` PHASE BLINK (4.5 s) | 0.22 s 3.2× dash + i-frames | +20% damage while moving (≥65% speed) |
| `bulwark` KINETIC SLAM (7 s) | 180 px `28×subnet` + 520 knockback + 24 shield | shielded hits reflect `18×subnet` in 140 px |
| `virus` CORRUPT PULSE (7.5 s) | 220 px corruption + 3 s botnet life | +4 botnet cap, 110 px 2.5/s corruption aura |

- `_hit()`: shielded-Sentinel guard, Exposed Corruption 1.25×, deterministic crits, presentation-only `_exploit_dmg` (`exploit_report(slot)`).
- `_on_death()`: slowed-kill **Shatter** (90 px, `0.35×_spawn_hp`), courier/miniboss chests.
- Behaviours: `CHASE, CHARGER, FLANKER, SUPPORT, AMBUSHER, RANGED, COURIER`.
  - Charger: windup 0.7 s, dash 0.85 s at ×3.6, recover 0.8 s.
  - Courier: flees nearest LIVE, escapes at 25 s; a kill drops a chest + `150×subnet` salvage.
- Bosses (`EnemyTable.BOSS_IDS`): `sentinel_array` (4 capture spires), `worm_exe_segment` (head + regenerating segments), `root_cause` (3 phases → WIN).
- XP in integer twentieths (`XP_SCALE 20`, `_xp_rem`); `_bank_slot` uses a monotonic watermark × `security_salvage_mult`.

### Cleanup rules pinned by `tests/test_invariants.gd`

- Void collapse of a worm head also retires its segments and erases trail/cursor.
- `_spawn_enemy_state` resets `_worm_seg`.
- Orbiters with an invalid or non-LIVE owner expire.
- Relay pulse skips DEAD enemies and shielded bosses.
- A DEAD returnee is lockstep-primed so a subnet reboot cannot stall.

### Telegraphs and player cues (presentation only; drawing detail in `ui.md`)

Charger windup lane (length = real dash reach), `kernel_panic` growing ring, frost tint on slowed
(shatter-eligible) enemies, spire/ops progress arcs, teammate skill rings. `_damage_player(slot,
amount, from)` takes the source only to draw the local hit-direction arc.

## Test Bench (`scripts/run/sandbox_controller.gd`)

`run.enter_sandbox()` is the only entry and refuses non-SOLO sessions. The controller writes sim
state directly from UI callbacks (no input records) and is not in the snapshot/hash.

| Off in sandbox | Provided |
|---|---|
| wave spawn, blocks, re-approach, XP/levels, chests, banking, fusion/win records | `spawn_dummies` (single or 12-cluster, `DUMMY_HP 100000`, harmless contact), `rolling_dps` (`DPS_WINDOW_TICKS 300`), `spawn_test_wave` (no bosses), `clear_arena`, `set_slot_module`, `apply_fusion`, `switch_program` |

Build edits keep ≥1 auto-firing row.
