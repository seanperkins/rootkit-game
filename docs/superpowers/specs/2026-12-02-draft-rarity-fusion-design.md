# Milestone 1: Draft, Rarity & Fusion Overhaul — Design Spec

Date: 2026-12-02
Status: Revised after Round 1 panel review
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

### 1.1 Lower Fusion Gate & Exact Recipe Validation
- Add `Exploit.FUSION_MIN_RANK := 3` and `Exploit.is_fusion_ready(min_rank: int = FUSION_MIN_RANK) -> bool`:
  - Returns `true` iff `not head_is_fused()`, `vector != null`, `trigger != null`, `payloads[0] != null`, and all three equipped modules have `rank >= min_rank`.
  - Retain `Exploit.is_fully_ranked()` for callers that check true max rank.
- `Loadout.can_fuse(exploit_index: int, fused: Module) -> bool`:
  - Replaces `ex.is_fully_ranked()` with `ex.is_fusion_ready()`.
  - Also enforces **exact constituent recipe match**: `var rec := RecipeTable.match_exploit(ex); if rec == null or rec.fused.id != fused.id: return false` (closing the pre-existing gap where any arbitrary `fused` could pass against an unrelated matched row).
  - Keeps auto-fire survival (`>= 1` unconditionally firing row) and loadout-wide uniqueness (`holds(fused.id) < 0`).

### 1.2 +25% Fusion Power Spike (Strict Floor)
- In `data/recipe_table.gd`, compute each recipe's rank-5 triple DPS using the existing formula `tdps = (tr.damage + tr.corruption) / maxf(tr.cooldown, vbase)`, and raise each fused module's base `damage` **rounded up to the next `0.5`** (`ceil(needed * 2.0) / 2.0`) so its rank-1 output `fdps = (f1.damage + f1.corruption) / maxf(f1.cooldown, 0.001)` strictly satisfies **`fdps >= tdps * 1.25`**.
- For recipes whose existing rank-1 output already exceeds `1.25 × tdps`, multiply their base `damage` by `1.25` rounded up to the next `0.5`.
- Update `tests/test_fusion.gd:fusing_is_never_a_downgrade()` to assert the strict floor `fdps >= tdps * 1.25` (no slack below `1.25×`).

### 1.3 Multi-Rank Placement & Overflow Rebate
- Extend `Loadout.place_at(m: Module, exploit_index: int, slot_index: int, rank_delta: int = 1) -> int`:
  - `rank_delta` is clamped to `maxi(1, rank_delta)`.
  - `RANK_UP`: `raw = em.rank + rank_delta`, `em.rank = mini(raw, m.max_rank)`, return `maxi(0, raw - m.max_rank)`.
  - `EMPTY_SLOT` / `NEW_EXPLOIT` / `REPLACE`: `em.rank = mini(rank_delta, m.max_rank)`, return `maxi(0, rank_delta - m.max_rank)`.
  - `Compiler` and `EquippedModule` require no structural changes.
- Each overflow rank converts to **`+20` shared salvage** (`OfferManager.OVERFLOW_SALVAGE := 20`).

### 1.4 Inline Recipe Badge Lookup
- Add `RecipeTable.card_badge(lo: Loadout, m: Module, rank_delta: int = 1) -> Dictionary` (pure, deterministic table-order scan):
  - Returns `{}` when `m == null` or `m.is_fused`.
  - Scans `RecipeTable.all()` against `lo.exploits` (ignoring fused rows and recipes whose fused id is already held by `lo`).
  - Priority 1 — **`&"ready"`**: placing/ranking `m` (with `rank_delta`) on a legal row `row` leaves that row matching recipe `r` AND `is_fusion_ready()` (all 3 modules at `rank >= 3`). Returns `{&"kind": &"ready", &"fused": r.fused.display_name, &"row": row}`.
  - Priority 2 — **`&"completes"`**: placing `m` fills the 3rd distinct module of recipe `r` on `row`, with at least one module still below rank 3. Returns `{&"kind": &"completes", &"fused": r.fused.display_name, &"row": row}`.
  - Priority 3 — **`&"progress"`**: placing `m` advances an existing row from 1/3 to 2/3 of recipe `r`. Returns `{&"kind": &"progress", &"count": 2, &"fused": r.fused.display_name, &"row": row}`.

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
const SALVAGE_CODE   := -1
const FUSED_BASE     := -2                       # fused code = FUSED_BASE - recipe_index

