> Generated: 2026-12-07 | Token-lean format for LLM context

# ROOTKIT — Architecture

Godot 4.7 / GDScript bullet heaven. No gameplay image assets, font files or `Area2D`
(`packaging/` holds only the app icon and boot splash, from `tools/generate_logo.py`).
Entities are packed arrays over a spatial grid, not scene nodes. Solo uses the same
record-driven simulation as a multiplayer session.

| Setting | Source/value |
|---|---|
| Main scene | `scenes/main.tscn` → `scripts/meta/meta_screen.gd` |
| Run scene | `scenes/run.tscn` → `scripts/run/run.gd` (`Node2D`) |
| Engine/rendering | Forward Plus, HDR 2D, adaptive VSync (`project.godot`) |
| Viewport / window | 1280×720, `canvas_items` stretch, `window/size/mode=3` (fullscreen default, `fullscreen` pref) |
| Simulation | 60 Hz; `SessionRules.TICK_DT = 1.0 / 60.0` |
| Party cap | `SessionRules.MAX_PLAYERS = 4`; per-slot state |
| Autoloads | `Updater` (`scripts/update/updater.gd`), `CRTOverlay` (`scripts/ui/crt_overlay.gd`) |

## Where to edit

| Task | Start at | Map |
|---|---|---|
| Tick order, combat, skills, telegraphs | `scripts/run/run.gd::_step_world` | `combat.md` |
| Spatial queries / adjudication | `scripts/core/grid.gd`, `scripts/combat/hit_queue.gd` | `combat.md` |
| Modules, compile math, fusion | `scripts/build/compiler.gd`, `data/recipe_table.gd` | `build.md` |
| Enemies, programs, routes, save/prefs | `data/`, `scripts/meta/save_game.gd` | `data.md` |
| Wire format, lobby, relay, snapshots | `scripts/net/protocol.gd`, `transport.gd`, `relay/` | `net.md` |
| HUD, menus, prompts, Test Bench | `scripts/run/ui.gd`, `scripts/ui/` | `ui.md` |
| Sound and music | `scripts/audio/`, `scripts/run/feel.gd` | `audio.md` |

## Directory map

| Directory | Responsibility |
|---|---|
| `scripts/core/` | `Grid`, `FlowField`, deterministic `DetMath` |
| `scripts/build/` | Pure module/equipped-module/exploit/loadout/compiler/resolved-exploit/player-sheet layer |
| `scripts/combat/` | Packed `Population` and ordered `HitQueue` adjudication |
| `scripts/run/` | Run coordinator, `OfferManager`, `ArenaCaches`, `SpawnDirector`, `Terrain`, `Teleporter`, `ZonePanels`, `Blocks`, HUD (`ui.gd`), backdrop, props, `SubnetPalette`, `SandboxController`, pure `Feel` |
| `scripts/net/` | `Lockstep`, `NetworkSession`, `Protocol`, ENet `Transport`, `NetLog` |
| `scripts/audio/` | Pure `Synth` DSP, `BusFx` bus effects, priority `Sfx` pool, adaptive stem `Music` |
| `scripts/meta/` | `SaveGame`, `BuildInfo`, hub/shop/codex/lobby and `SettingsPanel` |
| `scripts/ui/` | `TerminalStyle`, `HudChrome`, `CRTOverlay`, `InputPrompts`, `MicroTips`, `EdgePips`, `WireframeRadar`, `RunInspector`, `SandboxDrawer` |
| `scripts/update/` | Signed feed/archive verification and updater lifecycle |
| `data/` | Code-defined module/enemy/recipe/program/route registries and `SessionRules` |
| `relay/` | Room-code relay + NAT-punch rendezvous (`RelayFrame`, `RelayRooms`, `RelayServer`) |
| `shaders/`, `audio/music/` | Procedural glyph/circuit/CRT/vignette shaders; rendered `.ogg` stems |
| `tests/`, `tools/` | Headless suites/perf gate, windowed probes, stem/logo generators, manual/release tooling |

Pure (no scene tree): build layer, `Feel`, `OfferManager`, `ArenaCaches`, `Synth`, `BusFx`,
`Lockstep`, `NetworkSession`, `Protocol`, `RelayFrame`, `RelayRooms`, `InputPrompts`, `MicroTips`,
`SubnetPalette`. `Transport` is the only ENet-touching client class. Simulation publishes
events/state; audio and UI read in the reverse direction.

## Dependency graph

```
meta_screen → SaveGame / BuildInfo / hub_ambient.ogg + UI Sfx
     │ hub: solo | TEST BENCH (descriptor.sandbox) | lobby → NetworkSession + Transport
     │ START: configure_session; reparent Transport, attach_transport
     v
run.gd → NetworkSession → Lockstep (FLAG_SKILL) ← Transport (polled above guard)
  ├─ descriptor roster/turbo/security → PlayerStats → Loadout → Compiler → ResolvedExploit
  ├─ OfferManager, ArenaCaches, SpawnDirector, Terrain (active subnet), Blocks
  ├─ SandboxController (solo Test Bench only)
  ├─ Population ×5: enemies, projectiles, shards, botnet, hostiles
  ├─ Grid (ENEMIES ONLY, party window); FlowField ×4: boss approach
  ├─ HitQueue → drain → death/flip → recycle
  ├─ Feel.sfx → Sfx · Feel.voice_pending + threat() → Music
  └─ ui.gd / backdrop / props / zone_panels (SubnetPalette) / teleporter / clarity canvas / MultiMeshes

Updater + CRTOverlay survive menu ↔ run scene changes.
```

