# Milestone 1: Draft, Rarity & Fusion Overhaul — Design Spec

Date: 2026-12-02
Status: Draft for review
Milestone: 1 of 5 (Genre-Fun Roadmap)

## Goal & Constraints

Raise build agency, level-up excitement, and fusion payoff without compromising ROOTKIT's core invariants:
- Pure layers (`scripts/build/`, `scripts/run/offer_manager.gd`, `scripts/audio/synth.gd`) touch no scene tree or engine singletons beyond `Resource`/`RefCounted`.
- All offer draws, rarity rolls, rerolls, banishes, and fusions remain 100% deterministic lockstep simulation state, driven strictly by `Vector3i(card, target, seq)` input records.
- Every simulation variable in `offer_manager.gd` and `run.gd` is classified in `STATE_FIELDS` or `NOT_IN_MANIFEST` (`test_manifest` stays green).
- No external image or font files; all visuals/audio remain procedural; `perf_milestone0` stays within budget.
- Existing `save.json` v3 profiles load without data loss via `_sanitise()` defaults and legacy key migration.

---

## 1. Build & Fusion Math (`scripts/build/`, `data/recipe_table.gd`)

### 1.1 Lower Fusion Gate
- Add `Exploit.FUSION_MIN_RANK := 3` and `Exploit.is_fusion_ready(min_rank: int = FUSION_MIN_RANK) -> bool`:
  - Returns `true` iff `not head_is_fused()`, `vector != null`, `trigger != null`, `payloads[0] != null`, and all three equipped modules have `rank >= min_rank`.
  - Retain `Exploit.is_fully_ranked()` for callers that check true max rank.
- `Loadout.can_fuse(exploit_index: int, fused: Module) -> bool` replaces `ex.is_fully_ranked()` with `ex.is_fusion_ready()` while keeping the auto-fire survival check (`>= 1` unconditionally firing row) and loadout-wide uniqueness check (`holds(fused.id) < 0`).

### 1.2 +25% Fusion Power Spike
- In `data/recipe_table.gd`, raise each fused module's base `damage` (snapped to nearest `0.5`) so its rank-1 output `(damage + corruption) / cooldown` is at least **`1.25 × tdps`** of its rank-5 constituent triple (using the existing `test_fusion.gd` formula `tdps = (tr.damage + tr.corruption) / maxf(tr.cooldown, vbase)`).
- For recipes whose output already exceeds `1.25 × tdps`, multiply their base `damage` by `1.25` (snapped to `0.5`) so all 20 fusions get a consistent celebratory bump.
- Update `tests/test_fusion.gd:fusing_is_never_a_downgrade()` to assert `fdps >= tdps * 1.20` (allowing `0.5`-rounding slack).

### 1.3 Multi-Rank Placement & Overflow Rebate
- Extend `Loadout.place_at(m: Module, exploit_index: int, slot_index: int, rank_delta: int = 1) -> int`:
  - `rank_delta` is clamped to `maxi(1, rank_delta)`.
  - If `m` already occupies `(exploit_index, slot_index)` (rank-up): compute `raw = em.rank + rank_delta`, set `em.rank = mini(raw, m.max_rank)`, return `maxi(0, raw - m.max_rank)`.
  - If placing into an empty slot, founding a new exploit row, or replacing a displaced module: set `em.rank = mini(rank_delta, m.max_rank)` and return `maxi(0, rank_delta - m.max_rank)`.
  - `Compiler` and `EquippedModule` require no structural changes.
- Each overflow rank converts to **`+20` shared salvage** (`OfferManager.OVERFLOW_SALVAGE := 20`).

