> Generated: 2026-11-28 | Token-lean format for LLM context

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

Both enums are **append-only, never reordered** — values are stored on modules.
`enum Targeting { NEAREST, STRONGEST, FARTHEST }` is consulted by `CHAIN` and
homing re-acquire; `PACKET` aims at nearest enemy in `VIEW_RANGE` (falling back
to facing); `BEAM`/`CONE` fire along owner facing; others resolve from player position.

`STAT_KEYS` (28) is the *only* legal stat-key set (validate against it, never `ResolvedExploit` fields):

```
damage corruption lifesteal cooldown radius pierce chain_count projectile_speed
botnet_cap botnet_lifetime botnet_damage_ratio
ward_armor ward_defense ward_clock_speed ward_duration
travel cadence_mult knockback slow_amount slow_duration shield orbit_count burst
split_count blast_radius execute_below homing shield_rearm
```

Fields: `id, display_name, slot, tags[], max_rank=5, stats{}, vector_kind, trigger_kind, is_fused, targeting`.
A fused module (from `RecipeTable`, never drawn from `ModuleTable`) is a `VECTOR`
that also carries `trigger_kind`, absorbing the `TRIGGER` column.

## `exploit.gd` — one weapon

| Member | Note |
|---|---|
| `vector`, `trigger` | `EquippedModule` or `null` |
| `payloads: Array` | `PAYLOAD_SLOTS = 1` — one payload per row |
| `SLOT_COUNT = 3` | columns: `0 VECTOR`, `1 TRIGGER`, `2 PAYLOAD` |
| `head_is_fused()` | true when `vector.module.is_fused` — `TRIGGER` column stays empty |
| `is_incomplete()` | `vector == null`, or (`trigger == null` and not fused) |
| `is_fully_ranked()` | every equipped module at its own `max_rank` — `Loadout.can_fuse` gate |

Only a missing `VECTOR` makes a row inert (`Compiler.build` sets `r.inert`). A bare
vector with no trigger fires as `INTERVAL` at `Compiler.BARE_CADENCE`.
`slot_type(i)` / `slot_index_of(slot)` are a bijection. Also: `equipped()`, `holds(id)`,
`at(i)`, `set_at(i, em)`, `place(m)`, `free_payload_slot()`, `has_free_slot_for(slot)`.

## `loadout.gd` — the board and auto-slot rules

`MAX_EXPLOITS = 5`. `enum Rule { NONE, RANK_UP, EMPTY_SLOT, NEW_EXPLOIT, REPLACE }`.
`Target(exploit, slot, action, victim)` drives `legal_targets`; `Placement(rule, exploit_index, victim)`
drives `resolve`/`apply`.

| API | Does |
|---|---|
| `start(packet)` | seeds exploit 0 with one `VECTOR` and no trigger (fires at `BARE_CADENCE`) |
| `legal_targets(m) -> Array[Target]` | every slot `m` may legally occupy |
| `best_target(targets)` (static) | default highlight: `RANK_UP > EMPTY_SLOT > REPLACE` |
| `place_at(m, exploit_index, slot_index)` | explicit placement; displaced module's rank is destroyed |
| `resolve(m)` / `apply(m, p)` | auto: rank-up → empty slot → new `VECTOR` row → displace lowest-rank same-slot |
| `compile_all() -> Array[ResolvedExploit]` | **only runtime caller of `Compiler.build`** (`run._recompile` and UI previews) |
| `can_fuse(exploit_index, fused)` / `fuse(...)` | recipe completion |
| `mult: Dictionary` | absolutes from `PlayerStats.mults(SaveGame.multipliers_from(...))` |

- **Loadout-wide uniqueness:** A module id occupies at most one slot across the whole
  loadout (`test_build.uniqueness_is_loadout_wide`). `_slot_holding(id)` finds it;
  `can_fuse()` also refuses a fused id already held anywhere on the board (`holds(fused.id) >= 0`).
- **Auto-fire survival:** `_fires_unconditionally(ex)` counts bare vectors, `INTERVAL`
  triggers, and fused `INTERVAL` heads. `strands_auto_fire(m, ei)` refuses placing a
  non-`INTERVAL` trigger into the board's last unconditionally firing row; `can_fuse`
  enforces the same `>= 1` resulting-count invariant.
- **Fusion:** Requires `ex.is_fully_ranked()`, resulting auto-fire count `>= 1`, and
  `holds(fused.id) < 0`. `fuse` clears trigger/payload and assigns `vector` **last**.

## `compiler.gd` — `Compiler.build(ex, mult) -> ResolvedExploit`

Fold order: **flat module fold (vector, payloads sorted by id, trigger) → cadence product → global multipliers → clamps/floors.**

