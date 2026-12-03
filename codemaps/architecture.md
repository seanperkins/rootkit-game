> Generated: 2026-12-03 | Token-lean format for LLM context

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
| `scripts/run/` | Run coordinator, `OfferManager`, `ArenaCaches`, `SpawnDirector`, `Terrain`, `Teleporter`, `ZonePanels`, `Blocks`, HUD, backdrop, props, pure `Feel` |
| `scripts/net/` | `Lockstep`, `NetworkSession`, `Protocol`, ENet `Transport` |
| `scripts/audio/` | Pure `Synth` DSP, `BusFx` bus effects, priority `Sfx` pool, adaptive stereo stem `Music` + harmonic ensemble |
| `audio/music/` | 8 reproducible 44.1 kHz stereo darksynth `.ogg` loops (`tools/render_music.py`) |
| `scripts/meta/` | `SaveGame` (shop, Fusion Codex, Security Levels), `BuildInfo`, hub/shop/codex/lobby and settings |
| `scripts/update/` | Signed feed/archive verification and updater lifecycle |
| `scripts/ui/` | Shared terminal theme, HUD chrome and global CRT overlay |
| `data/` | Code-defined module/enemy/recipe/program/route registries and `SessionRules` |
| `relay/` | Room-code relay server + NAT-punch rendezvous (`RelayFrame`, `RelayRooms`, `RelayServer`) |
| `shaders/` | Procedural glyph, CRT and vignette rendering |
| `tests/`, `tools/` | Headless suites/perf fixture, windowed probes, stem generator, manual/release tooling |

Pure build, `Feel`, `OfferManager`, `ArenaCaches`, `Synth`, `BusFx`, `Lockstep`, `NetworkSession`,
`Protocol`, `RelayFrame` and `RelayRooms` require no scene tree. `Transport` is the only ENet-touching
client class. Simulation publishes events/state; audio and UI read in the reverse direction.

## Dependency graph

```
meta_screen → SaveGame (shop, Codex, Security) / BuildInfo / hub_ambient.ogg + UI Sfx
     │ lobby → NetworkSession (turbo, security_level) + Transport
     │ START: configure_session; reparent Transport, attach_transport
     v
run.gd → NetworkSession → Lockstep (with FLAG_SKILL) ← Transport (polled above guard)
  ├─ descriptor roster/counters/turbo/security → PlayerStats → Loadout → Compiler → ResolvedExploit
  ├─ OfferManager (rarities, reroll/banish, round fusion), ArenaCaches (caches/pickups/chests)
  ├─ SpawnDirector (waves + set-piece events), Terrain (single active subnet), Blocks
  ├─ Population ×5: enemies, projectiles, shards (tiered/merged), botnet, hostiles
  ├─ Grid: window over party bounds; FlowField ×4: boss approach
  ├─ HitQueue → drain (crits, exposed corruption, shatter) → death/flip → recycle
  ├─ Feel.sfx → Sfx (priority + XP combo) · Feel.voice_pending + threat() → Music (stems + ensemble + LPF ducking)
  └─ UI / backdrop / props / zone_panels / teleporter / MultiMeshes: presentation

Updater + CRTOverlay survive menu ↔ run scene changes.
```

`_derive_roster` reads each immutable roster row's `program` through `ProgramTable` (starter vector,
active skill, passive) plus `turbo` and `security_level` from the descriptor; remote builds never
read local preferences. Card previews compile a temporary `Loadout`, never duplicating compiler math.

## Tick — `run._physics_process`

| Order above the world guard | Responsibility |
|---|---|
| `_snapshot_render_state`, `_poll_local_input` | Snapshot previous transforms, sample/stage full record (`move`, `aim`, `card`, `target`, `offer`, `FLAG_SKILL`) |
| Transport poll, `_drain_inbox`, `_reconnect_step`, host relay flush | Incoming records and control; never consulted below the guard |
| `_present(_dt)` | FX/feel/vignette/falling chunks/teleporter; delta capped at `MAX_PRESENT_DT` |
| Reconnect hold, `_roster_step`, `_sync_ring_roster`, recovery/ending | Tick-addressed membership and authority boundaries |
| Ring readiness/snapshot hold | Missing records stall consumption and world advancement |
| `take`, `_apply_records`, `_resolve_deadlines`, `_settle_offers` | Consume one record set (card/fusion/route/reroll/banish choices + skill flags), even during modal holds |
| Transfer countdown, hitstop or world guard | Step armed `transfer_ticks` (commit `_advance_subnet` at 36), decrement hitstop, else step world |
| `_report_checksum` | Every `CHECKSUM_INTERVAL` ticks after consumption, pruning old checksums |