### 1.4 Inline Recipe Badge Lookup
- Add `RecipeTable.card_badge(lo: Loadout, m: Module, rank_delta: int = 1) -> Dictionary` (pure, deterministic table-order scan):
  - Returns `{}` when `m == null` or `m.is_fused`.
  - Scans `RecipeTable.all()` against `lo.exploits` (ignoring fused rows and recipes whose fused id is already held by `lo`).
  - Priority 1 — **`"ready"`**: placing/ranking `m` (with `rank_delta`) on a legal row `row` leaves that row matching recipe `r` AND `is_fusion_ready()` (all 3 modules at `rank >= 3`). Returns `{&"kind": &"ready", &"fused": r.fused.display_name, &"row": row}`.
  - Priority 2 — **`"completes"`**: placing `m` into an empty/replaced slot completes the 3rd distinct module of recipe `r` on `row`, with at least one module still below rank 3. Returns `{&"kind": &"completes", &"fused": r.fused.display_name, &"row": row}`.
  - Priority 3 — **`"progress"`**: placing `m` advances an existing row from 1/3 to 2/3 of recipe `r`. Returns `{&"kind": &"progress", &"count": 2, &"fused": r.fused.display_name, &"row": row}`.

---

## 2. Pure `OfferManager` Subsystem (`scripts/run/offer_manager.gd`)

Extract offer lifecycle, queueing, rarity rolling, rerolls, banishes, and fusion-offer resolution out of `run.gd` into `class_name OfferManager extends RefCounted`.

### 2.1 Constants & Enums
```gdscript
enum OfferKind { LEVEL, SEEDED, RANK_ONLY, FUSION, ROUTE }
enum CardMode  { NORMAL, SEEDED, RANK_ONLY }
enum Rarity    { STANDARD, RARE, EPIC }          # rank_delta = rarity + 1

const CHOICE_DECLINE := -2
const CHOICE_REROLL  := -3
const CHOICE_BANISH  := -4

const RARITY_RARE_CHANCE := 0.18                 # +2 ranks ("OVERCLOCKED")
const RARITY_EPIC_CHANCE := 0.05                 # +3 ranks ("ZERO-DAY")
const OVERFLOW_SALVAGE   := 20                   # per excess rank past max_rank
const DECLINE_SALVAGE    := 25
const FALLBACK_SALVAGE   := 50
const REROLL_COSTS       := [15, 30, 45]         # escalating salvage cost per offer
const BASE_REROLLS       := 2
const BASE_BANISHES      := 2
const TARGETED_ODDS      := 0.70
```

### 2.2 State & Manifest Registration
Register `"offers": "offer_manager"` in `run.MANIFEST_FILES` and `"offer_manager": "res://scripts/run/offer_manager.gd"` in `tests/test_manifest.gd`. `run.gd` owns `var offers: OfferManager` (classified in `NOT_IN_MANIFEST` as `"state carried by OfferManager in STATE_FIELDS"`, matching `blocks`/`director`). `_apply_records` dispatches any record with `card != -1` (covering `>= 0`, `-2`, `-3`, `-4`).

| Property on `OfferManager` | Type | Manifest | Description |
|---|---|---|---|
| `seq` | `PackedInt32Array` (len `MAX_PLAYERS`) | `SH` | Monotonic per-slot offer sequence number |
| `open` | `Array` (len `MAX_PLAYERS`) | `SH` | `{seq, kind, contents, rarities, rerolls, deadline}` or `{}` |
| `queue` | `Array` (len `MAX_PLAYERS`) | `SH` | Queued offer dicts (`deadline = -1` until opened) |
| `round_open` | `bool` | `SH` | True while a synchronized level-up round is in progress |
| `rerolls_left` | `PackedInt32Array` (len `MAX_PLAYERS`) | `SH` | Remaining free rerolls per slot |
| `banishes_left` | `PackedInt32Array` (len `MAX_PLAYERS`) | `SH` | Remaining banish charges per slot |
| `banished` | `Array` of `PackedInt32Array` (len `MAX_PLAYERS`) | `SH` | Encoded module indices banished per slot this run |

Offer row fields (all primitives for hostile-safe snapshot validation):
- `seq: int` (`>= 1`)
- `kind: int` (`OfferKind.LEVEL .. OfferKind.ROUTE`)
- `contents: PackedInt32Array` (3 card codes for card offers; `2*K` pairs `(exploit_idx, recipe_idx)` for `FUSION`; 3 route indices for `ROUTE`)
- `rarities: PackedInt32Array` (len 3 of `0..2` for card offers; empty `PackedInt32Array` for `FUSION`/`ROUTE`)
- `rerolls: int` (`>= 0`, count of rerolls performed on this open offer; indexes `REROLL_COSTS`)
- `deadline: int` (`-1` in solo or queued; `tick + choice_timeout` when opened online)

