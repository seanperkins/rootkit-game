# Milestone 1: Draft, Rarity & Fusion Overhaul — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use ml:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Deliver lower-friction, higher-payoff fusions (rank 3+, +25% DPS spike, inline recipe badges, fanfare), deterministic card rarities (`+1/+2/+3` ranks with overflow salvage rebate), Reroll/Banish controls, a pure `OfferManager` subsystem, and upgraded meta-shop buffs (`draft_control` replacing `cooling`, plus `overclock_xp`).

**Architecture:** Extract offer lifecycle, rarity rolling, reroll/banish validation, and round membership out of `scripts/run/run.gd` into pure `scripts/run/offer_manager.gd` (`RefCounted`), registered in `STATE_FIELDS` and `tests/test_manifest.gd`. Pure build/data/save/synth changes land first in disjoint files, followed by `run.gd` lockstep/snapshot/XP/fanfare integration and `ui.gd` card/recipe-panel upgrades.

**Tech Stack:** Godot 4.7, GDScript, pure `RefCounted`/`Resource` layers, deterministic 60 Hz lockstep, headless test runner (`tools/run_tests.sh`).

**Spec:** `docs/superpowers/specs/2026-12-02-draft-rarity-fusion-design.md`

## Global Constraints

- Pure layers (`scripts/build/`, `scripts/run/offer_manager.gd`, `scripts/audio/synth.gd`) touch no scene tree or engine singletons beyond `Resource`/`RefCounted`.
- All simulation state in `offer_manager.gd` and `run.gd` is classified in `STATE_FIELDS` or `NOT_IN_MANIFEST` (`test_manifest` fails on unclassified vars).
- `SessionRules.PROTOCOL = 8`, `SessionRules.SNAPSHOT_VERSION = 5`; wire `INPUT` remains 28 bytes (`Vector3i(card, target, seq)`).
- No image assets, no font files, no `Area2D`; all verification runs through `tools/run_tests.sh` (fails on any `SCRIPT ERROR` / `Parse Error`).
- `SaveGame` remains `VERSION = 3`; legacy `"cooling"` migrates cleanly into `"draft_control"` via `_sanitise()` and `sanitise_session_counters()`.

## Review Focus

- Declining a level-round `FUSION` (`in_round == true`) must convert in-place into a normal `OfferKind.LEVEL` draw (never closing the round for salvage or locking the player out of drafts) — pinned in Task 3 & Task 4.
- Paid rerolls must spend only unbanked run salvage (`spendable_salvage() = maxi(0, salvage - max_banked_watermark)`) so `save.json` is never debited on a later clear or loss — pinned in Task 4.
- Queued offers promoted after a same-tick Block fusion or banish must revalidate against live loadout/banishes and mode-aware `RANK_ONLY` eligibility — pinned in Task 3 & Task 4.
- Hostile snapshots with unheld/locked/duplicate/banished open cards, `seq != candidate_seq[s]`, `deadline == -1` on open timed offers, or `_banked.salvage > salvage` must be rejected before mutating state — pinned in Task 4.
- Shared decline button `"base"` metadata and card rarity border colors must survive `_apply_highlight()` / `_mark()` cursor movement — pinned in Task 5.

---

### Task 1: Build Layer, Fusion Spike, Meta-Shop & Synth Fanfare

**Files:**
- Modify: `scripts/build/exploit.gd`
- Modify: `scripts/build/loadout.gd`
- Modify: `scripts/build/player_stats.gd`
- Modify: `data/recipe_table.gd`
- Modify: `data/session_rules.gd`
- Modify: `scripts/meta/save_game.gd`
- Modify: `scripts/meta/meta_screen.gd`
- Modify: `scripts/audio/synth.gd`
- Test: `tests/test_fusion.gd`, `tests/test_multipliers.gd`, `tests/test_prefs.gd`, `tests/test_meta.gd`, `tests/test_meta_layout.gd`, `tests/test_synth.gd`