| `_step_world` sequence | Work |
|---|---|
| `queue.begin_tick`; `_step1_spawn` if FIGHTING | Open queue; spawn waves, minibosses, set-pieces (`RING`/`STAMPEDE`/`COURIER`), and themed bosses |
| `_step2_integrate`; collapse/blocks/network jobs/zones | Movement, active Program skills, `ArenaCaches` pickups/chests, shard merging, teleporter/archive, hazards |
| `_step3_rebuild`; boss flow maintenance | Grid once per tick; at most one needed LIVE-slot flow rebuild, round-robin |
| `_step4_steer`; `_step5_fire`; detect/hostiles | AI (incl. Data Courier), weapon emissions (with Operator surge & cache damage), pickups |
| `_steps78_drain` | Ordered adjudication (crits, exposed corruption, shatter, execute immunity), telemetry & death/flip dispatch |
| recycle/reapproach/splits; `_depth_sort` | Packed-array maintenance and one draw-order sort |

All simulation aging uses `SessionRules.TICK_DT`. `STATE_FIELDS` classifies snapshot/hash fields across
`run`, `offers`, `caches`, `director`, `terrain`, `blocks`, `population`, `flow0..3`, `lockstep`, and RNGs;
`NOT_IN_MANIFEST` explains excluded/presentation state (`test_manifest` fails on unclassified vars).
`DetMath` supplies simulation transcendentals (GDScript-only, engine built with FP contraction off).

## Campaign flow

```
hub (Program, TURBO toggle, SEC 0..5, Shop, Codex) → solo or lobby START → run
  subnet 1 (Sentinel Array) / subnet 2 (Worm.exe):
    waves + RING/STAMPEDE/COURIER set-pieces + ArenaCaches + Blocks + Network Job (unlocks East Archive)
    boss dies (_is_boss_kill) → CLEARED → bank progress (×security_salvage_mult), activate teleporter, collapse
    all LIVE slots gather on pad → OfferKind.ROUTE (3 of 7 routes) → 90-tick transfer (commit at 36)
    _advance_subnet → regenerate single-subnet terrain + caches, heal LIVE (30%), reboot DEAD co-op (50% HP)
  subnet 3 (Root Cause): boss dies → bank progress + record_win_security() → terminal WIN + per-exploit DPS screen
```

Gameplay `SessionRules.PROTOCOL = 10`; `SNAPSHOT_VERSION = 7`.

## Capacities and budgets

| Constant | Value | Constant | Value |
|---|---|---|---|
| `ARENA_SIZE` | 8256×4992 | `CELL` | 32 |
| `GRID_WINDOW` / `MAX_WINDOW` | 3200 / 7200 | `LEASH` | 4000 |
| `MAX_ENEMIES` | 600 | `MAX_PROJECTILES` | 400 |
| `MAX_SHARDS` | 1500 | `MAX_BOTNET` | 64 |
| `MAX_HOSTILES` | 200 | `FIRE_BUDGET` | 4 per exploit/tick |
| `ArenaCaches` caps | 12 caches / 24 pickups / 8 chests | `HITSTOP_TICKS` | 4 |
| `CASCADE_PASSES` | 8 | `DEPTH_BANDS` | 192 |
| `RECYCLE_RADIUS` / `RECYCLE_PER_TICK` | 1150 / 3 | `ISO_K` | 0.82 |
| `Lockstep.RING` | 128 | `PROPS_Z` | 8 |

## Build, run, test

```bash
godot
tools/run_tests.sh test_build test_offer_manager perf_milestone0  # selected suites + perf gate
tools/run_tests.sh                                                # all 72 suites + perf_milestone0 (73 runs)
tools/run_tests.sh --fast                                         # all 72 functional suites, skip perf
python3 tools/render_music.py                                     # regenerate audio/music/*.ogg stems
```

The runner fails on any `SCRIPT ERROR` or `Parse Error` on stderr regardless of printed `PASS`.
Real-UDP suites (`test_transport_loopback`, `test_relay`, `test_transport_punch`) require loopback UDP.
Windowed `tools/shot_*.gd` require a window (`--headless` has no capture texture).

## Per-area detail

| Map | Covers |
|---|---|
| `build.md` | Modules, compilation, rank-3 fusion spike, `card_badge`, release/test tooling |
| `combat.md` | World, `OfferManager`, active skills, crits/shatter, `ArenaCaches`, wave theatre, bosses, campaign |
| `net.md` | Session rules (`PROTOCOL 10`), `FLAG_SKILL` wire, relay/punching, recovery, hostile snapshot validation |
| `data.md` | Registries (16 enemies, 4 programs, 7 routes), save schema (Codex, Security Levels, 10 shop buffs) |
| `ui.md` | HUD (skill gauge, courier, alerts), rarities/badges/reroll/banish cards, Codex/DPS screen, rendering |
| `audio.md` | Hybrid darksynth `.ogg` stems, upgraded `Synth` DSP, `BusFx` chain, priority `Sfx`, adaptive `Music` |