## Tick — `run._physics_process`

| Order above the world guard | Responsibility |
|---|---|
| `_snapshot_render_state`, `_poll_local_input` | Previous transforms; sample/stage record (`move`, `aim`, `card`, `target`, `offer`, `FLAG_SKILL`). Aim: stick > recent mouse > Auto-Nearest (`aim_mode`) > none |
| Transport `poll`, `_drain_inbox`, `_reconnect_step`, host `flush_relay` | Incoming records and control |
| `_present(_dt)` | FX/feel/vignette/player cues/camera zoom/falling chunks; delta capped at `MAX_PRESENT_DT` |
| `_advance_lockstep_tick` | `_roster_step`, recovery/ending, ring readiness, `take` → `_apply_records` → deadlines/offers; then transfer countdown, hitstop or `_step_world`; `_report_checksum` |
| Bounded catch-up | A networked peer that is behind steps at most ONE extra tick per frame |
| `Transport.flush_outbound` | Queued packets leave this tick |

| `_step_world` sequence | Work |
|---|---|
| `queue.begin_tick`; `_step1_spawn` if FIGHTING | Waves, minibosses, set-pieces, themed bosses (no-op in sandbox) |
| `_step2_integrate`; gate/collapse/blocks/boss/network jobs/zones | Movement, non-grid skills; **never reads `grid`**; returns the bulwark/virus AoE mask |
| `_step3_rebuild` → `_step3b_post_grid` | Rebuild enemies-only grid, then every grid-reading deferred action; boss flow (≤1 slot/tick) |
| `_step4_steer`, `_step5_fire`, `_step6_detect`, `_step6b_hostiles` | AI separation, emissions, contact/pickups, hostile shots |
| `_steps78_drain` | Ordered adjudication, telemetry, death/flip dispatch |
| sandbox `step_dummies`/`step_tick`; recycle/reapproach/splits; `_depth_sort` | Packed-array maintenance, one draw-order sort |

All simulation aging uses `SessionRules.TICK_DT`. `STATE_FIELDS` classifies snapshot/hash fields;
`NOT_IN_MANIFEST` explains excluded/presentation state (`test_manifest` fails on unclassified vars).
`DetMath` supplies simulation transcendentals. Cross-boundary ratchets: `tests/test_invariants.gd`.

## Campaign flow

```
hub (Program, TURBO, SEC 0..5, Shop, Codex) → solo or lobby START → run
  subnet 1 (Sentinel Array) / subnet 2 (Worm.exe):
    waves + RING/STAMPEDE/COURIER + ArenaCaches + Blocks + Network Job (unlocks East Archive)
    boss dies (_is_boss_kill) → CLEARED → bank (×security_salvage_mult), teleporter, collapse
    all LIVE gather → OfferKind.ROUTE (3 of 7) → 90-tick transfer (commit at 36)
    _advance_subnet → new terrain + caches, heal LIVE (30%), reboot DEAD co-op (50% HP)
  subnet 3 (Root Cause): boss dies → bank + _record_win() → WIN + per-exploit DPS screen
```

`SessionRules.PROTOCOL = 10`; `SNAPSHOT_VERSION = 7`.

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
| `Lockstep.RING` | 128 | `PROPS_Z` / `CLARITY_Z` | 8 / 4 |

## Build, run, test

```bash
godot
tools/run_tests.sh test_build test_invariants perf_milestone0  # selected suites + perf gate
tools/run_tests.sh                    # 79 functional suites + perf_milestone0 (80 runs)
tools/run_tests.sh --fast             # functional suites only
python3 tools/render_music.py         # regenerate audio/music/*.ogg
python3 tools/generate_logo.py        # regenerate packaging/ icons + splash
```

The runner fails on any `SCRIPT ERROR` / `Parse Error` regardless of printed `PASS`.
`test_transport_loopback`, `test_relay`, `test_transport_punch` need loopback UDP.
Windowed `tools/shot_*.gd` need a window (`--headless` has no capture texture).

## Per-area detail

| Map | Covers |
|---|---|
| `build.md` | Modules, compilation, fusion, badges/radar, release and test tooling |
| `combat.md` | Grid/HitQueue/Terrain hot paths, offers, caches, skills, telegraphs, bosses, Test Bench rules |
| `net.md` | Session rules, wire format, snapshot compression, lobby delay, relay/punching, recovery |
| `data.md` | Enemy/module/program/route registries, `SessionRules`, save schema and prefs |
| `ui.md` | HUD, radar/pips, inspector, prompts, tips, menus/gamepad, comfort settings, rendering |
| `audio.md` | `.ogg` stems, `Synth` DSP, `BusFx`, priority `Sfx`, adaptive `Music` |