**Interfaces:**
- Produces:
  - `Exploit.FUSION_MIN_RANK := 3`, `Exploit.is_fusion_ready(min_rank: int = FUSION_MIN_RANK) -> bool`
  - `Loadout.can_fuse(exploit_index: int, fused: Module) -> bool` (enforces `is_fusion_ready()`, exact `RecipeTable.match_exploit(ex).fused.id == fused.id`, auto-fire survival, uniqueness)
  - `Loadout.place_at(m: Module, exploit_index: int, slot_index: int, rank_delta: int = 1) -> int` (returns overflow ranks past `m.max_rank`)
  - `RecipeTable.card_badge(lo: Loadout, m: Module, rank_delta: int = 1) -> Dictionary` (`{&"kind": &"ready"|&"completes"|&"progress", &"fused": String, &"row": int, ...}`)
  - `PlayerStats.BASE[&"xp_gain"] = 1.0`
  - `SaveGame._default()["buffs"]` with `"draft_control"` (replacing `"cooling"`, auto-migrated in `_sanitise` and `sanitise_session_counters`) and `"overclock_xp"` (`SHEET_EFFECT[&"overclock_xp"] = {&"xp_gain": 0.05}`)
  - `SessionRules.PROTOCOL := 8`, `SessionRules.SNAPSHOT_VERSION := 5`
  - `Synth.EVENTS`: `"fusion_complete"`, `"card_rare"`, `"card_epic"` (6 distinct variants each)

- [ ] **Step 1: Write failing tests across `test_fusion.gd`, `test_multipliers.gd`, `test_prefs.gd`, `test_meta.gd`, `test_synth.gd`**
  - `test_fusion.gd`: assert rank-3 triple passes `is_fusion_ready()` and `can_fuse()`, rank-2 fails, mismatched `fused` module fails `can_fuse()`, strict `fdps >= tdps * 1.25` for all 20 recipes, `place_at(..., 3)` returns overflow count on rank-4 module, and `RecipeTable.card_badge()` returns `&"ready"`, `&"completes"`, `&"progress"`, and `{}` in priority order.
  - `test_multipliers.gd`: move movement check from `cooling` to `bus_speed`; assert `overclock_xp` rank 10 adds `+0.50` to `xp_gain` (`1.50` total).
  - `test_prefs.gd` & `test_meta.gd`: assert legacy save JSON with `{"buffs": {"cooling": 4}}` migrates to `draft_control == 4` and drops `cooling`, both in `load_state()` and `sanitise_session_counters()`, and `meta_screen.BUFFS` has 9 entries matching `SaveGame._default()["buffs"]`.
  - `test_synth.gd`: verify `"fusion_complete"`, `"card_rare"`, `"card_epic"` build 6 distinct variants.

- [ ] **Step 2: Run focused suites to confirm failure**
  - Run: `tools/run_tests.sh test_fusion test_multipliers test_prefs test_meta test_meta_layout test_synth`
  - Expected: FAIL on new assertions.

- [ ] **Step 3: Implement build, recipe, session rules, save/shop, and synth changes**
  - `exploit.gd`: add `FUSION_MIN_RANK := 3` and `is_fusion_ready(min_rank := FUSION_MIN_RANK) -> bool` checking `not head_is_fused()`, all 3 slots non-null, and every equipped rank `>= min_rank`.
  - `loadout.gd`: update `can_fuse()` to check `ex.is_fusion_ready()` AND `var rec := RecipeTable.match_exploit(ex); if rec == null or rec.fused.id != fused.id: return false`; extend `place_at(m, ei, si, rank_delta := 1) -> int` returning overflow past `m.max_rank`.
  - `recipe_table.gd`: bump each fused module's base `damage` rounded up to next `0.5` (`ceil(needed * 2.0) / 2.0`) so every recipe satisfies `fdps >= tdps * 1.25` (and recipes already above `1.25×` get `ceil(damage * 1.25 * 2.0) / 2.0`); add `card_badge(lo, m, rank_delta := 1) -> Dictionary`.
  - `player_stats.gd`: add `&"xp_gain": 1.0` to `BASE`.
  - `save_game.gd` & `meta_screen.gd`: replace `"cooling"` with `"draft_control"`, add `"overclock_xp"` (`SHEET_EFFECT[&"overclock_xp"] = {&"xp_gain": 0.05}`), migrate legacy `"cooling"` into `"draft_control"` in `_sanitise()` and `sanitise_session_counters()`, and update `meta_screen.BUFFS` (9 rows).
  - `session_rules.gd`: bump `PROTOCOL := 8` and `SNAPSHOT_VERSION := 5` with changelog comments.
  - `synth.gd`: add `"fusion_complete"`, `"card_rare"`, `"card_epic"` specs from spec §4.2.