const RARITY_RARE_CHANCE := 0.18                 # +2 ranks ("OVERCLOCKED")
const RARITY_EPIC_CHANCE := 0.05                 # +3 ranks ("ZERO-DAY")
const OVERFLOW_SALVAGE   := 20                   # per excess rank past max_rank
const DECLINE_SALVAGE    := 25
const FALLBACK_SALVAGE   := 50
const REROLL_COSTS       := [15, 30, 45]         # escalating paid-reroll salvage cost
const BASE_REROLLS       := 2
const BASE_BANISHES      := 2
const TARGETED_ODDS      := 0.70
```

### 2.2 State, Manifest Registration & Snapshot Encoding
- Register `"offers": "offer_manager"` in `run.MANIFEST_FILES`, update `run._manifest_object("offers")` to return `offers`, and add `"offer_manager": "res://scripts/run/offer_manager.gd"` to `tests/test_manifest.gd`'s `FILES` table so every top-level `var` in `offer_manager.gd` is structurally verified.
- `run.gd` holds `var offers: OfferManager` (classified in `NOT_IN_MANIFEST` as `"state carried by OfferManager in STATE_FIELDS"`, matching `blocks`/`director`).
- **Offer RNG ownership:** `run._card_rng[0..3]` remain owned by `run.gd` and registered in `STATE_FIELDS` under the existing `"rng_card0".."rng_card3"` (`["rng_cardN", "state", SH, "", ["_card_rng"]]`) entries, hashed, serialized, and restored as today. `OfferManager` receives the owning slot's `RandomNumberGenerator` as an explicit argument on draw/reroll/banish/promotion calls (matching `Blocks.tick(..., rng)`), keeping `OfferManager` stateless with respect to RNG storage.
- **Complete caller migration:** Migrate every direct reader of the former `run._offer_open`, `run._offer_queue`, `run._offer_seq`, and `run._round_open` fields across the repository (`scripts/run/run.gd`, `scripts/run/ui.gd` route UI, `tests/support/multiplayer_harness.gd`, `tests/support/perf_fixture.gd`, `tests/test_offers.gd`, `tests/test_parking.gd`, `tests/test_teleporter.gd`, `tests/test_network_expansion.gd`, `tools/determinism_probe.gd`, and any other grep match) to `offers.open` / `offers.queue` / `offers.seq` / `offers.round_open`.

| `STATE_FIELDS` entry | Type | Flag | Covers |
|---|---|---|---|
| `["offers", "seq", SH, "", []]` | `PackedInt32Array` (len `MAX_PLAYERS`) | `SH` | `seq` |
| `["offers", "@offers", SH, "", ["open", "queue"]]` | `Array` per slot of `{open, queue}` encoded dicts | `SH` | `open`, `queue` |
| `["offers", "round_open", SH, "", []]` | `bool` | `SH` | `round_open` |
| `["offers", "rerolls_left", SH, "", []]` | `PackedInt32Array` (len `MAX_PLAYERS`) | `SH` | `rerolls_left` |
| `["offers", "banishes_left", SH, "", []]` | `PackedInt32Array` (len `MAX_PLAYERS`) | `SH` | `banishes_left` |
| `["offers", "banished", SH, "", []]` | `Array` (len `MAX_PLAYERS`) of `PackedInt32Array` | `SH` | `banished` |

Each encoded offer row in `open` / `queue` carries 7 primitive keys:
- `seq: int`: **Unambiguous sequence contract:** queued rows always store `seq = 0`. A fresh wire sequence (`seq[slot] += 1; open["seq"] = seq[slot]`) is allocated every time an offer becomes visible in `open[slot]` (initial open or queue promotion) and every time an open offer's options mutate (Reroll or Banish). Delayed choices targeting a prior `seq` therefore never carry over to a promoted or mutated offer.
- `kind: int` (`OfferKind.LEVEL .. OfferKind.ROUTE`)
- `in_round: bool` (**explicit level-up round membership**, independent of `kind`)
- `contents: PackedInt32Array` (3 card codes for card offers; `2*K` pairs `(exploit_idx, recipe_idx)` for `FUSION`; 3 route indices for `ROUTE`)
- `rarities: PackedInt32Array` (len 3 of `0..2` for card offers; empty `PackedInt32Array` for `FUSION`/`ROUTE`)
- `paid_rerolls: int` (`>= 0`, counts **salvage-paid rerolls only** on this open offer; indexes `REROLL_COSTS`)
- `deadline: int` (`-1` while queued or when `choice_timeout <= 0`; `tick + choice_timeout` when open online)

Hashing (`_hash_offers`) hashes every field above (`seq`, `kind`, `in_round`, `contents`, `rarities`, `paid_rerolls`, `deadline`) for both `open` and `queue` across all `MAX_PLAYERS` slots, plus `round_open`, `rerolls_left`, `banishes_left`, `banished`, and the existing `rng_card0..3` states.

### 2.3 Level-Up Round Accounting & Queue Revalidation
- **Explicit round membership (`in_round: bool`):**
  - `_open_round` enrolls **every LIVE slot** (with `in_round = true`) BEFORE calling `_settle_offers()` once at the end of the loop.
  - For each LIVE slot in `_open_round`: if `lo.matched_recipes()` filtered by `lo.can_fuse(m[0], m[1].fused)` is non-empty, enqueue/open `OfferKind.FUSION` with `in_round = true`; otherwise `OfferKind.LEVEL` with `in_round = true`.
  - `_any_level_pending()` checks `bool(row.get("in_round", false))` across both `offers.open[s]` and `offers.queue[s]` for every LIVE slot (instead of checking `kind == OfferKind.LEVEL`). A mixed fusion+level round or all-fusion round cannot prematurely retire or double-open `pending_levels`.
- **Revalidation on queue promotion (`_promote_next(slot)`):**
  - Queued rows are enqueued with `seq = 0`, `deadline = -1`, and `paid_rerolls = 0`.
  - Define one shared mode-aware helper `_eligible_pool(slot, kind)`: for `OfferKind.RANK_ONLY`, keep only entries with `Loadout.Rule.RANK_UP` targets (falling back to the normal `_card_pool(slot)` only when no `RANK_UP` candidates exist); for `LEVEL`/`SEEDED`, use `_card_pool(slot)`. Use `_eligible_pool(slot, kind)` identically for initial draws, queue promotion revalidation, `CHOICE_REROLL`, and `CHOICE_BANISH`.
  - When an open offer resolves and `queue[slot]` is non-empty, pop the front row `row` and revalidate it against current `loadouts[slot]` and `offers.banished[slot]` before opening:
    - If `row["kind"] == OfferKind.FUSION`: rebuild valid `(exploit_idx, recipe_idx)` pairs from `lo.matched_recipes()` + `lo.can_fuse(...)`. If non-empty, update `row["contents"]` with the still-valid pairs. If empty (e.g., an earlier Block fusion on the same tick already fused the row), convert `row` in-place to a fresh card draw (`OfferKind.LEVEL` if `row["in_round"]` else `OfferKind.RANK_ONLY`), preserving `row["in_round"]` and rolling fresh `contents` + `rarities` from `_eligible_pool(slot, new_kind)` and `_card_rng[slot]`.
    - If `row["kind"]` is a card offer (`LEVEL`/`SEEDED`/`RANK_ONLY`): compute `elig := _eligible_pool(slot, row["kind"])`. Inspect each slot `k` in `row["contents"]`: if `code != SALVAGE_CODE` and (`code` is in `banished[slot]` or `code` is not present in `elig`), replace slot `k` with a fresh draw from `elig` (excluding `banished[slot]` and the other shown codes, falling back to `SALVAGE_CODE` / `STANDARD`) + rolled rarity.
    - `_open_now(slot, row)` unconditionally allocates a fresh wire sequence (`seq[slot] += 1; row["seq"] = seq[slot]`) and stamps `row["deadline"] = (tick + choice_timeout) if choice_timeout > 0 else -1` when installing `row` into `open[slot]`.

- **Block payout targeted seed guard:** In `_targeted_module(slot)`, **both** candidate loops (the near-miss recipe loop AND the incomplete-row fallback loop) check each candidate against `offers.banished[slot]` and `_eligible_pool(slot, OfferKind.SEEDED)`, skipping ineligible/banished candidates and continuing to search rather than aborting or returning a banished module. Only if both loops find no eligible candidate does `_targeted_module(slot)` return `null` (falling through to the ordinary Block payout roll).

### 2.4 Card Codec, Banish Eligibility & Rarity Rolling
- **Single shared eligibility predicate** used in UI, `apply_choice`, `_card_pool`, and snapshot validation:
  ```gdscript
  static func is_valid_card_code(code: int, module_count: int, recipe_count: int) -> bool:
      if code == SALVAGE_CODE:
          return true
      return is_banishable_code(code, module_count, recipe_count)

  static func is_banishable_code(code: int, module_count: int, recipe_count: int) -> bool:
      return (code >= 0 and code < module_count) \
          or (code <= FUSED_BASE and code > FUSED_BASE - recipe_count)
  ```
  This admits both regular modules (`0 .. module_count - 1`) and held fused modules (`FUSED_BASE .. FUSED_BASE - recipe_count + 1`) while excluding `-1` (`SALVAGE_CODE`).
- `_card_pool(slot)` excludes every module/fused head whose encoded card code is in `offers.banished[slot]`.
- Rarity roll per drawn card `code` from `_card_rng[slot]`:
  - `SALVAGE_CODE` (`-1`) → `Rarity.STANDARD` (`0`).
  - Otherwise `u = rng.randf()`: `u < RARITY_EPIC_CHANCE` → `EPIC (2)`, else `u < RARITY_EPIC_CHANCE + RARITY_RARE_CHANCE` → `RARE (1)`, else `STANDARD (0)`.
- `starting_rerolls(draft_rank: int) -> int`: `BASE_REROLLS + ((draft_rank + 1) / 2)` (odd ranks +1, max 7 at rank 10).
- `starting_banishes(draft_rank: int) -> int`: `BASE_BANISHES + (draft_rank / 2)` (even ranks +1, max 7 at rank 10).

### 2.5 Choice Execution (`apply_choice`) & Protocol Bump
Bump `SessionRules.PROTOCOL = 8` and `SessionRules.SNAPSHOT_VERSION = 5`. Wire format stays `Vector3i(card, target, seq)` (28-byte INPUT unchanged); `_apply_records` dispatches any record with `card != -1`.
- **`card >= 0`:**
  - `ROUTE`: vote route `card` (unchanged).
  - `FUSION`: validate `lo.can_fuse(ex_i, rec.fused)` (which now verifies exact recipe match), call `lo.fuse(ex_i, rec.fused)`, call **`_recompile(slot)` immediately**, set deterministic `hitstop_ticks = maxi(hitstop_ticks, SessionRules.HITSTOP_TICKS)`, emit fusion fanfare, resolve offer.
  - Card offer: decode `m` and `rank_delta = rarities[card] + 1`; if `m == null`, add `FALLBACK_SALVAGE (50)`; else `overflow = lo.place_at(m, t.exploit, t.slot, rank_delta)`, add `overflow * OVERFLOW_SALVAGE` to `salvage`, call `_recompile(slot)`, resolve offer.
- **`card == CHOICE_DECLINE (-2)`:**
  - On a **level-round `FUSION` offer (`in_round == true`)**: instead of closing the round for salvage (which would trap a player who wants to defer a fusion out of normal drafts on every subsequent level), convert the open offer **in-place** into a normal `OfferKind.LEVEL` card draw keeping `in_round = true`, rolling 3 cards + rarities from `_eligible_pool(slot, OfferKind.LEVEL)` and `_card_rng[slot]`, allocating a fresh `seq[slot] += 1`, refreshing `deadline`, and re-emitting the local offer. `pending_levels` is spent once when that level draft resolves.
  - On a non-round `FUSION` offer (`Blocks` payout) or any card offer: add `DECLINE_SALVAGE (25)` and resolve offer.
- **`card == CHOICE_REROLL (-3)`:** valid only on card offers (`LEVEL`/`SEEDED`/`RANK_ONLY`) with `target == -1`:
  - If `rerolls_left[slot] > 0`: decrement `rerolls_left[slot]` (**does NOT increment `paid_rerolls`**).
  - Else compute `cost = OfferManager.reroll_cost(open["paid_rerolls"])` (`REROLL_COSTS[mini(paid_rerolls, 2)]` → `15`, `30`, `45`) and **`spendable = run.spendable_salvage()`** (`maxi(0, salvage - max_banked_salvage_across_roster)`, where `max_banked_salvage_across_roster` is the maximum per-run `_banked[slot][&"salvage"]` watermark carried in simulation state — never reading persistent `save.json` — and `_bank_slot` clamps `var ds := maxi(0, salvage - int(b[&"salvage"]))` while keeping `b[&"salvage"] = maxi(int(b[&"salvage"]), salvage)` monotonic). If `spendable < cost`, ignore choice; else `salvage -= cost` and increment `open["paid_rerolls"] += 1`.
  - Bump `seq[slot] += 1` and `open["seq"] = seq[slot]`, redraw 3 `contents` + `rarities` from `_eligible_pool(slot, open["kind"])` and `_card_rng[slot]`, refresh `open["deadline"]`, emit `stats_changed`, re-emit local offer if `slot == local_slot`. Offer stays open.
- **`card == CHOICE_BANISH (-4)`:** valid only on card offers with `target` in `0..contents.size()-1`, `banishes_left[slot] > 0`, and `OfferManager.is_banishable_code(contents[target], _modules.size(), _recipes.size())`:
  - Append `contents[target]` to `banished[slot]` (if absent), decrement `banishes_left[slot]`.
  - Bump `seq[slot] += 1` and `open["seq"] = seq[slot]`.
  - Draw one replacement card from `_eligible_pool(slot, open["kind"])` (excluding `banished[slot]` and the other 2 shown `contents` codes, falling back to `SALVAGE_CODE`) + roll its rarity into index `target`.
  - Refresh `open["deadline"]`, emit `stats_changed`, re-emit local offer if `slot == local_slot`. Offer stays open.

### 2.6 Hostile Snapshot Validation (Transactional, Pre-Write)
`run.restore_state()` validates all `OfferManager` fields together against candidate `loadouts`, `slot_state`, `tick`, `choice_timeout`, `pending_levels`, `paused`, and `route_*` before mutating live state:
- `seq`, `rerolls_left`, `banishes_left`: `PackedInt32Array` of length `MAX_PLAYERS`, bounded to reachable non-overflowing ranges: `0 <= seq[s] < 0x3FFFFFFF`, `0 <= rerolls_left[s] <= OfferManager.starting_rerolls(SaveGame.BUFF_MAX)` (`7`), `0 <= banishes_left[s] <= OfferManager.starting_banishes(SaveGame.BUFF_MAX)` (`7`).
- `_banked`: validate `0 <= int(b[&"salvage"]) <= candidate_salvage` for every roster slot (preventing a hostile snapshot from setting a negative or above-total salvage watermark).
- `banished`: `Array` of length `MAX_PLAYERS`, each a `PackedInt32Array` with unique entries passing `is_banishable_code(code, _modules.size(), _recipes.size())`, length `<= _modules.size() + _recipes.size()`. Unused/non-roster slots (`candidate_loadout[s] == null`) must have empty `banished[s]`. For any fused code (`code <= FUSED_BASE`), require `candidate_loadout[s] != null and candidate_loadout[s].holds(_recipes[FUSED_BASE - code].fused.id) >= 0` (`Loadout.holds()` returns row index or `-1`, never `null`).
- **Queue, round, and pause coherence:**
  - Non-LIVE slots (`DEAD` / `ABSENT`) must have empty `open[s]` and empty `queue[s]`.
  - A non-empty `queue[s]` requires a non-empty `open[s]` (otherwise queued rows have no promotion path).
  - Across `open[s]` + `queue[s]`, each LIVE slot has **at most one** row with `in_round == true`.
  - `candidate_round_open` must equal `any_in_round_across_live_slots`; whenever `candidate_round_open` is `true`, `candidate_pending_levels` must be `>= 1`.
  - `candidate_paused` must agree with `any_open_offer_across_live_slots` (derived consistently).
- **Per-row validation (`open[s]` and `queue[s]`):**
  - `kind` in `OfferKind.LEVEL .. OfferKind.ROUTE`; `typeof(in_round) == TYPE_BOOL`; `0 <= paid_rerolls <= 1000`.
  - **Sequence & deadline check:**
    - Queued rows: `seq == 0`, `deadline == -1`, `paid_rerolls == 0`.
    - Open rows: `seq >= 1` and **`seq == candidate_seq[s]`** (exact equality — never reopen an older sequence behind `seq[s]`); if `choice_timeout > 0`, require `deadline >= incoming_tick and deadline <= incoming_tick + choice_timeout`; if `choice_timeout <= 0` (solo), require `deadline == -1`.
  - **Contents & rarities check:**
    - **Open card offers:** require `candidate_loadout[s] != null`, `contents.size() == 3`, `rarities.size() == 3`, every rarity in `0..2` (with `rarities[k] == Rarity.STANDARD` whenever `contents[k] == SALVAGE_CODE`), no duplicate non-salvage codes (`code != SALVAGE_CODE`), and every non-salvage code must appear in the actual eligible pool `_eligible_pool_for(candidate_loadout[s], _unlocked[s], candidate_banished[s], kind)` (which simultaneously enforces descriptor-derived module unlocks, `candidate_banished[s]` exclusion, `candidate_loadout[s].holds(fused_id) >= 0` for fused codes, and mode-aware legal targets for `RANK_ONLY`).
    - **Queued card offers:** shape, code/rarity bounds (`is_valid_card_code`, rarities `0..2`, with `rarities[k] == Rarity.STANDARD` whenever `contents[k] == SALVAGE_CODE`), and no duplicate non-salvage codes (`code != SALVAGE_CODE`); live eligibility/banish replacement runs on promotion (`_promote_next`).
    - **Open `FUSION` offers:** require `candidate_loadout[s] != null`, `contents.size() >= 2` and even, `rarities.is_empty()`, every `(ex_i, ri)` pair is in-bounds AND passes `candidate_loadout[s].can_fuse(ex_i, _recipes[ri].fused)` (verifying exact recipe match on the candidate loadout).
    - **Queued `FUSION` offers:** shape and bounds only (`contents.size() >= 2` and even, `0 <= ex_i < Loadout.MAX_EXPLOITS`, `0 <= ri < _recipes.size()`, `rarities.is_empty()`), because a same-tick Block fusion + network-job reward + level-up can leave a queued fusion pair stale until `_promote_next()` repairs it on promotion.
    - **`ROUTE` offers:** `in_round == false`, `contents.size() == 3`, `rarities.is_empty()`, `paid_rerolls == 0`, consistent with `route_pending` / `route_voters[s]` / `route_candidates` (validating against candidate `offers` instead of `state["run.@offers"]`).
- `_xp_rem`: `typeof == TYPE_INT` and `0 <= val < 20` explicitly checked in `_valid_value()`.
- `rng_card0..3`: validated and restored via the existing `STATE_FIELDS` RNG entries so post-restore draws stay deterministic.

---

## 3. Meta-Shop, `SaveGame` Migration & XP Gain

### 3.1 `SaveGame` (`scripts/meta/save_game.gd`)
- Replace `"cooling"` with `"draft_control"` and add `"overclock_xp"` in `_default()["buffs"]` (9 buffs total, `BUFF_MAX = 10`, pricing `60 + 30 * rank`).
- **Backwards-compatible migration in `_sanitise()` and `sanitise_session_counters()`:**
  - If raw `"buffs"` has `"cooling"` and lacks `"draft_control"` (or `"draft_control"` is `0`), copy sanitized `"cooling"` (`0..BUFF_MAX`) into `"draft_control"`. Drop `"cooling"` from the sanitized dictionary.
- `SHEET_EFFECT` (preserving `Dictionary` values expected by `_fold_buffs()`):
  - Remove `&"cooling"`.
  - Add `&"overclock_xp": {&"xp_gain": 0.05}`.
  - `"draft_control"` is read via `OfferManager.starting_rerolls(rank)` / `starting_banishes(rank)` during `_derive_roster` (never folded into `Compiler`).
- `PlayerStats.BASE`: add `&"xp_gain": 1.0`.

### 3.2 Exact Integer-Twentieths XP Accumulation (`scripts/run/run.gd`)
- Add `const XP_SCALE := 20` and `var _xp_rem: int = 0` (`SH` in `STATE_FIELDS`, validated `0 <= val < 20`).
- Update shard pickup (`run.gd` `_step6_detect`) to pass the collecting slot: `_gain_xp(1, s)`.
- `_gain_xp(amount: int, collector: int = -1)`:
  - Compute exact integer twentieths per XP: `var scale: int = XP_SCALE + (roundi((_sheet[collector][&"xp_gain"] - 1.0) * float(XP_SCALE)) if collector >= 0 else 0)` (rank `0..10` maps cleanly to `20..30`, i.e., `1.00× .. 1.50×` with zero FP drift).
  - `var total: int = _xp_rem + amount * scale`
  - `var whole: int = total / XP_SCALE`
  - `_xp_rem = total % XP_SCALE`
  - Add `whole` to `xp` and process level-ups as before (20 pickups at rank 3 `+15%` yields `460 / 20 = 23` exact XP, remainder `0`).
- Reset `_xp_rem = 0` on run init (persists across subnets).

### 3.3 Shop UI (`scripts/meta/meta_screen.gd`)
Update `BUFFS` (9 rows inside the existing bounded `ScrollContainer`):
- Replace `["cooling", ...]` with `["draft_control", "Draft Control", "+1 Reroll (odd) / +1 Banish (even)"]`.
- Append `["overclock_xp", "Overclock XP", "+5% XP gain"]`.

---

## 4. Offer UI, Inline Recipe Badges & Fanfare

### 4.1 Card Rendering, Recipe Panel & Controls (`scripts/run/ui.gd`)
- `level_up_offered(cards)` emits `[module, targets, rarity]` per card (UI defaults missing 3rd element to `STANDARD = 0` for harness safety).
- **Rarity border persistence:** Store each card's base rarity border color in `_card_borders: Array[Color]` (`STANDARD`: default `DIM`/`FG`; `RARE`: cyan `Color(0.35, 1.45, 1.8)` + badge `[OVERCLOCKED +2]`; `EPIC`: gold `Color(1.8, 1.45, 0.35)` + badge `[ZERO-DAY +3]`). `_apply_highlight()` preserves the card's rarity hue (increasing border width `2` vs `1` and brightening alpha/value when `lit`) instead of overwriting it with `FG`/`DIM`.
- **Inline recipe badge:** Beneath the card title, render `RecipeTable.card_badge(lo, module, rarity + 1)`, including `[ROW N]` when the card has multiple legal destination rows:
  - `ready` → gold `FUSION READY [ROW N]: <fused>`
  - `completes` → cyan `COMPLETES [ROW N]: <fused>`
  - `progress` → muted cyan `RECIPE 2/3 [ROW N] -> <fused>`
- **Recipe panel sync (`ui.gd`):** Keep per-constituent rank marks updated to `em.rank >= Exploit.FUSION_MIN_RANK` (instead of `em.module.max_rank`), AND derive each recipe's `[READY]` indicator strictly from `lo.can_fuse(ei, rec.fused)` on a single exploit row — so three rank-3 constituents scattered across separate rows never display as ready to fuse.
- **Resolved preview:** `_preview_text(m, target, rank_delta)` clones the target row, calls `place_at(..., rank_delta)`, compiles via temporary `Loadout`, and appends `Overflow: +<N> salvage` when `overflow > 0`.
- **Action controls & live affordability refresh:**
  - Each card passing `OfferManager.is_banishable_code(...)` (including held fused cards, excluding `-1` salvage) gets a compact `Banish (N)` footer button calling `run.banish_card(card_index)` (disabled when `banishes_left == 0`).
  - Bottom bar holds `Reroll (N free)` or `Reroll (<cost> salvage)` (using `OfferManager.reroll_cost(paid_rerolls)` checked against `run.spendable_salvage()`) calling `run.reroll_offer()` alongside `Decline (+25 salvage)`.
  - On `OfferKind.FUSION` screens, set both `.text` AND `"base"` metadata on the shared decline button (since `_mark()` rebuilds labels from `"base"` metadata on highlight changes): **`Draft cards`** when `in_round == true` (level-round fusion) and **`Decline (+25 salvage)`** when `in_round == false` (`Blocks` fusion), resetting `"base"` back to **`Decline (+25 salvage)`** when opening a normal card draft.
  - **Live affordability refresh while paused:** Call `_refresh_offer_affordability()` both on `stats_changed` AND inside `ui._process()` whenever `_overlay.visible` (even while `run.paused == true`), so same-tick miniboss salvage, subnet-clear banking, or co-op teammate choices update the Reroll button's label and `disabled` state immediately.
  - Keyboard/gamepad navigation flows cleanly through: card exploit rows → card Banish button → bottom bar (`Reroll` / `Decline`), with full mouse hover + click parity.

### 4.2 Fusion & Rarity Fanfare (`scripts/audio/synth.gd`, `scripts/run/run.gd`, `scripts/run/ui.gd`)
- Add three new `Synth.EVENTS` specs using `Synth.build()`'s supported keys (`wave`, `f0`, `f1`, `dur`, `attack`, `decay`, `sustain`, `release`, `noise`, `gain`, `vibrato_rate`, `vibrato_depth`, and 6-entry `steps` for 6 distinct pitch variants verified by `test_synth`):
  - `"fusion_complete"`: `SAW`, `f0: 180.0`, `f1: 720.0`, `dur: 0.55`, `noise: 0.22`, `vibrato_rate: 18.0`, `vibrato_depth: 0.04`, `gain: 0.55`, `steps: [0, 2, 4, 5, 7, 12]`.
  - `"card_rare"`: `SINE`, `f0: 520.0`, `f1: 780.0`, `dur: 0.22`, `attack: 0.01`, `decay: 0.08`, `sustain: 0.35`, `release: 0.12`, `gain: 0.42`, `steps: [0, 3, 5, 7, 10, 12]`.
  - `"card_epic"`: `SAW`, `f0: 440.0`, `f1: 1320.0`, `dur: 0.36`, `attack: 0.01`, `decay: 0.12`, `sustain: 0.40`, `release: 0.18`, `vibrato_rate: 14.0`, `vibrato_depth: 0.03`, `gain: 0.48`, `steps: [0, 2, 5, 7, 9, 12]`.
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
   - Free reroll consumption (does NOT increment `paid_rerolls`) → escalating salvage costs (`15 / 30 / 45`) → refusal when unaffordable.
   - Banish eligibility (both regular and negative fused codes allowed, `-1` salvage rejected), exclusion from subsequent pools, single-slot replacement without closing offer, seq bump rejecting stale choices.
   - Mixed fusion+level and all-fusion co-op rounds with `pending_levels == 2` verifying `in_round` never retires prematurely, AND declining a level-round `FUSION` converts in-place into a normal `LEVEL` draft keeping `in_round = true` and spending `pending_levels` once.
   - Queue promotion revalidation: same-tick Block + Level fusion deduplication, banished card replacement on promotion, and `RANK_ONLY` mode-aware eligibility across promotion, reroll, and banish.
   - `starting_rerolls` / `starting_banishes` progression across ranks 0..10.
2. **Updated suites & support harnesses:**
   - `tests/test_fusion.gd`: rank-3 gate (`is_fusion_ready`), exact recipe enforcement in `can_fuse()`, strict `fdps >= tdps * 1.25` floor, `RecipeTable.card_badge()`.
   - `tests/test_offers.gd`: `OfferManager` integration, lockstep `CHOICE_REROLL` & `CHOICE_BANISH`, multi-rank placement + overflow salvage, queued-ballot round trip, banished near-miss falling through to fallback in `_targeted_module()` / `_block_payout()`, and campaign banking test (clear subnet 1 to bank salvage, attempt a paid reroll when total salvage covers cost but unbanked salvage falls short, then earn & spend paid rerolls in subnet 2 and assert exact saved balance after both a second clear and a loss).
   - `tests/test_multipliers.gd`: update Cooling rank-10 check to Bus Speed + test `draft_control` and `overclock_xp` (`{&"xp_gain": 0.05}`).
   - `tests/test_prefs.gd`, `tests/test_meta.gd`, `tests/test_meta_layout.gd`: `cooling` → `draft_control` migration, `overclock_xp`, 9-row shop, real shard pickups from differently upgraded co-op slots + exact integer-twentieths XP remainder round-trip.
   - `tests/test_manifest.gd` & `tests/test_snapshot_hostile.gd`: `"offer_manager"` in `FILES`, `"offers"` in `MANIFEST_FILES` / `_manifest_object`, `rng_card0..3` determinism across restore, `SNAPSHOT_VERSION = 5`, reject open timed offer with `deadline = -1`, reject mismatched open fusion pair, reject locked/unheld/banished/duplicate non-salvage cards in open offers and duplicate non-salvage or non-STANDARD salvage rarity codes in open/queued offers, reject out-of-range counters (`seq`, `rerolls_left`, `banishes_left`, `paid_rerolls`, `_banked.salvage > salvage`), reject non-empty queue with empty open offer or inconsistent `round_open`/`in_round`/`pending_levels`/`paused`, reject out-of-range `_xp_rem`, AND verify a host-to-peer snapshot round-trip with a queued stale fusion pair matches hashes after `_promote_next()` repair.
   - `tests/test_cards_keyboard.gd` (Reroll/Banish navigation, rarity border preservation across highlight, paused affordability refresh against `spendable_salvage()`, level-round fusion `Draft cards` vs Block fusion `Decline (+25 salvage)` `"base"` metadata surviving highlight movement and transition to normal draft, recipe panel split-row rank-3 triple vs assembled single-row rank-3 triple), `tests/test_synth.gd`, `tests/test_audio_events.gd`.
   - Migrate and run `scripts/run/ui.gd` (route UI), `tests/support/multiplayer_harness.gd`, `tests/support/perf_fixture.gd`, `tools/determinism_probe.gd`, `tests/test_parking.gd`, `tests/test_teleporter.gd`, `tests/test_network_expansion.gd`, and `tests/perf_milestone0.gd`.
3. **Gate:** Run affected suites plus `perf_milestone0` during development, and full `tools/run_tests.sh` (all 68 runs) before completing Milestone 1.
