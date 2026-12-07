> Generated: 2026-12-07 | Token-lean format for LLM context

# Build layer — `scripts/build/` (pure)

No scene tree, no globals, no engine calls beyond `Resource`/`RefCounted`.
Runs once per module pick, never per frame — combat reads only the flat result.

```
Module ──> EquippedModule (module + rank) ──> Exploit (vector/trigger/payload)
                                                 │
                              Loadout (5 exploits + auto-slot rules)
                                                 │  compile_all()
                                                 v
                              Compiler.build(exploit, mult) ──> ResolvedExploit
```

## `module.gd` — `class_name Module extends Resource`

```gdscript
enum Slot        { VECTOR, TRIGGER, PAYLOAD }
enum VectorKind  { BROADCAST, PACKET, CHAIN, BEAM, CONE, PULSE, MINE, ORBIT }
enum TriggerKind { INTERVAL, ON_KILL, ON_HIT, ON_DAMAGE_TAKEN,
                   ON_LOW_INTEGRITY, ON_FLIP, ON_LEVEL_UP }
```

Both enums are **append-only, never reordered**. `enum Targeting { NEAREST, STRONGEST, FARTHEST }`
is consulted by `CHAIN` and homing re-acquire; `PACKET` aims at nearest enemy in `VIEW_RANGE`
(falling back to facing); `BEAM`/`CONE` fire along facing; others resolve from player position.

`STAT_KEYS` (28) is the *only* legal stat-key set:
```
damage corruption lifesteal cooldown radius pierce chain_count projectile_speed
botnet_cap botnet_lifetime botnet_damage_ratio
ward_armor ward_defense ward_clock_speed ward_duration
travel cadence_mult knockback slow_amount slow_duration shield orbit_count burst
split_count blast_radius execute_below homing shield_rearm
```

A fused module (from `RecipeTable`, never drawn from `ModuleTable`) is a `VECTOR` that carries
its own `trigger_kind`, absorbing the `TRIGGER` column.

## `exploit.gd` — one weapon

| Member | Note |
|---|---|
| `vector`, `trigger`, `payloads` | `PAYLOAD_SLOTS = 1`, `SLOT_COUNT = 3` (`0 VECTOR`, `1 TRIGGER`, `2 PAYLOAD`) |
| `FUSION_MIN_RANK` | `3` — all 3 slots at `rank >= 3` qualifies a matched row to fuse |
| `head_is_fused()` | true when `vector.module.is_fused` — `TRIGGER` column stays empty |
| `is_incomplete()` | `vector == null`, or (`trigger == null` and not fused) |
| `is_fusion_ready(min_rank := 3)` | not fused, all 3 slots non-null, every equipped module at `rank >= min_rank` |
| `is_fully_ranked()` | every equipped module at its own `max_rank` (5) |

Only a missing `VECTOR` makes a row inert. A bare vector fires as `INTERVAL` at `Compiler.BARE_CADENCE`.

## `loadout.gd` — the board and auto-slot rules

`MAX_EXPLOITS = 5`. `enum Rule { NONE, RANK_UP, EMPTY_SLOT, NEW_EXPLOIT, REPLACE }`.

| API | Does |
|---|---|
| `start(packet)` | seeds exploit 0 with one `VECTOR` and no trigger (fires at `BARE_CADENCE`) |
| `legal_targets(m) -> Array[Target]` | every slot `m` may legally occupy (`best_target`: `RANK_UP > EMPTY_SLOT > REPLACE`) |
| `place_at(m, ei, si, rank_delta := 1) -> int` | applies `maxi(1, rank_delta)` ranks clamped to `m.max_rank`; returns overflow ranks (`>= 0`) |
| `resolve(m)` / `apply(m, p)` | auto: rank-up → empty slot → new `VECTOR` row → displace lowest-rank same-slot |
| `compile_all() -> Array[ResolvedExploit]` | **only runtime caller of `Compiler.build`** (`run._recompile` and UI previews) |
| `can_fuse(ei, fused)` / `fuse(ei, fused)` | recipe gate & execution |
| `mult: Dictionary` | absolutes from `PlayerStats.mults(SaveGame.multipliers_from(...))` |

- **Loadout-wide uniqueness:** A module id occupies at most one slot across the entire loadout.
- **Auto-fire survival:** `_fires_unconditionally(ex)` counts bare vectors, `INTERVAL` triggers, and
  fused `INTERVAL` heads; placement and fusion must keep count `>= 1`.
- **Fusion (`can_fuse`):** Enforces `ex.is_fusion_ready()` (rank 3+ on all 3 slots), **exact constituent
  recipe match** (`RecipeTable.match_exploit(ex).fused.id == fused.id`), auto-fire survival `>= 1`,
  and loadout-wide uniqueness (`holds(fused.id) < 0`). `fuse` clears trigger/payload and assigns `vector` last.