- [ ] **Step 4: Run focused suites to verify pass**
  - Run: `tools/run_tests.sh test_fusion test_multipliers test_prefs test_meta test_meta_layout test_synth test_build test_slots`
  - Expected: PASS (zero script errors).

- [ ] **Step 5: Commit Task 1**
  - Commit all modified files in Task 1 with `feat: lower fusion gate, add +25% spike, rarity placement, and shop buffs`.

---

### Task 2: Pure `OfferManager` Subsystem (`scripts/run/offer_manager.gd`)

**Files:**
- Create: `scripts/run/offer_manager.gd`
- Test: `tests/test_offer_manager.gd`
- Modify: `tools/run_tests.sh` (register `test_offer_manager`)

**Interfaces:**
- Consumes: `SessionRules.MAX_PLAYERS`, `SaveGame.BUFF_MAX`, `Loadout`, `Module`, `RecipeTable`
- Produces (`class_name OfferManager extends RefCounted`):
  - Enums: `OfferKind { LEVEL, SEEDED, RANK_ONLY, FUSION, ROUTE }`, `CardMode { NORMAL, SEEDED, RANK_ONLY }`, `Rarity { STANDARD, RARE, EPIC }`
  - Constants: `CHOICE_DECLINE := -2`, `CHOICE_REROLL := -3`, `CHOICE_BANISH := -4`, `SALVAGE_CODE := -1`, `FUSED_BASE := -2`, `RARITY_RARE_CHANCE := 0.18`, `RARITY_EPIC_CHANCE := 0.05`, `OVERFLOW_SALVAGE := 20`, `DECLINE_SALVAGE := 25`, `FALLBACK_SALVAGE := 50`, `REROLL_COSTS := [15, 30, 45]`, `BASE_REROLLS := 2`, `BASE_BANISHES := 2`, `TARGETED_ODDS := 0.70`, `SEQ_MAX := 0x3FFFFFFF`, `PAID_REROLL_MAX := 1000`
  - Fields (all `SH` in manifest): `seq: PackedInt32Array`, `open: Array`, `queue: Array`, `round_open: bool`, `rerolls_left: PackedInt32Array`, `banishes_left: PackedInt32Array`, `banished: Array`
  - Pure static helpers:
    - `starting_rerolls(draft_rank: int) -> int`, `starting_banishes(draft_rank: int) -> int`
    - `reroll_cost(paid_rerolls: int) -> int`
    - `is_banishable_code(code: int, module_count: int, recipe_count: int) -> bool`
    - `is_valid_card_code(code: int, module_count: int, recipe_count: int) -> bool`
    - `roll_rarity(code: int, rng: RandomNumberGenerator) -> int`
    - `make_row(kind: int, contents: PackedInt32Array, rarities: PackedInt32Array, in_round: bool = false) -> Dictionary` (`seq = 0`, `paid_rerolls = 0`, `deadline = -1`)
  - Stateful methods:
    - `reset(n: int = SessionRules.MAX_PLAYERS) -> void`
    - `init_slot_charges(slot: int, draft_rank: int) -> void`
    - `allocate_seq(slot: int) -> int` (increments `seq[slot]` capped below `SEQ_MAX`)
    - `open_now(slot: int, row: Dictionary, tick: int, timeout: int) -> void` (allocates fresh `seq`, stamps `deadline`, installs into `open[slot]`)
    - `enqueue(slot: int, row: Dictionary, tick: int, timeout: int) -> bool` (returns `true` if opened immediately, `false` if queued with `seq=0, deadline=-1, paid_rerolls=0`)
    - `is_banished(slot: int, code: int) -> bool`, `add_banish(slot: int, code: int) -> void`
    - `has_any_open(live_mask: PackedByteArray) -> bool`, `has_any_in_round(live_mask: PackedByteArray) -> bool`
    - `encode_rows() -> Array`, `decode_rows(raw: Array) -> void`