| Const | Value | Why |
|---|---|---|
| `MIN_COOLDOWN` | 0.05 | absolute floor (binds null-vector only) |
| `MIN_CADENCE_FRACTION` | 0.12 | proportional floor relative to vector's own base cooldown |
| `MAX_PROJECTILE_SPEED` | 960.0 | `60 × (PROJECTILE_RADIUS 4 + ENEMY_RADIUS 12)` |
| `MAX_EXECUTE` | 0.5 | finisher ceiling |
| `MAX_HOMING` | 4.0 | turn-rate ceiling |
| `MAX_BURST` | 12 | matches `run.BURST_MAX` so previews equal combat emissions |
| `VECTOR_RADIUS_RANK` | 0.25 | fraction of rank collected by a vector's `radius`/`blast_radius` |
| `BARE_CADENCE` | 1.50 | cadence penalty for a vector with no trigger |
| `MUL_FOLD_KEYS` | `[cadence_mult]` | product fold |
| `MAX_FOLD_KEYS` | `ward_armor ward_defense ward_clock_speed ward_duration lifesteal slow_amount slow_duration shield shield_rearm execute_below` | defensive magnitudes fold by MAX, never SUM |
| `MULT_KEYS` | `attack -> [damage, corruption]`, `reach -> [radius, travel]` | global multipliers (no `haste`) |

Everything else sums. `_rank_factor(f, rank)` scales `f >= 1` linearly (`1+(f-1)*rank`)
and `f < 1` geometrically (`DetMath.powi(f, rank)`). A vector's `cooldown`/`travel` and
`ward_duration`/`shield_rearm` never scale with rank. `validate(m)` checks `STAT_KEYS`,
required tags (`corruption`/`slow`), `max_rank >= 1`, `cadence_mult >= 0.01`, slot
ownership (`cooldown`/`execute_below`/`homing` on VECTOR; `cadence_mult` on TRIGGER;
`burst` on TRIGGER/fused), and `cooldown >= MIN_COOLDOWN / MIN_CADENCE_FRACTION`.

## `resolved_exploit.gd` — flat combat struct

`cadence_mult` is the **only** field defaulting to `1.0`. `pierce`, `chain_count`,
`botnet_cap`, `orbit_count`, `burst`, `split_count` are untyped floats floored once
by `Compiler.build` (`burst` also capped by `MAX_BURST = 12`). `travel`, `radius`,
and `blast_radius` are separate fields. `tags: Dictionary` is a set (`StringName -> true`).
`equals(o)` compares every scalar explicitly (including `knockback`, `slow_amount`,
`slow_duration`, `orbit_count`, `burst`, `shield`, `shield_rearm`) plus `tags` as a
order-independent set and `inert`.

## `player_stats.gd` — player sheet (two separate namespaces)

```gdscript
BASE      = { integrity:128.0, armor:0.0, defense:15.0, clock_speed:220.0, pickup_radius:80.0 }
BASE_MULT = { attack:1.0, reach:1.0 }   # no haste — cadence belongs to TRIGGER
ARMOR_FLOOR = 0.2    DEFENSE_K = 60.0
mitigate(incoming, armor, defense) -> maxf(incoming * ARMOR_FLOOR, incoming - maxf(0.0, armor)) * (1.0 - maxf(0.0, defense) / (maxf(0.0, defense) + DEFENSE_K))
```

- `sheet(deltas)`: additive player stats read by `run.gd` directly; drops unknown keys.
- `mults(deltas)`: converts `SaveGame` deltas (+0.40) into compiler absolutes (×1.40).
  `maxf(0.0, ...)` guards against hostile `save.json` values (`defense == -60`).

# Release / CI — `.github/workflows/release.yml`

Trigger: `push` tags `v*` or `workflow_dispatch` (signing rehearsal without publish).

| Job | Runner | Produces |
|---|---|---|
| `build` | ubuntu-latest | `ROOTKIT-$TAG-windows.zip`, `ROOTKIT-$TAG-linux.tar.gz` |
| `macos` | macos-latest | `ROOTKIT-$TAG-macos.zip`, signed + notarised + stapled |
| `feed` | ubuntu-latest | `latest.json` signed with `UPDATE_SIGN_KEY` via `tools/update_feed.sh <tag> --merge` |

- `macos` job: installs Godot + templates, stamps `config/version`, aligns `xcode/sdk_name`,
  clones `seanperkins/rootkit-macos-certs` (`MACOS_CERTS_DEPLOY_KEY`), imports `macos-signing.p12`
  into temp keychain on the user search list, bundles `packaging/updater/macos.sh` into
  `Contents/Resources/updater.sh` before `codesign --options runtime --timestamp`, notarises via
  `notarytool` (`ASC_KEY_CONTENT`), staples, zips with `ditto -c -k --sequesterRsrc --keepParent`,
  and cleans secrets/keychain `if: always()`.
- `tools/configure_macos_ci.sh`: one-time vault setup re-wrapping Keychain `.p12` with OpenSSL 3.x
  (`-legacy -macalg sha1`), verifying locally before pushing and setting the 4 repo secrets.

## Test runner — `tools/run_tests.sh`

**66 suites + perf gate (`perf_milestone0`, unless `--fast`) = 67 headless runs** by default.
Passing suite names runs only those. Real-UDP suites (`test_transport_loopback`, `test_relay`,
`test_transport_punch`) require loopback UDP. `tools/probe_punch.gd` is manual (not in `SUITES`).
Any `SCRIPT ERROR` or `Parse Error` on stderr fails the suite regardless of printed `PASS`.