### 2.3 Rarity Rolling & Card Pool Filtering
- `_card_pool(slot)` excludes every module whose encoded index is in `offers.banished[slot]` (in addition to existing unlock/uniqueness/max-rank filters).
- For each drawn card `code` in `contents`:
  - If `code == -1` (salvage fallback), rarity is `Rarity.STANDARD` (`0`).
  - Otherwise draw `u = rng.randf()`: `u < RARITY_EPIC_CHANCE` → `EPIC (2)`, else if `u < RARITY_EPIC_CHANCE + RARITY_RARE_CHANCE` → `RARE (1)`, else `STANDARD (0)`.
- `starting_rerolls(draft_rank: int) -> int`: `BASE_REROLLS + ((draft_rank + 1) / 2)` (odd ranks +1, max 7 at rank 10).
- `starting_banishes(draft_rank: int) -> int`: `BASE_BANISHES + (draft_rank / 2)` (even ranks +1, max 7 at rank 10).

### 2.4 Fusion Trigger on Level-Up & Blocks
- When `_open_round` opens offers for each LIVE slot on level-up:
  - First check `lo.matched_recipes()` filtered by `lo.can_fuse(m[0], m[1].fused)`.
  - If non-empty, open `OfferKind.FUSION` for that slot immediately; otherwise open `OfferKind.LEVEL`.
- `Blocks` payouts keep their existing priority (fusion-ready offer first, then 70% targeted card, then salvage/heal/rank-only).

### 2.5 Choice Execution (`apply_choice`) & Protocol Bump
Bump `SessionRules.PROTOCOL = 8` and `SessionRules.SNAPSHOT_VERSION = 5`. Wire format stays `Vector3i(card, target, seq)` (28-byte INPUT unchanged):
- **`card >= 0`:**
  - `ROUTE`: vote route `card` (unchanged).
  - `FUSION`: execute `lo.fuse(ex_i, rec.fused)`, trigger deterministic `hitstop_ticks = maxi(hitstop_ticks, SessionRules.HITSTOP_TICKS)`, emit fusion fanfare signal/callback to `run.gd`, resolve offer.
  - Card offer: decode `m` and `rank_delta = rarities[card] + 1`; if `m == null`, add `FALLBACK_SALVAGE (50)`; else `overflow = lo.place_at(m, t.exploit, t.slot, rank_delta)`, add `overflow * OVERFLOW_SALVAGE` to `salvage`, recompile slot, resolve offer.
- **`card == CHOICE_DECLINE (-2)`:** add `DECLINE_SALVAGE (25)` (on non-route offers), resolve offer.
- **`card == CHOICE_REROLL (-3)`:** valid only on card offers (`LEVEL`/`SEEDED`/`RANK_ONLY`) with `target == -1`:
  - If `rerolls_left[slot] > 0`: decrement `rerolls_left[slot]`.
  - Else compute `cost = REROLL_COSTS[mini(open["rerolls"], REROLL_COSTS.size() - 1)]`; if `salvage < cost`, ignore choice; else `salvage -= cost`.
  - Increment `open["rerolls"] += 1`, bump `seq[slot] += 1` and `open["seq"] = seq[slot]`, redraw `contents` + `rarities` from `_card_rng[slot]` (using `CardMode.RANK_ONLY` if `kind == OfferKind.RANK_ONLY`, else `CardMode.NORMAL`), refresh `open["deadline"]`, re-emit local offer if `slot == local_slot`. Does **not** close the offer.