- [ ] **Step 1: Write failing pure suite `tests/test_offer_manager.gd`**
  - Test `starting_rerolls`/`starting_banishes` for ranks 0..10 (odd→reroll, even→banish, max 7/7).
  - Test `reroll_cost(0/1/2/5)` returns `15/30/45/45`.
  - Test `is_banishable_code` / `is_valid_card_code` across regular codes (`0..29`), fused codes (`-2..-21`), `-1` salvage, and out-of-range codes.
  - Test `roll_rarity` determinism with fixed `RandomNumberGenerator` and `SALVAGE_CODE` always returning `STANDARD`.
  - Test `enqueue` → `open_now` fresh `seq` allocation, queued `seq == 0` / `deadline == -1` / `paid_rerolls == 0`, `has_any_in_round` counting both `LEVEL` and `FUSION` rows with `in_round == true`, and `encode_rows`/`decode_rows` round-trip.

- [ ] **Step 2: Run suite to confirm failure**
  - Run: `tools/run_tests.sh test_offer_manager`
  - Expected: FAIL (`OfferManager` not found).

- [ ] **Step 3: Implement `scripts/run/offer_manager.gd` and register in `tools/run_tests.sh`**
  - Pure `RefCounted` implementing the exact interface above with zero scene-tree dependencies.

- [ ] **Step 4: Run `test_offer_manager` to verify pass**
  - Run: `tools/run_tests.sh test_offer_manager`
  - Expected: PASS (zero script errors).

- [ ] **Step 5: Commit Task 2**
  - Commit `scripts/run/offer_manager.gd`, `tests/test_offer_manager.gd`, and `tools/run_tests.sh` with `feat: add pure OfferManager subsystem`.

---

### Task 3: Integrate `OfferManager`, XP Gain, Fanfare & Snapshot Validation in `run.gd`

**Files:**
- Modify: `scripts/run/run.gd`
- Modify: `tests/support/multiplayer_harness.gd`, `tests/support/perf_fixture.gd`, `tools/determinism_probe.gd`, `tools/shot_teleporter.gd`
- Test: `tests/test_offers.gd`, `tests/test_manifest.gd`, `tests/test_snapshot_hostile.gd`, `tests/test_parking.gd`, `tests/test_teleporter.gd`, `tests/test_network_expansion.gd`, `tests/test_audio_events.gd`

**Interfaces:**
- Consumes: Task 1 (`Exploit`, `Loadout`, `RecipeTable`, `PlayerStats`, `SaveGame`, `SessionRules`, `Synth`), Task 2 (`OfferManager`)
- Produces (consumed by `ui.gd` in Task 4):
  - `run.offers: OfferManager`
  - `run.spendable_salvage() -> int` (`maxi(0, salvage - max_banked_salvage_across_roster)`)
  - `run.reroll_offer() -> void` (stages `Vector3i(OfferManager.CHOICE_REROLL, -1, open["seq"])`)
  - `run.banish_card(card_index: int) -> void` (stages `Vector3i(OfferManager.CHOICE_BANISH, card_index, open["seq"])`)
  - `run.is_round_fusion_open() -> bool` (true when `offers.open[local_slot]` is `FUSION` with `in_round == true`)
  - `level_up_offered(cards)` emits `[module, targets, rarity]` per card
  - `fusion_offered(matches)` emits `matches` (UI queries `run.is_round_fusion_open()` for button label)
  - `fusion_compiled` alert text via `ui` (or `run.last_fusion_name: String` presentation-only in `NOT_IN_MANIFEST` / signal `fusion_compiled(display_name: String)`)

