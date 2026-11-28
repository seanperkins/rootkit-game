> Generated: 2026-11-28 | Token-lean format for LLM context

# Combat, terrain and the run loop

## `scripts/core/flow_field.gd` — `FlowField` (boss pathing)

BFS flooded from one slot over a moving window (`RADIUS 24` cells / 1536 px, `SIDE 49`, `UNREACHED 1<<28`).
`run.gd` holds four (`_flow[slot]`), one per LIVE slot.

- **Bosses & minibosses only:** `_approach_dir(i, to_player)` reads the field for bosses/minibosses
  and returns straight line for grunts. Returns `Vector2.ZERO` when no gradient exists.
- **4-way flood, 8-way read (`dir_at`):** 4-way BFS avoids cutting wall corners `terrain.slide` refuses.
- **Perf:** Indexes `terrain.solid`/`voided` directly, uses a preallocated `_queue` (`SIDE * SIDE`)
  with unrolled 4-way neighbors, gates rebuild on `boss_present()`, and rebuilds at most ONE slot per
  tick round-robin on cell crossing (`needs_rebuild`). Covered by `tests/test_flow.gd`.

## `scripts/core/grid.gd` — `Grid`

Uniform spatial grid over the party's bounding box (`GRID_WINDOW 3200` solo, up to `MAX_WINDOW 7200`).
O(entities) counting sort into flat packed arrays with zero steady-state allocations; Pass 1 caches
each entity's cell index in `_item_cell` and hoists typed skip loops.

```gdscript
enum Pop { ENEMY, PROJECTILE, BOTNET, SHARD, PLAYER, MAX }
TAG_SHIFT = 28   INDEX_MASK = (1 << 28) - 1   M_ENEMY   M_SHARD   M_ALL(0x7FFFFFFF)
```

API: `_init(origin, max_size, cell_size, capacity)`, `set_window(rect)`, `live_cell_count()`,
`rebuild(pos_arrays, counts, ...)`, `query_radius_into(point, r, buf, mask=M_ALL)` (filters during
cell walk), `tag_of(t)`, `index_of(t)`. Entities outside the window are absent from the grid.

## `scripts/combat/population.gd` — `Population`

Packed-array entity store (`ALIVE=0 DEAD=1 FLIPPED=2`); no nodes, no physics.
Arrays: `pos vel force integrity corruption type_index radius generation state`, plus `capacity`, `count`.
- `spawn(p, v, hp, r, ti) -> int`: returns `-1` when full; zeroes `force` on slot reuse.
- `despawn(i)`: **swap-removes** tail into `i` to keep a dense prefix for `MultiMesh`.
- `integrate(dt)`: `vel += force*dt; pos += vel*dt`.

## `scripts/combat/hit_queue.gd` — `HitQueue`

`enum Kind { DAMAGE, CORRUPTION }`, `enum Outcome { NONE, DEAD, FLIPPED }`, `OPEN=0 MARKED=1 CLOSED=2`.
Sized `EVENT_BUDGET * MAX_PLAYERS`; `dropped` must remain 0. `drained_events` sums events drained
across passes this tick. Hit log (`hit_exploit`, `hit_target`, `hit_count`) feeds `ON_HIT`.

API: `begin_tick()`, `append(kind, exploit, target, gen, amount) -> bool`,
`drain_pass(pop, thresholds, max_hp=[], execute=[], immune_type=[]) -> int` (looped until 0).
- **Single adjudication:** An entity resolves once per tick at the end of its first marked pass, then
  `CLOSED` (later events dropped). Flip beats death. `execute_below` applies only when `max_hp` &
  `execute` are supplied and target type is not in `immune_type` (both minibosses and `EnemyTable.BOSS_IDS`
  are exempt via `_execute_immune_type`; `execute_best`/`execute_by` clear only when any execute is active).
- **Distinct trigger conditions:** `ON_HIT` (per hit landed on an open target), `ON_KILL` (adjudicated `DEAD`),
  `ON_DAMAGE_TAKEN` (player hit) are never conflated.

## `scripts/run/terrain.gd` — `Terrain`

Pure `RefCounted`. Runtime generates **only the current subnet** (`subnet_number` 1..3, `current == 0`,
`layout_id` from `VariantLayout { NORMAL, HOT, COMPACT }`); multi-arena constructor remains only for
isolated geometry fixtures. `solid` drives collision; `rects` drive rendering; zones store kind+1 and rect index.