- **`card == CHOICE_BANISH (-4)`:** valid only on card offers with `target` in `0..contents.size()-1`, `banishes_left[slot] > 0`, and `contents[target] >= 0` (non-salvage):
  - Append `contents[target]` to `banished[slot]` (if not already present), decrement `banishes_left[slot]`.
  - Bump `seq[slot] += 1` and `open["seq"] = seq[slot]`.
  - Draw a single replacement card (excluding `banished[slot]` and the other 2 currently shown `contents` codes, falling back to `-1` salvage if pool exhausted) + roll its rarity into slot `target`.
  - Refresh `open["deadline"]`, re-emit local offer if `slot == local_slot`. Does **not** close the offer.

### 2.6 Hostile Snapshot Validation
`run.restore_state()` validates every field of `OfferManager` before mutating live state:
- `seq`, `rerolls_left`, `banishes_left`: `PackedInt32Array` of length `MAX_PLAYERS`, all entries `>= 0`.
- `banished`: `Array` of length `MAX_PLAYERS`, each a `PackedInt32Array` of valid non-negative module codes (`< _modules.size()`) with length `<= _modules.size()`.
- Each offer row in `open` / `queue`: valid `kind`, `seq >= 1`, `rerolls >= 0`, `deadline >= -1`, `contents` codes in valid range for `kind`, and `rarities` length matching `contents` (for card offers, every entry in `0..2`) or empty (for `FUSION`/`ROUTE`).

---

## 3. Meta-Shop, `SaveGame` Migration & XP Gain

### 3.1 `SaveGame` (`scripts/meta/save_game.gd`)
- Replace `"cooling"` with `"draft_control"` and add `"overclock_xp"` in `_default()["buffs"]` (9 buffs total, `BUFF_MAX = 10`, pricing `60 + 30 * rank`).
- **Backwards-compatible migration in `_sanitise()` and `sanitise_session_counters()`:**
  - If raw `"buffs"` has `"cooling"` and lacks `"draft_control"` (or `"draft_control"` is `0`), copy sanitized `"cooling"` (`0..BUFF_MAX`) into `"draft_control"`. Drop `"cooling"` from the sanitized dictionary.
- `SHEET_EFFECT`:
  - Remove `"cooling"`.
  - Add `"overclock_xp": [&"xp_gain", 0.05]`.
  - `"draft_control"` is read via `OfferManager.starting_rerolls(rank)` / `starting_banishes(rank)` during `_derive_roster` (not folded into `Compiler`).
- `PlayerStats.BASE`: add `&"xp_gain": 1.0`.

### 3.2 Fractional XP Accumulation (`scripts/run/run.gd`)
- Add `var _xp_frac: float = 0.0` (`SH` in `STATE_FIELDS`).
- `_gain_xp(amount: int, collector: int = -1)`:
  - `var mult: float = _sheet[collector][&"xp_gain"] if collector >= 0 else 1.0`
  - `var total: float = _xp_frac + float(amount) * mult`
  - `var whole: int = floori(total)`
  - `_xp_frac = total - float(whole)`
  - Add `whole` to `xp` and process level-ups as before.
- Reset `_xp_frac = 0.0` on run init (not reset across subnets — XP persists across subnets).

### 3.3 Shop UI (`scripts/meta/meta_screen.gd`)
Update `BUFFS` (9 rows inside the existing bounded `ScrollContainer`):
- Replace `["cooling", ...]` with `["draft_control", "Draft Control", "+1 Reroll (odd) / +1 Banish (even)"]`.
- Append `["overclock_xp", "Overclock XP", "+5% XP gain"]`.

---

## 4. Offer UI, Inline Recipe Badges & Fanfare

### 4.1 Card Rendering & Controls (`scripts/run/ui.gd`)
- `level_up_offered(cards)` emits `[module, targets, rarity]` per card (UI accepts 2-element entries defaulting `rarity = 0` for compatibility).
- **Rarity presentation:**
  - `STANDARD (0)`: default border.
  - `RARE (1)`: cyan border `Color(0.35, 1.45, 1.8)` + badge `[OVERCLOCKED +2]`.
  - `EPIC (2)`: gold border `Color(1.8, 1.45, 0.35)` + badge `[ZERO-DAY +3]`.