- [ ] **Step 1: Wire `OfferManager`, `_xp_rem`, `spendable_salvage()`, and fanfare into `run.gd`**
  - Replace `_offer_seq`, `_offer_open`, `_offer_queue`, `_round_open` with `var offers := OfferManager.new()` (keep `OfferKind` / `CardMode` aliases pointing to `OfferManager` enums for minimal caller churn).
  - Register `"offers": "offer_manager"` in `MANIFEST_FILES`, return `offers` in `_manifest_object("offers")`, add `offers` to `NOT_IN_MANIFEST["run"]`, and add the 6 `STATE_FIELDS` entries for `offers` + `["run", "_xp_rem", SH, "", []]`.
  - Initialize per-slot `offers.init_slot_charges(s, draft_rank)` in `_derive_roster()` from sanitized `counters["buffs"]["draft_control"]`.
  - Implement `_eligible_pool_for(lo, unlocked, banished_codes, kind)` and `_eligible_pool(slot, kind)` used uniformly by initial draws, `_promote_next()`, `CHOICE_REROLL`, `CHOICE_BANISH`, `_targeted_module()` (both near-miss and fallback loops!), and open-card snapshot validation.
  - Update `_open_round()` to enroll ALL LIVE slots (`in_round = true`; `FUSION` if fusion-ready else `LEVEL`) BEFORE calling `_settle_offers()`.
  - Update `_promote_next(slot)` to revalidate queued `FUSION` and card offers before `offers.open_now(...)`.
  - Update `_apply_records` to dispatch any `card != -1`; update `_apply_choice`:
    - `FUSION` pick: validate `lo.can_fuse(ex_i, rec.fused)`, call `lo.fuse(...)`, **`_recompile(slot)`**, `hitstop_ticks = maxi(hitstop_ticks, SessionRules.HITSTOP_TICKS)`, `feel.emit("fusion_complete")`, `feel.add_trauma(0.55)`, gold `FxKind.PULSE` + `FxKind.BLAST`, emit `fusion_compiled(rec.fused.display_name)`.
    - `CHOICE_DECLINE` on `FUSION` with `in_round == true`: convert in-place into `OfferKind.LEVEL` keeping `in_round = true`, fresh `seq`, fresh `deadline`, re-emit local offer.
    - `CHOICE_REROLL`: free `rerolls_left[slot]` first (without incrementing `paid_rerolls`), else `spendable_salvage() >= cost`, debit `salvage -= cost`, increment `paid_rerolls`, bump `seq`, redraw from `_eligible_pool`, emit `stats_changed`.
    - `CHOICE_BANISH`: validate `is_banishable_code`, `add_banish`, decrement `banishes_left`, bump `seq`, replace single slot `target` from `_eligible_pool`, emit `stats_changed`.
    - Card pick: pass `rank_delta = rarities[card] + 1` to `lo.place_at`, credit `overflow * OVERFLOW_SALVAGE` to `salvage`.
  - Update `_emit_local_offer()` to pass `[m, targets, rarity]` and emit literal `feel.emit("card_epic")` / `feel.emit("card_rare")` for presentation.
  - Update `_gain_xp(amount, collector := -1)` using exact integer twentieths (`XP_SCALE := 20`, `_xp_rem`), pass `s` at shard pickup (`_gain_xp(1, s)`).
  - Update `_bank_slot()` to clamp `ds := maxi(0, salvage - int(b[&"salvage"]))` and keep `b[&"salvage"] = maxi(int(b[&"salvage"]), salvage)` monotonic.
  - Implement full transactional pre-write snapshot validation & hashing (`_hash_offers`, `_valid_value` for `_xp_rem`, `_banked` watermark `0 <= banked_salvage <= salvage`, bounded counters, exact open `seq == candidate_seq[s]`, timed `deadline`, `in_round`/`round_open`/`pending_levels`/`paused` coherence, open-card `_eligible_pool_for` + no duplicates + `SALVAGE_CODE` `STANDARD` rarity, queued shape/bounds + no duplicates).
  - Migrate all direct `_offer_*` / `_round_open` readers in `tests/support/*`, `tools/*`, and existing test suites.

- [ ] **Step 2: Expand tests (`test_offers.gd`, `test_manifest.gd`, `test_snapshot_hostile.gd`)**
  - Add `"offer_manager": "res://scripts/run/offer_manager.gd"` to `tests/test_manifest.gd`'s `FILES`.
  - Add all new cases from Spec §5: mixed/all-fusion rounds with `pending_levels == 2`, declining level-round fusion into normal draft, same-tick Block+Level promotion repair + host-to-peer snapshot round-trip hash equality, `RANK_ONLY` eligibility across promotion/reroll/banish, banished near-miss falling through to fallback in `_targeted_module()`, campaign banking + unbanked `spendable_salvage()` test across second clear and loss, co-op integer-twentieths XP pickups, and all hostile snapshot rejections.

- [ ] **Step 3: Run focused suites to verify pass**
  - Run: `tools/run_tests.sh test_offer_manager test_offers test_manifest test_snapshot_hostile test_parking test_teleporter test_network_expansion test_audio_events test_fusion test_run`
  - Expected: PASS (zero script errors).

- [ ] **Step 4: Commit Task 3**
  - Commit `run.gd`, harness/tool migrations, and updated tests with `feat: wire OfferManager, rarity/reroll/banish, XP scaling, and snapshot validation`.

