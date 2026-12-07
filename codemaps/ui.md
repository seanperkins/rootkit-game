> Generated: 2026-12-07 | Token-lean format for LLM context

# UI, rendering and tooling

No image assets or font files in-game. Controls use shared terminal chrome; world geometry is
procedural. Presentation reads simulation state, never owns it (exception: `SandboxDrawer` →
solo-only `SandboxController`).

## `scripts/run/ui.gd` — `CanvasLayer`, HUD and run screens

`bind(run)` connects `level_up_offered`, `fusion_offered`, `route_offered`, `offer_waiting`,
`run_ended`, `stats_changed`, `fusion_compiled`, `chest_opened`, `theatre_alert`, updater.

| Child | Contents |
|---|---|
| `Status`, `HealthValue`, `Skill` | Integrity/armor/defense/level, gauges, `[<skill key>] <SKILL>: READY / ACTIVE / s` |
| `Centre`, `Clock`, `Alert` | Subnet, timer/collapse, brief alerts |
| `ObjectivePanel`, `Objective` | Program, route, SEC/TURBO, job/archive/teleporter/courier |
| `Fps`, `NetPanel` | FPS; `F1` (`netinfo`) per-slot RTT/relay/stall/tick rate |
| `Tally`, `Build` (5 panels), `Version` | Salvage/botnet/kills, teammate strip, weapons |
| `EdgePips`, `WireframeRadar` | Off-screen arrows; bottom-right radar |
| `Tip` | First-run micro-tip strip |

Named children are runtime contracts (`test_hud`); nodes and text are cached/dirty-checked.

### Offers

- `level_up_offered` passes `[module, targets, rarity]` (2-element form defaults to STANDARD).
- Rarity borders (cyan OVERCLOCKED, gold ZERO-DAY); `RecipeTable.card_badge` line (`[ROW N]` when several targets); `_preview_text` compiles a temporary `Loadout` (shows overflow salvage).
- Per-card Banish, Reroll (free/paid), Decline (`"Draft cards"` on a round fusion). `_refresh_offer_affordability` keeps running while paused.
- Recipe panel marks constituents at rank 3; `[READY]` only when one row passes `lo.can_fuse()`.
- Shortcuts: `reroll` / `banish` actions, edge-gated (`_shortcut_edge`) because they sit on analog triggers.
- `_set_title(kind)` builds the legend from `InputPrompts`; `_sync_prompts` rewrites on device change.

### Pause, peek, tips, end

- Pause panel: focusable resume/abandon/settings + opaque `RunInspector`. Closing settings calls `run.refresh_comfort_prefs()`.
- Quick-Peek: hold `peek` for a translucent `RunInspector`; neither pause flag is touched.
- Tips: `queue_tip(id, urgent)`; marked seen when SHOWN; `tips_enabled` false when headless; none in sandbox.
- `radar` action toggles the radar and persists `show_radar`.
- `_on_end`: SEC/TURBO badge, final build, per-exploit damage/DPS/kills/flips table.

## `scripts/ui/` modules

| File / class | Role |
|---|---|
| `input_prompts.gd` `InputPrompts` | Pure. `DeviceKind {KB_MOUSE, XBOX, PLAYSTATION, GENERIC}`; `observe(event, joy_name)`, `label`, `hint`, `footer`; static device survives scene swaps; ASCII labels |
| `micro_tips.gd` `MicroTips` | Pure registry: `bare_weapon`, `draft_basics`, `corruption_flip`, `fusion_ready`, `boss_objective`; seen list is `SaveGame`'s |
| `edge_pips.gd` `EdgePips` | `MAX_PIPS 8` arrows: teleporter, boss, spires, courier, chests, ops, teammates (downed flash); `compute_edge_pip`, `keep_out`; its `boss_pos`/`ops_active`/`teleporter_live` helpers are shared with the radar |
| `wireframe_radar.gd` `WireframeRadar` | 164×104 iso minimap; walls cached per terrain, collapse resampled every 0.2 s, live blips |
| `run_inspector.gd` `RunInspector` | 3 columns: build + stats; fusion radar (`RecipeTable.radar_entries`, unreachable recipes hidden, `MAX_RADAR_ROWS 8`); party (solo: Program/effects). No focus, no sim writes; refresh 0.25 s; `set_peek_mode` |
| `sandbox_drawer.gd` `SandboxDrawer` | DPS readout, dummy/wave spawners, program switch, 5-row editor, fuse. Unfocusable until engaged with `recipes`; `cancel` releases |
| `crt_overlay.gd` (autoload, layer 100) | `apply_intensity(crt_intensity)`; 0 hides the layer |
| `terminal_style.gd`, `hud_chrome.gd` | `TerminalStyle` theme/mono font, `HudChrome` |

