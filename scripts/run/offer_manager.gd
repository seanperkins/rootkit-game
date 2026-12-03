class_name OfferManager extends RefCounted

## Pure offer lifecycle, rarity rolling, reroll/banish state, and round
## membership for all player slots.
##
## PURE: no scene tree, no globals, no engine singletons beyond RefCounted /
## RandomNumberGenerator. Per-slot RNG streams remain owned by run.gd and are
## passed explicitly into roll_rarity(). Every top-level `var` below is carried
## by STATE_FIELDS in run.gd and verified by test_manifest.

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
const SEQ_MAX            := 0x3FFFFFFF
const PAID_REROLL_MAX    := 1000

var seq: PackedInt32Array
var open: Array = []                             # per slot: 7-key row Dictionary or {}
var queue: Array = []                            # per slot: Array of queued row Dictionaries
var round_open: bool = false
var rerolls_left: PackedInt32Array
var banishes_left: PackedInt32Array
var banished: Array = []                         # per slot: PackedInt32Array of card codes

func _init(n: int = SessionRules.MAX_PLAYERS) -> void:
	reset(n)

func reset(n: int = SessionRules.MAX_PLAYERS) -> void:
	var count := maxi(0, n)
	seq = PackedInt32Array()
	seq.resize(count)
	open = []
	open.resize(count)
	queue = []
	queue.resize(count)
	round_open = false
	rerolls_left = PackedInt32Array()
	rerolls_left.resize(count)
	banishes_left = PackedInt32Array()
	banishes_left.resize(count)
	banished = []
	banished.resize(count)
	for s in count:
		open[s] = {}
		queue[s] = []
		banished[s] = PackedInt32Array()

## Odd ranks of draft_control grant +1 free reroll (2..7 over ranks 0..BUFF_MAX).
static func starting_rerolls(draft_rank: int) -> int:
	var r := clampi(draft_rank, 0, SaveGame.BUFF_MAX)
	return BASE_REROLLS + ((r + 1) >> 1)

## Even ranks of draft_control grant +1 banish charge (2..7 over ranks 0..BUFF_MAX).
static func starting_banishes(draft_rank: int) -> int:
	var r := clampi(draft_rank, 0, SaveGame.BUFF_MAX)
	return BASE_BANISHES + (r >> 1)

## Escalating salvage cost for paid rerolls on the current open offer.
static func reroll_cost(paid_rerolls: int) -> int:
	return int(REROLL_COSTS[mini(maxi(0, paid_rerolls), REROLL_COSTS.size() - 1)])

## Regular modules (0..module_count-1) and fused modules (FUSED_BASE..FUSED_BASE-recipe_count+1)
## are banishable; SALVAGE_CODE (-1) and out-of-range codes are not.
static func is_banishable_code(code: int, module_count: int, recipe_count: int) -> bool:
	return (code >= 0 and code < module_count) \
		or (code <= FUSED_BASE and code > FUSED_BASE - recipe_count)

## Any card code legal in a card offer: SALVAGE_CODE (-1) or a banishable module/fused code.
static func is_valid_card_code(code: int, module_count: int, recipe_count: int) -> bool:
	if code == SALVAGE_CODE:
		return true
	return is_banishable_code(code, module_count, recipe_count)

## Deterministic per-card rarity roll. SALVAGE_CODE always resolves to STANDARD
## without consuming an RNG draw.
static func roll_rarity(code: int, rng: RandomNumberGenerator) -> int:
	if code == SALVAGE_CODE or rng == null:
		return Rarity.STANDARD
	var u := rng.randf()
	if u < RARITY_EPIC_CHANCE:
		return Rarity.EPIC
	if u < RARITY_EPIC_CHANCE + RARITY_RARE_CHANCE:
		return Rarity.RARE
	return Rarity.STANDARD

## Build a canonical 7-key offer row in its queued/unopened shape.
static func make_row(kind: int, contents: PackedInt32Array,
		rarities: PackedInt32Array, in_round: bool = false) -> Dictionary:
	return {
		"seq": 0,
		"kind": kind,
		"in_round": in_round,
		"contents": contents.duplicate(),
		"rarities": rarities.duplicate(),
		"paid_rerolls": 0,
		"deadline": -1,
	}

func init_slot_charges(slot: int, draft_rank: int) -> void:
	if slot < 0 or slot >= rerolls_left.size():
		return
	rerolls_left[slot] = starting_rerolls(draft_rank)
	banishes_left[slot] = starting_banishes(draft_rank)

