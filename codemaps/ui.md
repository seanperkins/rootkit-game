> Generated: 2026-11-28 | Token-lean format for LLM context

# UI, rendering and tooling

No image assets or font files. Controls use shared terminal chrome; world
geometry is procedural. Presentation reads simulation state, never owns it.

## `scripts/run/ui.gd` — `CanvasLayer`, HUD and run screens

`bind(run)` builds the UI and connects `level_up_offered → _on_cards`,
`fusion_offered → _on_fusion`, `route_offered → _on_route`, `offer_waiting → _on_waiting`,
`run_ended → _on_end`, `stats_changed → _refresh`, plus the updater signal.

| State | Meaning |
|---|---|
| `_hud`, `_overlay`, `_end`, `_pause_panel`, `_settings`, `_recipes`, `_vignette` | HUD and modal layers |
| `_cards`, `_nav`, `_previews`, `_preview_labels` | Module/route card panels, enabled buttons, aligned resolved preview caches |
| `_col`, `_row`, `_on_decline`, `_nav_held`, `_nav_repeat_left` | Card grid navigation + analog repeat (0.40 s delay, 0.16 s step) |
| `_net_panel`, `_net_text`, `_net_shown` | Network diagnostics (`netinfo` / `F1` in network sessions) |
| `pending_update` | Seeded from `Updater` availability, then updated by `update_ready` |

### HUD blocks & caching

Named children retain their `.name` runtime contracts (`test_hud`), while `_build()`
caches direct node refs and `_dock_slots` so `_refresh()` dirty-checks `.text`, colors,
and `_chrome.queue_redraw()` instead of re-querying or redrawing unchanged frames.
Health/build readouts track `run.local_slot`, not the spectated slot.

| Child | Contents |
|---|---|
| `Status`, `HealthValue` | Integrity/armor/defense/level with segmented health and XP gauges |
| `Centre`, `Clock`, `Alert` | Subnet and timer (switches to escape countdown during collapse) |
| `ObjectivePanel`, `Objective` | Program, active route, job/archive/teleporter direction, distance and progress |
| `Fps` | `Engine.get_frames_per_second()` (warning below 55; rendered FPS, not tick rate) |
| `Tally` | Salvage, botnet, local kills/flips, stall/recovery/reconnect notices, teammate strip |
| `Build` (5 weapon panels) | Vector/rank, modules, rearm/inert status, damage/cooldown; clipped labels keep tooltips |
| `Version` | `BuildInfo.display_version()` and update availability |

- **Network panel:** Per-slot RTT, relay-vs-punched path, receive rates, stall %, packet/record
  counters and live consumed-tick rate (presentation-only sampling).
- **`_on_end`:** Hides sub-overlays (`_recipes`, `_pause_panel`, `_settings`), clears `user_paused`,
  and renders outcome, subnet, time, rewards and the actual exploit list.

### Offers & resolved previews

- **Level-up cards:** One card per offered module; fixed VECTOR/TRIGGER/PAYLOAD column;
  `Loadout.MAX_EXPLOITS` placement buttons (`^` rank up, `+` empty, `x` replace, `*` new).
  `_preview_text` clones the row into a temporary `Loadout` and runs `compile_all()` once
  at card construction (never per frame, never duplicating compiler math). `INTERVAL` says
  `every`; event triggers say `at most every`. `PREVIEW_MAX_LINES = 9`, `PREVIEW_LINE_H = 17`
  scrolling box. Shared decline stages +25 salvage (+50 on null-module fallback).
  `_show_cards()` and `_on_fusion()` share `_clear_offer_cards()`.
- **Route vote overlay:** `route_offered` presents 3 of 7 `RouteTable` packages with risk/reward
  and compiled-party affinity; votes stage `run.choose_route`; multiplayer shows auto-vote deadline.
- **Input isolation:** `_input()` uses actions (`move_*`, `confirm`, `cancel`, `pause`, `recipes`,
  `restart`, `netinfo`) and prevents `_recipes`/`_pause_panel`/`_settings`/`_end` keys from
  bleeding through into a hidden `_overlay`. Without an offer, `confirm` calls `run.cycle_spectate()`.

## `scripts/meta/settings_panel.gd` — shared `SettingsPanel`