| Constants | Values |
|---|---|
| `CELL` / `INV_CELL` / `TILE` / `MARGIN` | 32 / `1/32` / 96 / 384 |
| `DENSITY_BASE` / `DENSITY_PER_SUBNET` / `REACHABLE_FLOOR` | 0.03 / 0 / 0.70 |
| `WALL_MARGIN` / `PAD_CLEARANCE` / `SPAWN_SEPARATION` / `GATE_RADIUS` | 260 / 32 / 96 / 72 |
| `HAZARD_DPS` / `SLOW_FACTOR` / `CORRUPTION_PER_SEC` | 12 / 0.6 / 8 |
| `ZONE_FLIP_BUDGET` / `ZONE_RECHARGE` / `MAX_TEMP_ZONES` | 6 / 40 / 24 |
| `LOOK_AHEAD` / `AVOID_FORCE` / `OPEN_SEARCH_RINGS` | 46 / 90 / 8 |

Key features:
- **Layouts:** `NORMAL` standard arena; `HOT` (route 3) scatters 12 extra 5×5 panels (4 hazard/4 slow/4 corruption, 300 cells) across the interior; `COMPACT` (route 6) shrinks open ground ~40% with a service passage.
- **Hidden room:** East side chamber (`room_rect`, `room_link`) reserved at generation; `room_unlocked` clears the passage without shifting rect indices; participates in arena collapse once open.
- **Boss & transfer geometry:** `spire_points` (4 capture spires for Subnet 1 Sentinel Array), `teleporter_pos()` (validated pad inside arena), `spawner_pos(arena_index, slot)` (4 entry pads validated by `validate_spawners(radius)`).
- **Safe queries & perf:** `is_solid`/`cell_index` inline `INV_CELL`; `_reach`/`build_distance_field`/`route_from` use preallocated queues and unrolled neighbors; `_rebuild_rects_from_cells()` rebuilds rects uniformly; `spawn_is_safe(p, radius, arena_index=-1)` rejects rock, zones, gate blocks, void, and non-finite coords.

## `scripts/run/spawn_director.gd` — `SpawnDirector`

`SUBNET_SECONDS 300.0`, `CAMPAIGN_SUBNETS 3`, `HP_PER_SUBNET 1.55`, `HP_OVER_SUBNET 0.45`,
`HP_PER_EXTRA_PLAYER 0.50`, `HP_ROWS 1.15`. `MINIBOSS_TIMES = [80.0, 145.0, 200.0, 240.0]`,
`MINIBOSS_IDS = [fork_bomb, packet_filter, null_ptr, kernel_panic]`.
`due_minibosses(dt, first_advance=0.0)` advances the first miniboss by 25 s on route 5 (`EARLY INTERRUPT`).
`hp_mult(subnet, elapsed)` and `threshold_mult(subnet)` scale integrity/corruption; `party_hp_mult` and
`rate_mult` scale with immutable roster size. Seeded from session descriptor, never `randomize()`.

## `scripts/run/run.gd` — world simulation

Signals: `level_up_offered`, `fusion_offered`, `route_offered`, `offer_waiting`, `run_ended`, `stats_changed`.
`enum Phase { FIGHTING, CLEARED }`. Every per-player field is a `MAX_PLAYERS` array indexed by slot
(`SlotState { LIVE, DEAD, ABSENT }`); `resolved` is slot-strided (`GID_STRIDE = 5`).

- **Plurality census:** `_live_slots`, `_nearest_live`, `_party_bounds`, `_next_live_cycle`, `_leash`.
  DEAD/ABSENT slots are skipped everywhere (including event triggers and lifesteal via `_is_live`).
  `_heal_player(slot, amt)` centralizes healing and re-arms `_low_armed`. `view_slot` is presentation only.
- **Facing & weapons:** `player_facing[slot]` derives from applied `aims` (mouse hold 1.5 s or stick)
  else movement. `_emit_vector` dispatches `VectorKind`: `PACKET` targets nearest enemy in `VIEW_RANGE`
  (or facing); `HOMING` precomputes `_homing_sin`/`_homing_cos` for `DetMath.rotate_sc`; `CONE` uses
  `COS_CONE_HALF_ANGLE` dot test; `BEAM` (`BEAM_HALF_WIDTH 22`) selects nearest `pierce+1`; `MINE`
  (`MINE_DROP 86`, skipped during projectile-vs-enemy sweep in `_step6_detect`); `ORBIT` (`ORBIT_RATE 2.4`)
  uses compiled `r.radius`. `_hit` applies `slow_amount`/`slow_duration`; `_on_flip` applies
  `botnet_lifetime`/`botnet_damage_ratio`. `BURST_MAX = 12` matches `Compiler.MAX_BURST`.
  `ON_HIT` triggers only when `queue.hit_count > 0`.
