> Generated: 2026-11-28 | Token-lean format for LLM context

# Data tables and persistence

Registries are **defined in code, not scanned from `.tres`** (exported builds convert
text resources to binary, which would empty a directory scan).

## `data/enemy_table.gd` — `EnemyTable`

`enum Behaviour { CHASE, CHARGER, FLANKER, SUPPORT, AMBUSHER, RANGED }`.
`EnemyType`: `id, glyph, color, integrity, speed, corruption_threshold, contact_damage, shard_value, behaviour(=CHASE)`.
**15 rows (0–14).** Boss identity resolves through `BOSS_IDS = [&"sentinel_array", &"worm_exe_segment", &"root_cause"]`,
`index_of(id)`, and `boss_index(subnet)` — never hardcoded row indices.

| # | id | glyph | HP | speed | corrupt | dmg | shard | behaviour |
|---|---|---|---|---|---|---|---|---|
| 0 | daemon | 0 | 10 | 74 | 10 | 7 | 1 | CHASE |
| 1 | firewall | 1 | 34 | 50 | 20 | 12 | 4 | CHASE |
| 2 | worm | 2 | 6 | 118 | 6 | 5 | 2 | CHASE |
| 3 | sentinel | 5 | 46 | 78 | 26 | 16 | 3 | CHARGER |
| 4 | tracer | 6 | 14 | 124 | 12 | 6 | 2 | FLANKER |
| 5 | watchdog | 7 | 70 | 44 | 34 | 4 | 5 | SUPPORT |
| 6 | rootkit | 8 | 34 | 96 | 22 | 18 | 3 | AMBUSHER |
| 7 | probe | 9 | 16 | 52 | 14 | 3 | 2 | RANGED |
| 8 | fork_bomb (miniboss) | 10 | 170 | 82 | 90 | 20 | 12 | CHARGER |
| 9 | packet_filter (miniboss) | 11 | 260 | 40 | 120 | 14 | 14 | SUPPORT |
| 10 | null_ptr (miniboss) | 12 | 190 | 104 | 100 | 22 | 13 | AMBUSHER |
| 11 | kernel_panic (miniboss) | 13 | 240 | 48 | 110 | 18 | 16 | RANGED |
| 12 | **root_cause** (Subnet 3 boss) | 3 | 550 | 46 | 1e18 | 22 | 0 | AMBUSHER |
| 13 | **sentinel_array** (Subnet 1 boss) | 18 | 550 | 50 | 1e18 | 22 | 0 | CHASE |
| 14 | **worm_exe_segment** (Subnet 2 boss) | 19 | 80 | 105 | 1e18 | 14 | 0 | CHASE |

All bosses carry `1e18` corruption threshold so flipping cannot bypass kill-to-clear.

## `data/module_table.gd` — `ModuleTable`

30 modules (8 VECTOR / 7 TRIGGER / 15 PAYLOAD); 11 ship locked, 19 unlocked at start.
`LOCKED = [beam, on_damage_taken, worm, landmine, mirror, checksum, on_low_integrity, on_flip, on_level_up, heap_spray, tarpit]`.

### VECTOR (8) — one per `VectorKind`

| id | kind | stats | pattern |
|---|---|---|---|
| broadcast | BROADCAST | dmg 3.5, radius 90, cd 0.85 | ring around owner |
| packet | PACKET | dmg 6, speed 420, cd 0.5, travel 640 | aims at nearest enemy in `VIEW_RANGE`, fallback `player_facing` |
| chain | CHAIN | dmg 5, chain 2, radius 170, cd 0.9 | `_pick_target` then hops |
| beam (locked) | BEAM | dmg 3.5, pierce 3, radius 240, cd 0.6 | capsule along facing (half-width 22), always emits |
| spike | CONE | dmg 9, radius 150, cd 0.75 | 90° wedge along facing |
| landmine (locked) | MINE | dmg 16, radius 130, cd 1.9 · `aoe` | drops `MINE_DROP 86` behind owner |
| bounce | PULSE | dmg 1.4, radius 150, cd 1.5, knockback 320 | knockback ring |
| mirror (locked) | ORBIT | dmg 4, radius 90, cd 2.2, orbit 3 | orbiters at compiled `r.radius` |

### TRIGGER (7)

| id | cadence_mult | burst | other |
|---|---|---|---|
| interval | **1.00** | — | baseline; never idles |
| on_kill | 0.70 | — | dmg 3 |
| on_hit | 0.62 | — | dmg 1 |
| on_damage_taken (locked) | 0.90 | 3 | dmg 8, radius 40 |
| on_low_integrity (locked) | 1.00 | 5 | dmg 6 |
| on_flip (locked) | 0.74 | — | corruption 2 · `corruption` |
| on_level_up (locked) | 1.00 | 8 | — |

`cadence_mult` is legal only on `TRIGGER`; bare vectors pay `Compiler.BARE_CADENCE` (1.50).

### PAYLOAD (15)

| id | stats | id | stats |
|---|---|---|---|
| buffer_overflow | dmg 5.5 | sandbox | ward_defense 10 / 3.0 s |
| fork_bomb | dmg 4, radius 60 · `aoe` | nice | ward_clock_speed 12 / 1.5 s |
| corrupt | corruption 4 · `corruption` | bitmask | pierce 1 |
| keylog | lifesteal 0.4 | race_condition | shield 10, shield_rearm **0.9** |
| worm (locked) | corruption 2, chain 1 · `corruption` | heap_spray (locked) | chain 1, radius 30 |
| botnet_expand | botnet_cap 2 | tarpit (locked) | slow 0.35 / 1.5 s · `slow` |
| overclock | dmg 2, shield 12, shield_rearm 1.6 | checksum (locked) | shield 26, shield_rearm 2.6 |
| harden | ward_armor 1.2 / 2.0 s | | |