## `data/recipe_table.gd` — 20 exact fusions & inline badges

- Every fused module's base `damage` is rounded up to the next `0.5` so its rank-1 output strictly
  beats its rank-5 constituent triple by **`>= 1.25×`** (`tests/test_fusion.gd` enforces `fdps >= tdps * 1.25`).
- `RecipeTable.card_badge(lo: Loadout, m: Module, rank_delta := 1) -> Dictionary`: pure deterministic
  priority lookup returning `{&"kind": &"ready"|"completes"|"progress", &"fused": display_name, &"row": row}`
  (ignoring fused rows and recipes whose fused head is already held).
- `RecipeTable.radar_entries(lo, discovered) -> Array`: one entry per started recipe, ordered
  `READY` (exactly `Loadout.can_fuse`), `CLOSE` (2+ held), `STARTED`; carries `owned_count`, `ready_row`,
  `missing_names`, and `display_name` `???` until discovered. Consumed by `RunInspector` and tip polling.

## `compiler.gd` — `Compiler.build(ex, mult) -> ResolvedExploit`

Fold order: **flat module fold (vector, payloads sorted by id, trigger) → cadence product → global multipliers → clamps/floors.**

| Const | Value | Why |
|---|---|---|
| `MIN_COOLDOWN` / `MIN_CADENCE_FRACTION` | `0.05` / `0.12` | absolute & proportional cooldown floors |
| `MAX_PROJECTILE_SPEED` | `960.0` | `60 × (PROJECTILE_RADIUS 4 + ENEMY_RADIUS 12)` |
| `MAX_EXECUTE` / `MAX_HOMING` / `MAX_BURST` | `0.5` / `4.0` / `12` | finisher, turn-rate, and burst ceilings (`MAX_BURST == run.BURST_MAX`) |
| `VECTOR_RADIUS_RANK` / `BARE_CADENCE` | `0.25` / `1.50` | vector radius scaling / triggerless vector cadence tax |
| `MUL_FOLD_KEYS` | `[cadence_mult]` | product fold (`f >= 1` linear, `f < 1` geometric via `DetMath.powi`) |
| `MAX_FOLD_KEYS` | `ward_* lifesteal slow_* shield shield_rearm execute_below` | defensive magnitudes fold by MAX |
| `MULT_KEYS` | `attack -> [damage, corruption]`, `reach -> [radius, travel]` | global multipliers (no `haste`) |

## `resolved_exploit.gd` & `player_stats.gd`

- `ResolvedExploit`: `cadence_mult` alone defaults to `1.0`; count stats accumulate as float and floor once;
  `equals(o)` checks every scalar explicitly plus order-independent `tags` set and `inert`.
- `PlayerStats` (two strict namespaces — sheet stats never reach `Compiler`):
```gdscript
BASE      = { integrity:128.0, armor:0.0, defense:15.0, clock_speed:220.0, pickup_radius:80.0,
              xp_gain:1.0, crit_chance:0.08, crit_mult:1.75 }
BASE_MULT = { attack:1.0, reach:1.0 }
ARMOR_FLOOR = 0.2    DEFENSE_K = 60.0
```
`mitigate()` clamps `maxf(0.0, armor)` and `maxf(0.0, defense)` against hostile `save.json` values.

# Release / CI — `.github/workflows/release.yml`

App icons come from `export_presets.cfg` (`packaging/icon.icns`, `packaging/icon.ico`), generated by `tools/generate_logo.py`.

Trigger: `push` tags `v*` or `workflow_dispatch` (signing rehearsal without publish).
- `build` (`ubuntu-latest`): imports project (`godot --headless --import`, packing `audio/music/*.ogg`), exports `ROOTKIT-$TAG-windows.zip` and `ROOTKIT-$TAG-linux.tar.gz` with updater helpers.
- `macos` (`macos-latest`): installs Godot + templates, stamps `config/version`, aligns `xcode/sdk_name`, clones `seanperkins/rootkit-macos-certs`, imports `.p12` into temp user keychain, exports + bundles `Contents/Resources/updater.sh` before `codesign --options runtime --timestamp`, notarises via `notarytool`, staples, zips with `ditto -c -k --sequesterRsrc --keepParent`, cleans secrets `if: always()`.
- `feed` (`ubuntu-latest`): signs archive SHA-256s into `latest.json` via `tools/update_feed.sh <tag> --merge`.

## Test runner — `tools/run_tests.sh`

**79 functional suites + perf gate (`perf_milestone0`, unless `--fast`) = 80 headless runs** by default.
Real-UDP suites (`test_transport_loopback`, `test_relay`, `test_transport_punch`) require loopback UDP.
Any `SCRIPT ERROR` or `Parse Error` on stderr fails the suite regardless of printed `PASS`.