- **Parallel-array invariant:** Per-enemy arrays reset in `_spawn_enemy_state` / `_clear_ai` and
  relocate in `_relocate_enemy(i, last)` before both `enemies.despawn` sites (`_step9_recycle`,
  `_step2d_collapse`; verified by `test_arrivals`). `_hostile_life` similarly relocates on `hostiles.despawn`.
- **Arrivals & submerged guards:** `_arriving` (0.9 s charge + 0.25 s pop) and `_submerged` stay out
  of the grid and are explicitly skipped by direct `enemies.count` walks (`_step2_integrate`,
  `_step2b_zones`, `_step4_steer`, Subnet 2 relay pulse).

### Enemy AI & themed bosses

| Behaviour | Key mechanics / constants |
|---|---|
| `CHASE` | grid separation (`SEPARATION_RADIUS 26`), `CHASE_JOSTLE_FORCE 210`, `STEER_RANGE_SQ 820²` (2 slices) |
| `CHARGER` | `CHARGE_RANGE 260`, windup 0.7 s, dash 0.85 s at `×3.6`, recover 0.8 s |
| `FLANKER` | `FLANK_LEAD 0.9`, `FLANK_TANGENT 0.55`, `FLANK_COMMIT_BIAS 0.5` |
| `SUPPORT` | `SUPPORT_STANDOFF 300`, `SUPPORT_RADIUS 180`, `SUPPORT_HEAL 6/s` capped at `_spawn_hp` |
| `AMBUSHER` | submerged 2.0 s / surfacing 0.6 s / active 4.0 s at `×2.0` |
| `RANGED` | `RANGED_STANDOFF 420`, `RANGED_COOLDOWN 1.6` → `hostiles` (`MAX 200`, spd 260, dmg 6, r 5, not in grid) |

- **Minibosses** (O(1) `_is_miniboss_type` lookup, `MINIBOSS_SALVAGE 120`): `SPLIT_GENERATIONS 3`,
  afterimages (`AFTERIMAGE_RADIUS 70`, 5 s), LOS pulse (`PULSE_PERIOD 7`, dmg 26), front shield (`FILTER_FRONT_SCALE 0.10`).
- **Themed bosses** (`EnemyTable.BOSS_IDS`, resolved via `_boss_row` / `_is_boss_kill`, never row index):
  1. **Subnet 1 — `sentinel_array`:** Shielded (blocks grid + direct/zone damage) until all 4 capture spires (`SENTINEL_CAPTURE_RADIUS 90`, `7.0 s`, drain `1.5/s`) are captured → exposed (`sentinel_exposed`).
  2. **Subnet 2 — `worm_exe_segment`:** Head (`550` base HP) + up to `WORM_MAX_SEGMENTS_BOSS 10` body segments (`80` base HP); regenerates severed segments (`WORM_REGEN_INTERVAL 12 s`, budget `4`, heals head `15%`). Only head kill clears the subnet.
  3. **Subnet 3 — `root_cause`:** 3-phase boss (ambush/barrage/charge transitions emitting `root_phase`); kill triggers terminal `WIN`.

### Network jobs, archive, teleporter & progression

- **Network ops (`_step_network_ops`):** 1 per subnet (`VAULT BREACH` / `RELAY HIJACK` / `UPLOAD ESCORT`)
  after 20 s; capture 12 s within `OPS_RADIUS 90` (+40%/extra LIVE slot); pays 75 shared salvage,
  unlocks the east hidden archive (`room_unlocked`), and (Subnet 2) activates the `RELAY_RADIUS 210`
  shield/damage relay (skipping `_submerged`/`_arriving` enemies). Archive reward (`room_claimed`)
  is claimable during `FIGHTING` or `CLEARED`.
- **Teleporter & route vote:** Clearing Subnet 1/2 activates the pad and starts 75 s collapse. All
  LIVE slots gathering on the pad opens `OfferKind.ROUTE` (3 of 7 routes) → plurality vote arms
  `transfer_ticks = 90` above the guard → at 36 ticks remaining, `_advance_subnet` swaps single-subnet
  terrain, heals LIVE slots (`SUBNET_CLEAR_HEAL 0.30`), revives `DEAD` co-op teammates at 50% HP, and
  primes arrival transforms.
- **XP & restores:** `_xp_for(lvl)` uses `XP_SLOWDOWN 1.8` plus progressive surcharge `(late*late+1)/2`
  for `lvl > 20`. `_after_restore()` refreshes `_boss_row`, clears presentation latches/flashes, and
  calls `_depth_sort()`. `external_drive` disables physics callback for deterministic harnesses.