`shield_rearm` is unranked on `overclock`, `race_condition`, and `checksum` (rank buys magnitude).

## `data/program_table.gd` & `data/route_table.gd`

`ProgramTable` (`clean`, `index`, `apply_sheet`; parallel `IDS`, `NAMES`, `DETAILS`, `VECTORS`):

| Program | Bare starter | Sidegrade |
|---|---|---|
| operator | packet | baseline |
| ghost | spike | movement ×1.20, integrity ×0.80 |
| bulwark | broadcast | movement ×0.85, integrity ×1.25 |
| virus | chain + corrupt | attack ×0.80, integrity ×0.85 |

`RouteTable` (**7 next-subnet packages**, 3 offered per vote; effects replace rather than stack; boss HP unchanged):

| # | Route | Layout | Rate / Reg HP | Special effect / Boss salvage |
|---|---|---|---|---|
| 0 | Swarm Exchange | NORMAL | ×1.25 / ×0.85 | +1 XP shard per enemy / +0 |
| 1 | Armored Archive | NORMAL | ×0.85 / ×1.25 | — / +150 |
| 2 | Corrupted Relay | NORMAL | ×1.15 / ×1.00 | corruption thresholds ×0.75, +4 shared botnet cap / +0 |
| 3 | Thermal Overflow | `HOT` (1) | ×1.00 / ×1.00 | 12 scattered 5×5 panels (4 hazard/4 slow/4 corruption) / +150 |
| 4 | Hunter Protocol | NORMAL | ×1.00 / ×1.00 | every 3rd wave enemy is a `tracer` / +150 |
| 5 | Early Interrupt | NORMAL | ×1.00 / ×1.00 | first miniboss at 55 s (was 80 s) / +150 |
| 6 | Compressed Core | `COMPACT` (2) | ×1.00 / ×1.00 | smaller core + service passage (~40% less open ground) / +150 |

## `data/session_rules.gd` — `SessionRules`

Protocol constants agreed across peers (full table in `codemaps/net.md`):
- `PROTOCOL = 7` (2: aim; 3: 5 rows; 4: build version; 5: programs/ops/routes; 6: generated destinations, frozen route ballots, transfer ticks, hidden rooms; 7: themed boss state, progressive late-level XP).
- `SNAPSHOT_VERSION = 4`; `RELAY_PROTOCOL = 2` (adds punch op set).
- Punch keys and join tokens are minted by `RelayRooms._mint_secret()` using 16 bytes of `Crypto.generate_random_bytes`, never the seedable room-code RNG.

## `scripts/meta/save_game.gd` — `SaveGame`

`VERSION = 3`. Static `_cache`; `use_fresh_state()` / `use_test_paths()` for suites.
Older saves need no migration (`_sanitise` overlays onto `_default()`). Future-version
backups write to `p + ".v%d"` using the active path (respecting `use_test_paths()`).

```json
{ "version": 3, "salvage": 0, "kills": 0, "flips": 0, "unlocked": [],
  "buffs": { "cpu_cycles": 0, "cooling": 0, "memory": 0, "firewall": 0,
             "encryption": 0, "bus_speed": 0, "addressing": 0, "bandwidth": 0 },
  "prefs": { "volume_master": 0.8, "volume_sfx": 0.8, "volume_music": 0.5,
             "shake": 1.0, "damage_numbers": 1.0,
             "display_name": "", "program": "operator", "last_address": "127.0.0.1" } }
```

- **Session counters:** `session_counters()` = `{buffs, kills, flips}`. `sanitise_session_counters(raw)`
  validates shape/ranges deterministically; `player_sheet_from / multipliers_from / unlocked_modules_from`
  derive every slot's build cleanly from the descriptor.
- **Hostile-input guards** (`tests/test_prefs.gd`):
  - `typeof(prefs) == TYPE_DICTIONARY` before indexing; `typeof(id) == TYPE_STRING` before accepting `unlocked` entries.
  - `_num(v, fallback)` on every numeric field (`salvage`, `kills`, `flips`, `buffs`, `prefs`, and both `version` reads) rejecting non-numeric, `null`, `NAN`, `±INF` (`clampf(NAN, ...)` returns `nan`).
  - `set_pref` clamps via `PREF_RANGES` on **write** as well as read (`JSON.stringify` persists `NaN` as `null` and `INF` as `1e99999`).
  - `PREF_STRINGS` (`display_name` ≤ 24, `last_address` ≤ 64) clamped on write and read; `program` sanitized via `ProgramTable.clean`.
- **Two stat namespaces** (deltas converted by `PlayerStats.sheet()` / `PlayerStats.mults()`):
  - `SHEET_EFFECT` (additive, `run.gd` only): `memory` +8 integrity, `firewall` +0.6 armor, `encryption` +6 defense, `bus_speed` +6 clock_speed, `cooling` +6 clock_speed, `bandwidth` +6 pickup_radius.
  - `MULT_EFFECT` (multiplicative, `Compiler.build`): `cpu_cycles` +0.04 attack, `addressing` +0.03 reach.
- **Shop pricing:** `BUFF_COST_BASE 60`, `BUFF_COST_STEP 30`, `BUFF_MAX 10`.
- **Unlock ladder (`MILESTONES`, single source):**
  Kills: `on_damage_taken` 150, `heap_spray` 200, `on_low_integrity` 300, `beam` 400, `on_level_up` 450, `landmine` 550.
  Flips: `on_flip` 15, `mirror` 25, `tarpit` 40, `worm` 50, `checksum` 80.