---

### Task 4: Offer UI, Rarity Borders, Inline Recipe Badges & Recipe Panel (`scripts/run/ui.gd`)

**Files:**
- Modify: `scripts/run/ui.gd`
- Test: `tests/test_cards_keyboard.gd`, `tests/test_hud.gd`

**Interfaces:**
- Consumes: Task 1 (`Exploit.FUSION_MIN_RANK`, `RecipeTable.card_badge`), Task 2 (`OfferManager`), Task 3 (`run.offers`, `run.spendable_salvage()`, `run.reroll_offer()`, `run.banish_card()`, `run.is_round_fusion_open()`, `fusion_compiled` signal)

- [ ] **Step 1: Write failing UI tests in `tests/test_cards_keyboard.gd`**
  - Test `[module, targets, rarity]` rendering (cyan border for `RARE`, gold for `EPIC`, surviving `_apply_highlight()` movement) and preview `Overflow: +N salvage` text.
  - Test inline recipe badge text (`FUSION READY`, `COMPLETES`, `RECIPE 2/3`) including `[ROW N]` when multiple destinations exist.
  - Test Reroll button label (`Reroll (N free)` → `Reroll (15 salvage)`), Banish button per banishable card (including held fused card, hidden/disabled on salvage card), keyboard/gamepad navigation across rows → Banish → Reroll/Decline, and paused affordability refresh when `salvage` changes while `_overlay.visible`.
  - Test level-round fusion decline button `"base"` metadata reads `Draft cards` (surviving highlight moves) and resets to `Decline (+25 salvage)` on Block fusion and normal draft.
  - Test recipe panel constituent marks use `FUSION_MIN_RANK` (3) and `[READY]` appears only when a single exploit row passes `can_fuse()`, never for a split-row 3/3/3 triple.

- [ ] **Step 2: Run UI suite to confirm failure**
  - Run: `tools/run_tests.sh test_cards_keyboard test_hud`
  - Expected: FAIL on new assertions.

- [ ] **Step 3: Implement `scripts/run/ui.gd` updates**
  - Migrate the 2 `_offer_open` route references to `run.offers.open`.
  - Store `_card_borders: Array[Color]` and preserve rarity hues in `_apply_highlight()`.
  - Render inline `RecipeTable.card_badge(lo, m, rank_delta)` beneath card title; show `[ROW N]` when `targets.size() > 1`; pass `rank_delta` into `_preview_text()` and append `Overflow: +N salvage` when `overflow > 0`.
  - Add per-card `Banish (N)` button (guarded by `OfferManager.is_banishable_code`) and bottom-bar `Reroll` button beside `Decline`; wire keyboard/gamepad navigation and `_refresh_offer_affordability()` in both `_refresh()` and `_process()` whenever `_overlay.visible`.
  - Update shared decline button's `"base"` metadata + `.text` (`Draft cards` for round fusion, `Decline (+25 salvage)` otherwise).
  - Update recipe panel marks to `em.rank >= Exploit.FUSION_MIN_RANK` and derive `[READY]` strictly from single-row `lo.can_fuse(ei, rec.fused)`.
  - Connect `run.fusion_compiled` to display brief HUD `Alert` (`FUSION COMPILED: <name>`).

- [ ] **Step 4: Run UI suites to verify pass**
  - Run: `tools/run_tests.sh test_cards_keyboard test_hud`
  - Expected: PASS (zero script errors).

- [ ] **Step 5: Commit Task 4**
  - Commit `scripts/run/ui.gd` and `tests/test_cards_keyboard.gd` with `feat: add card rarity styling, recipe badges, and reroll/banish UI`.

---

### Task 5: Full-Suite Verification & Perf Gate

**Files:**
- Verify: entire repository (no unintended edits, zero `SCRIPT ERROR`, perf gate green)

- [ ] **Step 1: Run complete test suite + perf gate**
  - Run: `tools/run_tests.sh` (all 67 functional suites + `perf_milestone0` = 68 runs, unsandboxed for Godot + real-UDP suites).
  - Expected: 68/68 PASS, zero `SCRIPT ERROR` / `Parse Error`, `perf_milestone0` within budget.

- [ ] **Step 2: Verify clean git state and report**
  - Confirm `git status` shows no stray scratch files and summarize all Milestone 1 commits and verification results.