## InputMap (`project.godot`)

| Action(s) | Keyboard / pad |
|---|---|
| `move_*` / `aim_*` | WASD, arrows, left stick, D-pad / right stick |
| `confirm`, `cancel` (+ `ui_accept`, `ui_cancel`) | Enter, Space / A · Esc / B |
| `skill` | Space, Shift, E / LB, RB, X |
| `reroll`, `banish` | F / LT · X / RT |
| `peek`, `radar` | Tab / View · M / R3 |
| `recipes`, `restart`, `pause`, `netinfo` | R / Y · R / X · — / Start · F1 |

## `scripts/meta/meta_screen.gd` & `settings_panel.gd`

- **Hub:** Program, TURBO, SEC, start, multiplayer, upgrades, `CODEX (X/20)`, **TEST BENCH** (`_start_test_bench`, disabled while linked), settings, exit.
- **Fusion Codex:** scrollable list of all 20 recipes; discovered show constituents, others `??? [LOCKED]` with a vector hint.
- **Gamepad:** explicit focus grid (`_wire_rows`); modals disable focus below them and restore it; codex scrolls with up/down; footer hint follows the device.
- **Shop:** 10 buff rows; ids must exist in `SaveGame._default()["buffs"]`.
- **Lobby:** shared TURBO/SEC (host), per-peer ms + `[direct]`/`[relay]`.
- **SettingsPanel** (hub and pause, two columns, own focus loop): volumes, shake, damage numbers, fullscreen · aim mode, CRT intensity, hit-flash intensity, co-op ally FX, show radar, reset tips. `apply()` pushes audio, CRT and window mode.
- **Updater UI:** modal defaults focus to "not now"; `_move_to_applications` shell-quotes the source and strips quarantine; `packaging/updater/windows.ps1` swaps with rollback.
- Menu audio: see `audio.md`.

## World rendering

| Piece | Notes |
|---|---|
| `scripts/run/subnet_palette.gd` | Per-subnet scenery colours via `SubnetPalette.for_subnet(n)`; used by `backdrop.gd`, `props.gd`, `zone_panels.gd` (`frame_tint`), `run._draw_chunk`. Entities, hazards and gameplay signals keep one colour everywhere |
| `run.gd` MultiMeshes (4) | Enemies (corruption/frost/flash tint), projectiles (allies dimmed by `ally_fx_opacity`), tiered shards, botnet |
| `_clarity` canvas (`CLARITY_Z`) | `_draw_clarity`: hostile shots, local hitbox ring, facing chevron, skill-cooldown arc + ready pulse, hit-direction arcs |
| Camera | `ZOOM_NORMAL 1.15` → `ZOOM_WIDE` (×0.9) for boss/collapse |
| `flash_intensity` | Scales damage vignette and enemy hit flash |
| Other | `teleporter.gd`, `_depth_sort`, `shaders/glyph.gdshader`, `shaders/circuit.gdshader`, `shaders/damage_vignette.gdshader` |

Branding: `packaging/icon.{svg,png,icns,ico}`, `packaging/logo_splash.png` (`tools/generate_logo.py`).

## Tooling and validation

- `tools/run_tests.sh`: 79 functional suites + `perf_milestone0` (80 runs).
- UI suites: `test_cards_keyboard`, `test_input`, `test_input_prompts`, `test_hud`, `test_tactical_hud`, `test_run_inspector`, `test_wave2_ui`, `test_sandbox_and_juice`, `test_subnet_palette`, `test_prefs`, `test_meta`, `test_meta_layout`, `test_settings_overlay`, `test_draw_order`.
- Windowed probes `tools/shot_*.gd`; also `tools/fps_probe.gd`, `tools/build_manual.py`, `tools/render_music.py`.
