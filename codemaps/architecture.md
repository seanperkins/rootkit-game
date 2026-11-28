> Generated: 2026-11-28 | Token-lean format for LLM context

# ROOTKIT — Architecture

Godot 4.7 / GDScript bullet heaven. No image assets, font files or `Area2D`.
Entities are packed arrays over a spatial grid, not individual scene nodes.
Solo uses the same record-driven simulation as a multiplayer session.

| Setting | Source/value |
|---|---|
| Main scene | `scenes/main.tscn` → `scripts/meta/meta_screen.gd` |
| Run scene | `scenes/run.tscn` → `scripts/run/run.gd` (`Node2D`) |
| Engine/rendering | Forward Plus, HDR 2D, adaptive VSync (`project.godot`) |
| Viewport | 1280×720, `canvas_items` stretch |
| Simulation | 60 Hz; `SessionRules.TICK_DT = 1.0 / 60.0` |
| Party cap | `SessionRules.MAX_PLAYERS = 4`; per-slot state |
| Autoloads | `Updater` (`scripts/update/updater.gd`), `CRTOverlay` (`scripts/ui/crt_overlay.gd`) |

## Directory map

| Directory | Responsibility |
|---|---|
| `scripts/core/` | `Grid`, `FlowField`, deterministic `DetMath` |
| `scripts/build/` | Pure module/equipped-module/exploit/loadout/compiler/resolved-exploit/player-sheet layer |
| `scripts/combat/` | Packed `Population` and ordered `HitQueue` adjudication |
| `scripts/run/` | Run coordinator, spawning, terrain, teleporter, zone panels, held blocks, HUD, backdrop, props, pure `Feel` |
| `scripts/net/` | Lockstep, session state, codec, ENet transport and presentation diagnostics |
| `scripts/audio/` | Synthesized sound bank, SFX drain, threat-driven music + harmonic ensemble |
| `scripts/meta/` | `SaveGame`, `BuildInfo`, hub/shop/lobby and settings |
| `scripts/update/` | Signed feed/archive verification and updater lifecycle |
| `scripts/ui/` | Shared terminal theme, HUD chrome and global CRT overlay |
| `data/` | Code-defined module/enemy/recipe/program/route registries and `SessionRules` |
| `relay/` | Room-code relay server + NAT-punch rendezvous (`RelayFrame`, `RelayRooms`, `RelayServer`) |
| `shaders/` | Procedural glyph, CRT and vignette rendering |
| `tests/`, `tools/` | Headless suites/perf fixture, windowed probes, manual/release tooling |

Pure build, `Feel`, `Synth`, `Lockstep`, `NetworkSession`, `Protocol`, `RelayFrame` and `RelayRooms`
require no scene tree. `Transport` is the only ENet-touching class in the game client.
The simulation publishes events/state; audio and UI read them in the opposite direction
rather than being called from combat.

## Dependency graph

```
meta_screen → SaveGame / BuildInfo
     │ lobby → NetworkSession + Transport
     │ START: configure_session; reparent Transport, attach_transport
     v
run.gd → NetworkSession → Lockstep ← Transport (polled above guard)
  ├─ descriptor roster/counters → PlayerStats → Loadout → Compiler → ResolvedExploit
  ├─ SpawnDirector, Terrain (single active subnet), Blocks
  ├─ Population ×5: enemies, projectiles, shards, botnet, hostiles
  ├─ Grid: window over party bounds; FlowField ×4: boss approach
  ├─ HitQueue → drain → death/flip → recycle
  ├─ Feel.sfx → SFX drains; Feel.voice_pending + threat() → Music polls
  └─ UI / backdrop / props / zone_panels / teleporter / MultiMeshes: presentation

Updater + CRTOverlay survive menu ↔ run scene changes.
```

`_derive_roster` reads each immutable roster row's `program` through `ProgramTable`:
Operator starts `packet`, Ghost `spike`, Bulwark `broadcast`, Virus `chain` + `corrupt`.
All start without an equipped trigger. Program sidegrades apply after counter-derived
`PlayerStats` multipliers/sheet stats; remote builds never read local preferences.
Card previews use a temporary `Loadout` and `compile_all`, never duplicate math.

## Tick — `run._physics_process`

| Order above the world guard | Responsibility |
|---|---|
| `_snapshot_render_state`, `_poll_local_input` | Snapshot previous transforms, sample/stage the next full input record |
| Transport poll, `_drain_inbox`, `_reconnect_step`, host relay flush | Incoming records and control; never consulted below the guard |
| `_present(_dt)` | FX/feel/vignette/falling chunks/teleporter; delta capped at `MAX_PRESENT_DT` |
| Reconnect hold, `_roster_step`, `_sync_ring_roster`, recovery/ending | Tick-addressed membership and authority boundaries |
| Ring readiness/snapshot hold | Missing records stall consumption and world advancement |
| `take`, `_apply_records`, `_resolve_deadlines`, `_settle_offers` | Consume one record set, including card/fusion/route choices, even during modal holds |
| Transfer countdown, hitstop or world guard | Step armed `transfer_ticks` (commit `_advance_subnet` at 36), decrement hitstop, else step world if active |
| `_report_checksum` | Every `CHECKSUM_INTERVAL` ticks after consumption, pruning old checksums |

`user_paused` gates the world only in solo. Online it is a local overlay;
modal `paused` holds the world while input consumption continues.