Overlay shared by hub and pause. Rows: master/SFX/music volume (0.1), shake (0.25),
damage numbers (toggle). `_ready()` calls `apply()` so saved `volume_master` applies at
startup. `_nudge` calls `SaveGame.set_pref`, saves and refreshes; closing copies shake/damage
prefs into the live run.

## `scripts/meta/meta_screen.gd` — hub, shop, multiplayer, updater UI

Hub entries: Start New Run, disabled Continue Run (no mid-run checkpoint), Multiplayer,
Upgrades, Settings, Exit. `_program_select` (`OptionButton`) persists sanitized `program`
preference and freezes while connected. Native `ui_accept`/`ui_cancel` drive controls;
`_input` routes cancel to the top layer.

- **Shop:** Bounded `ScrollContainer` (680×240) for 8 upgrade rows (`cpu_cycles` attack ×1.04;
  `cooling`/`bus_speed` move speed +6; `memory` integrity +8; `firewall` armor +0.6;
  `encryption` defense +6; `addressing` range ×1.03; `bandwidth` pickup +6). Unlock text reads
  `SaveGame.milestone_text` (`UNLOCK_ROWS = 2` + summary). Every `BUFFS` id must exist in `SaveGame`.
- **Multiplayer:** Handle, room-code/address, Host, Host LAN, Join, Leave, Start. Menu owns
  `NetworkSession` + `Transport` until `_launch_session` reparents it into `run`. Lobby
  disconnects flush `REFUSED` and call `_transport.drop_peer(peer)`.
- **Updates:** Guards missing `/root/Updater` autoload; `_on_update_failed()`/`_on_update_ready()`
  re-enable install buttons; `_move_to_applications()` single-quote escapes `src`, replaces
  `/Applications/ROOTKIT.app`, and strips quarantine without writing to a read-only
  AppTranslocation mount. `packaging/updater/windows.ps1` stages outside `$Target` with rollback.

## Shared chrome — `scripts/ui/`

- `TerminalStyle`: cached theme/`SystemFont` (SF Mono → Menlo → Consolas → DejaVu Sans Mono → monospace), `panel_style`, `build_theme`.
- `HudChrome`: framed panels and segmented health/XP gauges.
- `CRTOverlay`: autoload `CanvasLayer` at layer 100.
- `shaders/damage_vignette.gdshader`: edge damage shading behind HUD.

## World rendering

| Source | Responsibility |
|---|---|
| `scripts/run/backdrop.gd` | Isometric lattice and arena shell (`STEP = Terrain.TILE`, slab depth 30) |
| `scripts/run/props.gd` | Walls, rails, objective block (`draw_box`, wall height 26, post height 78, alpha 0.6) |
| `scripts/run/zone_panels.gd` | Hazard/slow/corruption floor panels; `_panel_visual(rect, kind, index=-1)` caches visuals by rect index |
| `scripts/run/teleporter.gd` | Transfer pad, `_hologram` (`z_index = 9`), beam columns, hidden archive floor & reward beacon |
| `scripts/run/run.gd` | Four `MultiMeshInstance2D` (enemies, projectiles, shards, botnet), `_depth_sort` (`DEPTH_BANDS 192`), procedural FX |
| `shaders/glyph.gdshader` | `render_mode unshaded;`, vertex-hoisted trig/pulse (`v_anim`), guarded contact-shadow SDF, procedural sprites |

`_snapshot_render_state` runs above the world guard so paused entities do not interpolate.
`PROPS_Z = 8` separates floor entities from standing obstacles. Presentation FX aging stays out of the state hash.

## Tooling and validation

| Tool/suite | Purpose |
|---|---|
| `tools/run_tests.sh` | Runs suites and fails on stderr `SCRIPT ERROR`/`Parse Error` regardless of `PASS` |
| `test_cards_keyboard`, `test_input`, `test_hud` | Card navigation/actions and HUD contracts |
| `test_meta_layout`, `test_settings_overlay`, `test_draw_order` | Menu geometry, settings overlay and world layering |
| `tools/shot_*.gd` | Windowed screenshots (cannot run `--headless`) |
| `tools/fps_probe.gd`, `tools/fps_collapse.gd` | Interactive frame-time probes |
| `tools/build_manual.py` | Generates `site/index.html` |