- **Inline recipe badge:** Beneath the card title, render `RecipeTable.card_badge(lo, module, rarity + 1)`:
  - `ready` → gold `FUSION READY: <fused>`
  - `completes` → cyan `COMPLETES: <fused>`
  - `progress` → muted cyan `RECIPE 2/3 -> <fused>`
- **Resolved preview:** `_preview_text(m, target, rank_delta)` clones the target row, calls `place_at(..., rank_delta)`, compiles via temporary `Loadout`, and appends `Overflow: +<N> salvage` when `overflow > 0`.
- **Action controls:**
  - Each non-salvage card has a compact `Banish (N)` footer button calling `run.banish_card(card_index)` (disabled when `banishes_left == 0`).
  - Bottom bar holds `Reroll (N free)` or `Reroll (<cost> salvage)` calling `run.reroll_offer()` (disabled when 0 free and `salvage < cost`) alongside `Decline (+25 salvage)`.
  - Keyboard/gamepad navigation flows cleanly through: card exploit rows → card Banish button → bottom bar (`Reroll` / `Decline`). `ui.gd` retains full mouse hover + click parity.

### 4.2 Fusion & Rarity Fanfare (`scripts/audio/synth.gd`, `scripts/run/run.gd`, `scripts/run/ui.gd`)
- Add three new `Synth.EVENTS` specs (each with 6 distinct variants via `steps`, verified by `test_synth`):
  - `"fusion_complete"`: layered rising sweep + punchy impact.
  - `"card_rare"`: crisp ascending two-step chime.
  - `"card_epic"`: bright three-step harmonic fanfare.
- On fusion execution in `run.gd`:
  - Deterministic: `hitstop_ticks = maxi(hitstop_ticks, SessionRules.HITSTOP_TICKS)`.
  - Presentation: `feel.emit("fusion_complete")` (literal call for `test_audio_events`), `feel.add_trauma(0.55)`, gold `FxKind.PULSE` + `FxKind.BLAST` at `player_pos[slot]`, HUD alert banner `FUSION COMPILED: <display_name>`.
- On `_emit_local_offer()` for a card offer:
  - Presentation-only: if max rarity in `open["rarities"]` is `EPIC`, `feel.emit("card_epic")`; else if `RARE`, `feel.emit("card_rare")`.

---

## 5. Testing & Verification

1. **New pure suite `tests/test_offer_manager.gd`** (registered in `tools/run_tests.sh`):
   - Rarity distribution & RNG determinism, salvage fallback stays `STANDARD`.
   - Multi-rank `place_at` + overflow salvage rebate calculation.
   - Free reroll consumption → escalating salvage costs (`15 / 30 / 45`) → refusal when unaffordable.
   - Banish exclusion from subsequent pools, single-slot replacement without closing offer, seq bump rejecting stale choices.
   - Level-up automatic `OfferKind.FUSION` trigger when a row reaches rank 3+.
   - `starting_rerolls` / `starting_banishes` progression across ranks 0..10.
2. **Updated suites:**
   - `tests/test_fusion.gd`: rank-3 gate (`is_fusion_ready`), `>= 1.20×` spike over rank-5 triple, `RecipeTable.card_badge()` (`ready` / `completes` / `progress`).
   - `tests/test_offers.gd`: `OfferManager` integration, lockstep `CHOICE_REROLL` & `CHOICE_BANISH`, multi-rank placement + overflow salvage.
   - `tests/test_prefs.gd`, `tests/test_meta.gd`, `tests/test_meta_layout.gd`: `cooling` → `draft_control` migration, `overclock_xp`, 9-row shop, fractional XP accumulation.
   - `tests/test_manifest.gd` & `tests/test_snapshot_hostile.gd`: `"offers": "offer_manager"` classification, `SNAPSHOT_VERSION = 5`, hostile `OfferManager` snapshot rejection.
   - `tests/test_cards_keyboard.gd`, `tests/test_synth.gd`, `tests/test_audio_events.gd`, `tests/perf_milestone0.gd`.
3. **Gate:** Run affected suites plus `perf_milestone0` during development, and full `tools/run_tests.sh` (all 68 runs) before completing Milestone 1.