| `_step_world` sequence | Work |
|---|---|
| `queue.begin_tick`; `_step1_spawn` if FIGHTING | Open queue before producers; spawn waves/minibosses/boss during fighting |
| `_step2_integrate`; collapse/blocks/network jobs/zones | Fixed-delta movement, life, teleporter/archive triggers, bosses and hazards |
| `_step3_rebuild`; boss flow maintenance | Grid once per tick; at most one needed LIVE-slot flow rebuild, round-robin |
| `_step4_steer`; `_step5_fire`; detect/hostiles | AI, owning-slot weapon emissions, damage/pickups |
| `_steps78_drain` | Ordered hit adjudication (`execute_below` immune on bosses/minibosses) and death/flip dispatch |
| recycle/reapproach/splits; `_depth_sort` | Packed-array maintenance and one draw-order sort |

All simulation aging uses `SessionRules.TICK_DT`, not the supplied frame delta.
`STATE_FIELDS` classifies snapshot/hash fields; `NOT_IN_MANIFEST` explains excluded/reconstructed
state (`test_manifest` fails on unclassified vars). Restore validates primitives before any write.
Presentation-aged state (`_hit_flash`, music masks, emission latches, regen flashes) stays in `NOT_IN_MANIFEST`.

`DetMath` supplies simulation transcendentals. It must remain GDScript; engine builds must
disable FP contraction (`-ffp-contract=off` / `/fp:strict`). Verify with `tools/determinism_cross_arch.sh` on engine bumps.

## Campaign flow

```
hub → solo run or lobby START → run
  subnet 1 (Sentinel Array) / subnet 2 (Worm.exe):
    boss dies (_is_boss_kill) → CLEARED → bank progress, activate teleporter, begin collapse (75 s)
    all LIVE slots gather on teleporter pad → OfferKind.ROUTE (3 of 7 routes)
    plurality vote → arm 90-tick transfer above guard
    at 36 ticks remaining → _advance_subnet:
      regenerate single-subnet terrain (seed + subnet + route_active)
      clear transient populations, heal LIVE slots (30%), reboot DEAD co-op teammates (50% HP)
      reset director/jobs/boss state, place party on validated entry pad, prime arrivals
  subnet 3 (Root Cause): boss dies → bank progress → terminal WIN
```

Only the current subnet is loaded (`_make_subnet_terrain`): `terrain.current` is always `0` and
`terrain.subnet_number` (1..3) identifies its theme. Each subnet reserves four validated entry pads
(unsafe generation halts with `_refuse_generation` and return-to-menu) plus an optional east
hidden archive unlocked by completing the subnet's network job (`room_unlocked`, `room_claimed`,
claimable during `FIGHTING` or `CLEARED`). Reconnects search safe unoccupied footprints near a LIVE
party in numeric slot order; no-LIVE returns validate their reserved pad or enter `DEAD`.
Gameplay `SessionRules.PROTOCOL = 7`; `SNAPSHOT_VERSION = 4`.

## Capacities and budgets

| Constant | Value | Constant | Value |
|---|---|---|---|
| `ARENA_SIZE` | 8256×4992 | `CELL` | 32 |
| `GRID_WINDOW` / `MAX_WINDOW` | 3200 / 7200 | `LEASH` | 4000 |
| `MAX_ENEMIES` | 600 | `MAX_PROJECTILES` | 400 |
| `MAX_SHARDS` | 1500 | `MAX_BOTNET` | 64 |
| `MAX_HOSTILES` | 200 | `FIRE_BUDGET` | 4 per exploit/tick |
| `EVENT_BUDGET` | `Loadout.MAX_EXPLOITS * FIRE_BUDGET * MAX_ENEMIES` | Queue capacity | `EVENT_BUDGET * MAX_PLAYERS` |
| `CASCADE_PASSES` | 8 | `HITSTOP_TICKS` | 4 |
| `DEPTH_BANDS` | 192 | `ISO_K` | 0.82 |
| `RECYCLE_RADIUS` / `RECYCLE_PER_TICK` | 1150 / 3 | `MAX_PRESENT_DT` | 0.1 |
| `Lockstep.RING` | 128 | `PROPS_Z` | 8 |

The live grid follows the party's bounding box. Parallel per-entity arrays must reset on spawn and
relocate with swap-removal (`_relocate_enemy`, `_hostile_life` on `hostiles.despawn`); `_order` is
rebuilt wholesale by `_depth_sort`.

## Build, run, test

```bash
godot
tools/run_tests.sh test_build test_slots perf_milestone0  # selected suites + perf gate
tools/run_tests.sh                                        # all 66 suites + perf_milestone0 (67 runs)
tools/run_tests.sh --fast                                 # all 66 functional suites, skip perf
```

Named suites replace the default list; they do not implicitly append perf.
The runner fails a suite on any `SCRIPT ERROR` or `Parse Error` on stderr regardless of printed `PASS`.
Real-UDP suites (`test_transport_loopback`, `test_relay`, `test_transport_punch`) require loopback UDP.
Windowed `tools/shot_*.gd` capture real rendering; `--headless` has no texture.

## Online co-op, releases and updates

Menu owns `NetworkSession` + `Transport` until `_launch_session` reparents it into `run`.
`BuildInfo.version()` is the canonical handshake/updater version; `display_version()` is UI-facing.
`Updater` fetches GitHub Release `latest.json`, verifies RSA-4096 signatures via `UpdateFeed`, and
exposes menu-controlled install-now / install-on-quit (HUD notifies without mid-run modals).

## Per-area detail

| Map | Covers |
|---|---|
| `build.md` | Modules, compilation, auto-slot/fusion rules, release/test tooling |
| `combat.md` | World, AI, bosses, terrain, teleporter, population, spatial index, campaign |
| `net.md` | Session rules, wire, relay/punching, recovery, endings and parking |
| `data.md` | Registries, routes, save schema, hostile-input guards, unlock ladder |
| `ui.md` | HUD, card previews, hub/shop/lobby, theme, rendering and capture tools |
| `audio.md` | Synth, SFX pool, generative music, harmonic ensemble and `Feel` |
