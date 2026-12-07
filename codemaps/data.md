> Generated: 2026-12-07 | Token-lean format for LLM context

# Data tables and persistence

Registries are **defined in code, not scanned from `.tres`** (exported builds convert
text resources to binary, which would empty a directory scan).

## `data/enemy_table.gd` — `EnemyTable`

`enum Behaviour { CHASE, CHARGER, FLANKER, SUPPORT, AMBUSHER, RANGED, COURIER }`.
**16 rows (0–15).** Boss identity resolves exclusively through `BOSS_IDS = [&"sentinel_array", &"worm_exe_segment", &"root_cause"]`,
`index_of(id)`, and `boss_index(subnet)`.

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
| 8–11 | `fork_bomb` / `packet_filter` / `null_ptr` / `kernel_panic` | 10–13 | 170–260 | 40–104 | 90–120 | 14–22 | 12–16 | minibosses |
| 12 | **root_cause** (Subnet 3 boss) | 3 | 550 | 46 | 1e18 | 22 | 0 | AMBUSHER |
| 13 | **sentinel_array** (Subnet 1 boss) | 18 | 550 | 50 | 1e18 | 22 | 0 | CHASE |
| 14 | **worm_exe_segment** (Subnet 2 boss) | 19 | 80 | 105 | 1e18 | 14 | 0 | CHASE |
| 15 | **data_courier** (treasure enemy) | 15 | 45 | 145 | 1e18 | 0 | 10 | COURIER |

## `data/module_table.gd` — `ModuleTable`

30 modules (8 VECTOR / 7 TRIGGER / 15 PAYLOAD); 11 ship locked, 19 unlocked at start.
`LOCKED = [beam, on_damage_taken, worm, landmine, mirror, checksum, on_low_integrity, on_flip, on_level_up, heap_spray, tarpit]`.

- **VECTOR (8):** `broadcast` (dmg 3.5, r 90, cd 0.85), `packet` (dmg 6, spd 420, cd 0.5, travel 640, nearest in `VIEW_RANGE`), `chain` (dmg 5, chain 2, r 170, cd 0.9), `beam` (locked, dmg 3.5, pierce 3, r 240, cd 0.6), `spike` (dmg 9, r 150, cd 0.75), `landmine` (locked, dmg 16, r 130, cd 1.9), `bounce` (dmg 1.4, r 150, cd 1.5, kb 320), `mirror` (locked, dmg 4, r 90, cd 2.2, orbit 3).
- **TRIGGER (7):** `interval` (1.00), `on_kill` (0.70, dmg 3), `on_hit` (0.62, dmg 1), `on_damage_taken` (locked, 0.90, burst 3, dmg 8, r 40), `on_low_integrity` (locked, 1.00, burst 5, dmg 6), `on_flip` (locked, 0.74, corr 2), `on_level_up` (locked, 1.00, burst 8).
- **PAYLOAD (15):** `buffer_overflow` (dmg 5.5), `fork_bomb` (dmg 4, r 60), `corrupt` (corr 4), `keylog` (lifesteal 0.4), `worm` (locked, corr 2, chain 1), `botnet_expand` (cap 2), `overclock` (dmg 2, shield 12 / 1.6 s), `harden` (ward_armor 1.2 / 2 s), `sandbox` (ward_defense 10 / 3 s), `nice` (ward_clock_speed 12 / 1.5 s), `bitmask` (pierce 1), `race_condition` (shield 10 / 0.9 s), `heap_spray` (locked, chain 1, r 30), `tarpit` (locked, slow 0.35 / 1.5 s), `checksum` (locked, shield 26 / 2.6 s).

## `data/program_table.gd` & `data/route_table.gd`

`ProgramTable` (`IDS`, `NAMES`, `DETAILS`, `VECTORS`, `SKILL_NAMES`, `SKILL_COOLDOWNS`, `SKILL_DETAILS`, `PASSIVE_DETAILS`, `skill_name()`, `skill_cooldown()`, `apply_sheet()`):

| Program | Starter | Active Skill (CD) | Passive & Sheet Sidegrade |
|---|---|---|---|
| `operator` | `packet` | `OVERCLOCK` (8.0 s) — 2.5 s 1.6× fire surge | `+1` free reroll, `+10%` XP gain |
| `ghost` | `spike` | `PHASE BLINK` (4.5 s) — 0.22 s 3.2× dash + i-frames | `+20%` dmg moving · move ×1.20, HP ×0.80 |
| `bulwark` | `broadcast` | `KINETIC SLAM` (7.0 s) — 180 px slam + 24 shield | shield reflect `18×subnet` · move ×0.85, HP ×1.25 |
| `virus` | `chain`+`corrupt` | `CORRUPT PULSE` (7.5 s) — 220 px corr + `+3 s` botnet | `+4` botnet cap, 110 px corr aura · atk ×0.80, HP ×0.85 |

`RouteTable` (**7 next-subnet packages**, 3 offered per vote; replace rather than stack):
0. `Swarm Exchange` (rate ×1.25, reg HP ×0.85, +1 shard) · 1. `Armored Archive` (rate ×0.85, reg HP ×1.25, +150 boss salvage) · 2. `Corrupted Relay` (rate ×1.15, corr ×0.75, +4 botnet cap) · 3. `Thermal Overflow` (`HOT`, 12 extra panels, +150) · 4. `Hunter Protocol` (every 3rd enemy tracer, +150) · 5. `Early Interrupt` (first miniboss 55 s, +150) · 6. `Compressed Core` (`COMPACT`, ~40% less ground, +150).

