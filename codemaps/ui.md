> Generated: 2026-12-03 | Token-lean format for LLM context

# UI, rendering and tooling

No image assets or font files. Controls use shared terminal chrome; world
geometry is procedural. Presentation reads simulation state, never owns it.

## `scripts/run/ui.gd` — `CanvasLayer`, HUD and run screens

`bind(run)` connects `level_up_offered`, `fusion_offered`, `route_offered`,
`offer_waiting`, `run_ended`, `stats_changed`, `fusion_compiled`, `chest_opened`,
`theatre_alert`, and updater availability.

### HUD blocks & caching

Named children retain `.name` runtime contracts (`test_hud`), while `_build()` caches node
refs and `_dock_slots` with dirty-checked `.text`, colors, and `_chrome.queue_redraw()`.
Health/build/skill readouts track `run.local_slot`, not the spectated slot.

| Child | Contents |
|---|---|
| `Status`, `HealthValue`, `Skill` | Integrity/armor/defense/level + health/XP gauges + `[SPACE/SHIFT] <SKILL>: READY / ACTIVE / %.1fs` |
| `Centre`, `Clock`, `Alert` | Subnet, timer (Turbo 3m / standard 5m / collapse escape), brief alerts (`FUSION COMPILED`, `CACHE CRACKED`, wave theatre) |
| `ObjectivePanel`, `Objective` | Program, active route, `SEC <N>` / `TURBO` tags, job/archive/teleporter & live `COURIER <dir> <dist>m` indicator |
| `Fps`, `NetPanel` | Rendered FPS + toggleable (`F1`/`netinfo`) per-slot RTT/relay/stall/tick-rate diagnostics |
| `Tally`, `Build` (5 panels), `Version` | Salvage, botnet, kills/flips, notices, teammate strip, 5 weapon panels, `BuildInfo.display_version()` |

### Offers, rarities, inline recipe badges & controls

- **Rarities & borders:** `level_up_offered` passes `[module, targets, rarity]` (2-element fallback defaults `STANDARD = 0`). `_card_borders: Array[Color]` stores per-card border hues (`RARE (1)`: cyan `[OVERCLOCKED +2]`, `EPIC (2)`: gold `[ZERO-DAY +3]`), preserved across `_apply_highlight()`.
- **Inline recipe badges:** Renders `RecipeTable.card_badge(lo, m, rank_delta)` beneath card title (`FUSION READY`, `COMPLETES`, `RECIPE 2/3`), including 1-based `[ROW N]` when `targets.size() > 1`.
- **Resolved previews:** `_preview_text(m, target, rank_delta)` clones the target row, calls `Loadout.place_at(..., rank_delta)` on a temporary `Loadout`, and appends `Overflow: +<N> salvage` when `overflow > 0`.
- **Reroll & Banish:** Per-card `Banish (N)` footer button (`OfferManager.is_banishable_code`) calls `run.banish_card(i)`; bottom bar holds `Reroll (N free)` / `Reroll (<cost> salvage)` (checked against `run.spendable_salvage()`) calling `run.reroll_offer()` beside `Decline`. `_refresh_offer_affordability()` runs in both `_refresh()` and `_process()` while `_overlay.visible` (even when `run.paused`).
- **Round fusion button & Recipe panel:** Shared decline button updates both `.text` and `"base"` metadata (`"Draft cards"` on level-round `FUSION`, `"Decline (+25 salvage)"` on Block fusion and normal drafts). Recipe panel marks constituents at `Exploit.FUSION_MIN_RANK` (3) and derives `[READY]` strictly from single-row `lo.can_fuse()`.

### End-of-run DPS breakdown (`_on_end`)
- Hides sub-overlays, clears `user_paused`, displays `[SEC <N> / TURBO]` badge, final build, and **per-exploit breakdown table** (`run.exploit_report(local_slot)`): weapon name/rank, proportional ASCII share bar, total damage, DPS, kills, and flips fitting cleanly within `1280×720`.

## `scripts/meta/meta_screen.gd` & `settings_panel.gd`

- **Hub:** Program selector (starter + active skill + passive details), **`TURBO`** toggle, **`SEC`** level selector (`0..max_security`), Start New Run, disabled Continue Run, Multiplayer, Upgrades, **`CODEX (X/20)`**, Settings, Exit.
- **Shop (10 rows in `ScrollContainer`):** `cpu_cycles`, `draft_control` (replaces `cooling`), `memory`, `firewall`, `encryption`, `bus_speed`, `addressing`, `bandwidth`, `overclock_xp`, `branch_predict`. Every `BUFFS` id matches `SaveGame._default()["buffs"]`.
- **Fusion Codex overlay:** Scrollable list of all 20 recipes showing discovered recipes (constituents + stats) vs `??? [LOCKED]` with vector hints; Back/Cancel returns to Hub.
- **Menu audio:** Loops `audio/music/hub_ambient.ogg` on `"Music"` bus (open LPF) and plays `ui_hover`/`ui_click`/`ui_buy`/`ui_error` via `_ui_sfx` on `"SFX"` bus.
- **SettingsPanel:** Shared by Hub and Pause; `_ready()` calls `apply()` so saved `volume_master` applies at boot.
- **Multiplayer & Updater:** Lobby shares `TURBO`/`SEC` (host-controlled), flushes `REFUSED` + `drop_peer` on disconnect; `_move_to_applications` single-quote escapes `src` and strips quarantine; `packaging/updater/windows.ps1` stages with rollback.

## Shared chrome & World rendering

- `scripts/ui/`: `TerminalStyle` (cached `SystemFont`), `HudChrome`, `CRTOverlay` (autoload layer 100), `shaders/damage_vignette.gdshader`.
- `scripts/run/`: `backdrop.gd`, `props.gd`, `zone_panels.gd` (rect-index visual cache), `teleporter.gd` (`_hologram` z=9 + archive floor/beacon), `run.gd` (4 `MultiMeshInstance2D` incl. cyan/gold tiered shards, `_depth_sort` `DEPTH_BANDS 192`, procedural caches/pickups/chests/FX), `shaders/glyph.gdshader` (`render_mode unshaded;`, vertex-hoisted `v_anim`).

## Tooling and validation

- `tools/run_tests.sh`: 72 functional suites + `perf_milestone0` (73 runs); fails on stderr `SCRIPT ERROR`/`Parse Error`.
- UI suites: `test_cards_keyboard`, `test_input`, `test_hud`, `test_meta`, `test_meta_layout`, `test_settings_overlay`, `test_draw_order`, `test_audio_mix`.
- Windowed probes: `tools/shot_*.gd` (cannot run `--headless`), `tools/fps_probe.gd`, `tools/build_manual.py`, `tools/render_music.py`.