## Allocate the next wire sequence number for `slot`, strictly below SEQ_MAX.
func allocate_seq(slot: int) -> int:
	if slot < 0 or slot >= seq.size():
		return 0
	if seq[slot] < SEQ_MAX - 1:
		seq[slot] += 1
	else:
		seq[slot] = SEQ_MAX - 1
	return seq[slot]

## Install `row` as `slot`'s open offer with a fresh sequence number and deadline.
func open_now(slot: int, row: Dictionary, tick: int, timeout: int) -> void:
	if slot < 0 or slot >= open.size():
		return
	row["seq"] = allocate_seq(slot)
	row["deadline"] = (tick + timeout) if timeout > 0 else -1
	open[slot] = row

## Open `row` immediately when `open[slot]` is empty (returns true), or append
## it to `queue[slot]` with queued invariants enforced (returns false).
func enqueue(slot: int, row: Dictionary, tick: int, timeout: int) -> bool:
	if slot < 0 or slot >= open.size():
		return false
	if (open[slot] as Dictionary).is_empty():
		open_now(slot, row, tick, timeout)
		return true
	row["seq"] = 0
	row["deadline"] = -1
	row["paid_rerolls"] = 0
	(queue[slot] as Array).append(row)
	return false

func is_banished(slot: int, code: int) -> bool:
	if slot < 0 or slot >= banished.size():
		return false
	var arr: PackedInt32Array = banished[slot]
	return arr.has(code)

func add_banish(slot: int, code: int) -> void:
	if slot < 0 or slot >= banished.size():
		return
	var arr: PackedInt32Array = banished[slot]
	if not arr.has(code):
		arr.append(code)
		banished[slot] = arr

## True if any slot marked non-zero in `live_mask` currently has an open offer.
func has_any_open(live_mask: PackedByteArray) -> bool:
	var n := mini(open.size(), live_mask.size())
	for s in n:
		if live_mask[s] == 0:
			continue
		if not (open[s] as Dictionary).is_empty():
			return true
	return false

## True if any slot marked non-zero in `live_mask` has an open or queued row
## belonging to the current level-up round (`in_round == true`).
func has_any_in_round(live_mask: PackedByteArray) -> bool:
	var n := mini(open.size(), live_mask.size())
	for s in n:
		if live_mask[s] == 0:
			continue
		var row: Dictionary = open[s]
		if not row.is_empty() and bool(row.get("in_round", false)):
			return true
		for qrow in (queue[s] as Array):
			if bool((qrow as Dictionary).get("in_round", false)):
				return true
	return false

static func _copy_packed_i32(v) -> PackedInt32Array:
	if v is PackedInt32Array:
		return (v as PackedInt32Array).duplicate()
	var out := PackedInt32Array()
	if v is Array:
		for x in (v as Array):
			out.append(int(x))
	return out

static func _copy_row(row: Dictionary) -> Dictionary:
	if row.is_empty():
		return {}
	return {
		"seq": int(row.get("seq", 0)),
		"kind": int(row.get("kind", OfferKind.LEVEL)),
		"in_round": bool(row.get("in_round", false)),
		"contents": _copy_packed_i32(row.get("contents", PackedInt32Array())),
		"rarities": _copy_packed_i32(row.get("rarities", PackedInt32Array())),
		"paid_rerolls": int(row.get("paid_rerolls", 0)),
		"deadline": int(row.get("deadline", -1)),
	}

## Deep-copy `open` and `queue` per slot as pure primitive `{open, queue}` dicts
## suitable for snapshot serialization.
func encode_rows() -> Array:
	var out := []
	for s in open.size():
		var enc_q := []
		for qrow in (queue[s] as Array):
			enc_q.append(_copy_row(qrow))
		out.append({
			"open": _copy_row(open[s]),
			"queue": enc_q,
		})
	return out

## Replace `open` and `queue` from deep-copied primitive `{open, queue}` entries.
func decode_rows(raw: Array) -> void:
	var n := open.size()
	for s in n:
		open[s] = {}
		queue[s] = []
		if s >= raw.size():
			continue
		var entry = raw[s]
		if typeof(entry) != TYPE_DICTIONARY:
			continue
		var o = (entry as Dictionary).get("open", {})
		if typeof(o) == TYPE_DICTIONARY and not (o as Dictionary).is_empty():
			open[s] = _copy_row(o)
		var q = (entry as Dictionary).get("queue", [])
		if typeof(q) == TYPE_ARRAY:
			var out_q := []
			for item in (q as Array):
				if typeof(item) == TYPE_DICTIONARY and not (item as Dictionary).is_empty():
					out_q.append(_copy_row(item))
			queue[s] = out_q