## `data/session_rules.gd` — `SessionRules`

- `PROTOCOL = 10` (8: OfferManager/rarities/reroll/banish; 9: `FLAG_SKILL` wire bit; 10: Turbo, Security Levels, `ArenaCaches`, wave events). `SNAPSHOT_VERSION = 7`; `RELAY_PROTOCOL = 2`.
- **Turbo:** `TURBO_SUBNET_SECONDS = 180.0`, `TURBO_RATE_MULT = 1.35`, `TURBO_XP_BONUS = 8` twentieths, `TURBO_MINIBOSS_TIMES = [45, 90, 130, 160]`.
- **Security Levels (`MAX_SECURITY = 5`):** 9 pure clamped helpers (`security_hp_mult` 1.0→1.35, `security_rate_mult` 1.0→1.30, `security_speed_mult` 1.0→1.14, `security_boss_hp_mult` 1.0→1.40, `security_dmg_mult` 1.0→1.30, `security_salvage_mult` 1.0→2.25, `security_collapse_seconds` 75/60, `security_miniboss_advance` 0/10, `security_cache_count` 10/6).

## `scripts/meta/save_game.gd` — `SaveGame`

`VERSION = 3`. Static `_cache`; `use_fresh_state()` / `use_test_paths()`. Older saves overlay cleanly onto `_default()` without migration; legacy `"cooling"` migrates automatically into `"draft_control"` (dropping `"cooling"`) in both `_sanitise()` and `sanitise_session_counters()`.

```json
{ "version": 3, "salvage": 0, "kills": 0, "flips": 0, "unlocked": [],
  "discovered_fusions": [], "seen_tips": [], "max_security": 0,
  "buffs": { "cpu_cycles": 0, "draft_control": 0, "memory": 0, "firewall": 0, "encryption": 0,
             "bus_speed": 0, "addressing": 0, "bandwidth": 0, "overclock_xp": 0, "branch_predict": 0 },
  "prefs": { "volume_master": 0.8, "volume_sfx": 0.8, "volume_music": 0.5, "shake": 1.0,
             "damage_numbers": 1.0, "fullscreen": 1.0, "turbo": 0.0, "security_level": 0.0,
             "aim_mode": 0.0, "crt_intensity": 1.0, "flash_intensity": 1.0,
             "ally_fx_opacity": 0.65, "show_radar": 1.0,
             "display_name": "", "program": "operator", "last_address": "127.0.0.1" } }
```

| Comfort pref (`PREF_RANGES`) | Range | Meaning |
|---|---|---|
| `aim_mode` | 0..1 | 0 manual, 1 Auto-Nearest (`AUTO_AIM_RANGE` 900; shapes only the staged record) |
| `crt_intensity`, `flash_intensity` | 0..1 | CRT overlay; vignette + enemy hit flash |
| `ally_fx_opacity` | 0.25..1 | Teammate projectiles/trails |
| `show_radar`, `fullscreen` | 0..1 | Toggles |

- **Tips:** `tip_seen(id)`, `mark_tip_seen(id) -> bool` (true only first time), `reset_tips()`; `seen_tips` keeps known `MicroTips` ids, deduplicated.
- **Write hardening:** `buy()` rejects unknown buff ids; `bank()` never decreases salvage/kills/flips; `unlocked` is deduplicated.
- **Test Bench:** writes no progression (`sandbox_mode` gates banking, fusion discovery and win records); preference changes (radar toggle, settings) still save.
- **Hostile-input guards:** `_num(v, fallback)` rejects non-numeric/`null`/`NAN`/`±INF` on every numeric field & both `version` reads; `discovered_fusions` sanitized to unique strings present in `RecipeTable.by_fused_id()`; `max_security` clamped `0..5`; `PREF_RANGES` clamped on write & read; `PREF_STRINGS` sanitized on write & read; future-version backup `p + ".v%d"` respects test paths.
- **Persistent APIs:** `record_fusion(id) -> bool`, `discovered_fusions()`, `max_security()`, `record_win_security(played_level) -> int`, `session_counters()`, `sanitise_session_counters()`.
- **Two stat namespaces (`BUFF_COST_BASE 60`, `STEP 30`, `BUFF_MAX 10`):**
  - `SHEET_EFFECT` (additive, `run.gd` only): `memory` +8 integrity, `firewall` +0.6 armor, `encryption` +6 defense, `bus_speed` +6 clock_speed, `bandwidth` +6 pickup_radius, `overclock_xp` +0.05 xp_gain, `branch_predict` +0.025 crit_chance. (`draft_control` feeds `OfferManager.starting_rerolls`/`starting_banishes`.)
  - `MULT_EFFECT` (`Compiler.build`): `cpu_cycles` +0.04 attack, `addressing` +0.03 reach.
- **Unlock ladder (`MILESTONES`):** Kills (`on_damage_taken` 150, `heap_spray` 200, `on_low_integrity` 300, `beam` 400, `on_level_up` 450, `landmine` 550); Flips (`on_flip` 15, `mirror` 25, `tarpit` 40, `worm` 50, `checksum` 80).
