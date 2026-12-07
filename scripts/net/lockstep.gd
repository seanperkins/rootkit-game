class_name Lockstep extends RefCounted

## The pure lockstep input ring. PURE, like the build layer: no scene tree, no
## engine singleton beyond RefCounted, no clock, no connection.
##
## It holds one input record per player slot for each of the last RING ticks, a
## LIVE-slot required mask, per-tick checksum reports, and the executed cursor.
## The simulation never advances a tick until every LIVE slot's record for it has
## arrived; that gate is the whole of lockstep, and it lives here so a headless
## suite can drive it with no viewport and no network.
##
## Tick convention (shared with transport, recovery, reconnect): `executed` is
## the first tick not yet consumed. Consuming record T advances it to T + 1; a
## checksum or snapshot labelled T describes state AFTER record T was applied, so
## a snapshot at T carries the next records (T, T + delay] and restoring it
## resumes at T + 1.

const RING := 128
const _MASK := RING - 1        # RING is a power of two, so tick & _MASK is tick % RING
const FLAG_SKILL := 1          # bit 0: active skill activation intent

var executed: int = 0
var delay: int = 0
var _required: int = 0         # bitmask of LIVE slots — the records ready() waits on

## A slot is PRESENT when its controller is connected (LIVE or DEAD), LIVE when
## it is also alive. `_required = _present_mask & _live_mask`. ABSENT is simply
## not present.
var _present_mask: int = 0
var _live_mask: int = 0

var _players: int = 1

# One ring cell per tick, holding all slots. Flat arrays indexed by
# cell * MAX_PLAYERS + slot: allocation-free, cache-coherent.
var _moves: PackedVector2Array
## The aim beside each move: a unit facing intent, or zero for "follow the
## movement". Stored verbatim like the move; the run sanitises on apply.
var _aims: PackedVector2Array
var _cards: PackedInt32Array
var _targets: PackedInt32Array
var _offers: PackedInt32Array
var _flags: PackedByteArray
## Absolute tick each cell currently holds, or -1 when empty.
var _tick_tag: PackedInt32Array
## Bitmask of slots whose record is present in each cell.
var _have: PackedInt32Array

## Per-tick checksum reports: tick -> {mask, hashes}. Reports are sparse (one per
## CHECKSUM_INTERVAL) so a dictionary is cheap; recovery prunes old ticks.
var _checksums: Dictionary = {}
## Lowest tick currently in `_checksums` with disagreeing hashes, or -1.
var _first_desync_tick := -1

func _init(players: int = 1, delay_value: int = 0) -> void:
	_players = clampi(players, 1, SessionRules.MAX_PLAYERS)
	delay = maxi(0, delay_value)
	var cells := RING * SessionRules.MAX_PLAYERS
	_moves = PackedVector2Array(); _moves.resize(cells)
	_aims = PackedVector2Array(); _aims.resize(cells)
	_cards = PackedInt32Array(); _cards.resize(cells)
	_targets = PackedInt32Array(); _targets.resize(cells)
	_offers = PackedInt32Array(); _offers.resize(cells)
	_flags = PackedByteArray(); _flags.resize(cells)
	_tick_tag = PackedInt32Array(); _tick_tag.resize(RING); _tick_tag.fill(-1)
	_have = PackedInt32Array(); _have.resize(RING)
	# Every roster slot starts LIVE and PRESENT; the run marks deaths, parks, and
	# returns as they happen.
	for slot in _players:
		_present_mask |= 1 << slot
		_live_mask |= 1 << slot
	_recompute_required()

func _recompute_required() -> void:
	_required = _present_mask & _live_mask

# ----------------------------------------------------------- slot roster ---

func mark_live(slot: int) -> void:
	if _valid_slot(slot):
		_live_mask |= 1 << slot
		_present_mask |= 1 << slot
		_recompute_required()

func mark_dead(slot: int) -> void:
	if _valid_slot(slot):
		_live_mask &= ~(1 << slot)      # still present: DEAD contributes to endings
		_recompute_required()

func mark_absent(slot: int) -> void:
	if _valid_slot(slot):
		_present_mask &= ~(1 << slot)
		_recompute_required()

func mark_present(slot: int) -> void:
	if _valid_slot(slot):
		_present_mask |= 1 << slot
		_recompute_required()

func _valid_slot(slot: int) -> bool:
	return slot >= 0 and slot < SessionRules.MAX_PLAYERS

# --------------------------------------------------------------- records ---

## Store one slot's immutable record for a tick. Returns true only when it is
## newly stored: a duplicate for a tick already held is a no-op returning false,
## an ABSENT slot returns false, and a tick outside (executed, executed + RING)
## is dropped. The record's field VALUES are stored verbatim — sanitation is the
## application's job, not the ring's.
func submit(slot: int, tick: int, move: Vector2, card: int, target: int,
		offer: int, aim: Vector2 = Vector2.ZERO, flags: int = 0) -> bool:
	if not _valid_slot(slot):
		return false
	if (_present_mask & (1 << slot)) == 0:
		return false                    # ABSENT slots submit nothing
	if tick < executed or tick >= executed + RING:
		return false                    # stale, or beyond the ring (exclusive)
	var cell := tick & _MASK
	if _tick_tag[cell] != tick:
		# A newer absolute tick aliases this cell: clear the stale content first.
		_tick_tag[cell] = tick
		_have[cell] = 0
	if (_have[cell] & (1 << slot)) != 0:
		return false                    # immutable: the record already stands
	var idx := cell * SessionRules.MAX_PLAYERS + slot
	_moves[idx] = move
	_aims[idx] = aim
	_cards[idx] = card
	_targets[idx] = target
	_offers[idx] = offer
	_flags[idx] = flags & 0xFF
	_have[cell] |= 1 << slot
	return true

## True when tick T can be consumed: its cell holds T, and every LIVE slot's
## record is present. With no LIVE slot required (all DEAD/ABSENT) a tick is ready
## immediately, so a no-LIVE terminal hold keeps lockstep and the ending barrier
## progressing rather than stalling.
func ready(tick: int) -> bool:
	var cell := tick & _MASK
	if _tick_tag[cell] != tick:
		return _required == 0
	return (_have[cell] & _required) == _required

## True when every required slot's record is present for every tick in
## (after_tick, after_tick + delay] — the window a recovery snapshot must carry
## so the restoring peer can resume at after_tick + 1 without waiting.
func has_window(after_tick: int) -> bool:
	for t in range(after_tick + 1, after_tick + delay + 1):
		var cell := t & _MASK
		if _tick_tag[cell] != t:
			return _required == 0
		if (_have[cell] & _required) != _required:
			return false
	return true

## The LIVE slots whose record for tick T has not arrived — what a stall notice
## names. Empty when the tick is ready.
func missing(tick: int) -> PackedInt32Array:
	var out := PackedInt32Array()
	var cell := tick & _MASK
	var have := _have[cell] if _tick_tag[cell] == tick else 0
	for slot in SessionRules.MAX_PLAYERS:
		var bit := 1 << slot
		if (_required & bit) != 0 and (have & bit) == 0:
			out.append(slot)
	return out

## Fill four caller-owned, MAX_PLAYERS-sized arrays with tick T's records in slot
## order and advance executed to T + 1. Allocation-free on the hot path. Returns
## false without touching executed if T is not the next tick or is not ready. The
## consumed cell is left tagged so the retained-report window and recovery can
## still read it; it recycles naturally when tick T + RING reuses it.
## `out_aims` and `out_flags` are optional: each is written only when it is at
## least MAX_PLAYERS long, so callers that do not read them are unchanged.
func take(tick: int, out_moves: PackedVector2Array, out_cards: PackedInt32Array,
		out_targets: PackedInt32Array, out_offers: PackedInt32Array,
		out_aims: PackedVector2Array = PackedVector2Array(),
		out_flags: PackedByteArray = PackedByteArray()) -> bool:
	if tick != executed:
		return false
	if not ready(tick):
		return false
	var cell := tick & _MASK
	var tagged := _tick_tag[cell] == tick
	var have := _have[cell] if tagged else 0
	var want_aims := out_aims.size() >= SessionRules.MAX_PLAYERS
	var want_flags := out_flags.size() >= SessionRules.MAX_PLAYERS
	for slot in SessionRules.MAX_PLAYERS:
		if tagged and (have & (1 << slot)) != 0:
			var idx := cell * SessionRules.MAX_PLAYERS + slot
			out_moves[slot] = _moves[idx]
			out_cards[slot] = _cards[idx]
			out_targets[slot] = _targets[idx]
			out_offers[slot] = _offers[idx]
			if want_aims:
				out_aims[slot] = _aims[idx]
			if want_flags:
				out_flags[slot] = _flags[idx]
		else:
			out_moves[slot] = Vector2.ZERO
			out_cards[slot] = -1
			out_targets[slot] = -1
			out_offers[slot] = -1
			if want_aims:
				out_aims[slot] = Vector2.ZERO
			if want_flags:
				out_flags[slot] = 0
	executed = tick + 1
	return true

## Prime ticks [first, last] with neutral records for every PRESENT slot, so the
## opening `delay` ticks of a session are immediately ready without any peer
## having sent input yet. Ticks outside the ring window are skipped.
func prime(first: int, last: int) -> void:
	for t in range(first, last + 1):
		if t < executed or t >= executed + RING:
			continue
		var cell := t & _MASK
		_tick_tag[cell] = t
		_have[cell] = _present_mask
		for slot in SessionRules.MAX_PLAYERS:
			var idx := cell * SessionRules.MAX_PLAYERS + slot
			_moves[idx] = Vector2.ZERO
			_aims[idx] = Vector2.ZERO
			_cards[idx] = -1
			_targets[idx] = -1
			_offers[idx] = -1
			_flags[idx] = 0

## Whether slot's record for tick T is in the ring. Parking reads this: the
## host parks a dropped slot at its first tick with no record.
func has_record(slot: int, tick: int) -> bool:
	var cell := tick & _MASK
	if _tick_tag[cell] != tick:
		return false
	return (_have[cell] & (1 << slot)) != 0

## Prime ONE slot's cells for [first, last] with neutral records, touching no
## other slot's. A returning slot is required from tick + 1 and cannot have
## sent anything yet: without this, ready(tick + 1) would stall forever.
func prime_slot(slot: int, first: int, last: int) -> void:
	if not _valid_slot(slot):
		return
	for t in range(first, last + 1):
		if t < executed or t >= executed + RING:
			continue
		var cell := t & _MASK
		if _tick_tag[cell] != t:
			_tick_tag[cell] = t
			_have[cell] = 0
		var idx := cell * SessionRules.MAX_PLAYERS + slot
		_moves[idx] = Vector2.ZERO
		_aims[idx] = Vector2.ZERO
		_cards[idx] = -1
		_targets[idx] = -1
		_offers[idx] = -1
		_flags[idx] = 0
		_have[cell] |= 1 << slot

# ------------------------------------------------------------- checksums ---

## Record a peer's state hash for a tick. Immutable per slot: a second report for
## the same slot and tick is a no-op returning false.
func submit_checksum(slot: int, tick: int, hash_value: int) -> bool:
	if not _valid_slot(slot):
		return false
	if not _checksums.has(tick):
		var hashes := PackedInt64Array()
		hashes.resize(SessionRules.MAX_PLAYERS)
		_checksums[tick] = {"mask": 0, "hashes": hashes}
	var rec: Dictionary = _checksums[tick]
	var bit := 1 << slot
	if (int(rec["mask"]) & bit) != 0:
		return false
	rec["hashes"][slot] = hash_value
	rec["mask"] = int(rec["mask"]) | bit
	var mask := int(rec["mask"])
	var hashes: PackedInt64Array = rec["hashes"]
	for other in SessionRules.MAX_PLAYERS:
		if other != slot and (mask & (1 << other)) != 0 and hashes[other] != hash_value:
			if _first_desync_tick < 0 or tick < _first_desync_tick:
				_first_desync_tick = tick
			break
	return true

## The first tick (ascending) at which two reporting slots disagree, or -1. Only
## slots that actually reported are compared; a tick with one report cannot
## disagree yet.
func desync_at() -> int:
	return _first_desync_tick

## Drop checksum reports for ticks at or before `tick`. Recovery calls this after
## a boundary so the report window does not grow without bound.
func prune_checksums(tick: int) -> void:
	for t in _checksums.keys():
		if t <= tick:
			_checksums.erase(t)
	if _first_desync_tick >= 0 and _first_desync_tick <= tick:
		_recompute_first_desync()

func _recompute_first_desync() -> void:
	_first_desync_tick = -1
	var ticks := _checksums.keys()
	ticks.sort()
	for t in ticks:
		var rec: Dictionary = _checksums[t]
		var mask := int(rec["mask"])
		var hashes: PackedInt64Array = rec["hashes"]
		var ref := 0
		var have_ref := false
		for slot in SessionRules.MAX_PLAYERS:
			if (mask & (1 << slot)) == 0:
				continue
			if not have_ref:
				ref = hashes[slot]
				have_ref = true
			elif hashes[slot] != ref:
				_first_desync_tick = int(t)
				return

# ------------------------------------------------- recovery ring window ---

## The ring's records for (after_tick, after_tick + delay] as flat primitive
## arrays, for a recovery snapshot to carry. Only slots that submitted a record
## appear; empty cells contribute nothing.
func snapshot_window(after_tick: int) -> Dictionary:
	var ticks := PackedInt32Array()
	var slots := PackedInt32Array()
	var moves := PackedVector2Array()
	var aims := PackedVector2Array()
	var cards := PackedInt32Array()
	var targets := PackedInt32Array()
	var offers := PackedInt32Array()
	var flags := PackedByteArray()
	for t in range(after_tick + 1, after_tick + delay + 1):
		var cell := t & _MASK
		if _tick_tag[cell] != t:
			continue
		for slot in SessionRules.MAX_PLAYERS:
			if (_have[cell] & (1 << slot)) == 0:
				continue
			var idx := cell * SessionRules.MAX_PLAYERS + slot
			ticks.append(t)
			slots.append(slot)
			moves.append(_moves[idx])
			aims.append(_aims[idx])
			cards.append(_cards[idx])
			targets.append(_targets[idx])
			offers.append(_offers[idx])
			flags.append(_flags[idx])
	return {"after": after_tick, "delay": delay, "ticks": ticks, "slots": slots,
		"moves": moves, "aims": aims, "cards": cards, "targets": targets,
		"offers": offers, "flags": flags}

## Validate the shape and equal parallel-array lengths of a serialized snapshot
## ring window without mutating anything. Used by run.gd's transactional
## pre-write check so a malformed `@ring` never lands after Pass 3 writes.
static func validate_window(raw) -> bool:
	if typeof(raw) != TYPE_DICTIONARY:
		return false
	var raw_ticks = raw.get("ticks", null)
	var raw_slots = raw.get("slots", null)
	var raw_moves = raw.get("moves", null)
	var raw_aims = raw.get("aims", null)
	var raw_cards = raw.get("cards", null)
	var raw_targets = raw.get("targets", null)
	var raw_offers = raw.get("offers", null)
	var raw_flags = raw.get("flags", null)
	if typeof(raw_ticks) != TYPE_PACKED_INT32_ARRAY \
			or typeof(raw_slots) != TYPE_PACKED_INT32_ARRAY \
			or typeof(raw_moves) != TYPE_PACKED_VECTOR2_ARRAY \
			or typeof(raw_aims) != TYPE_PACKED_VECTOR2_ARRAY \
			or typeof(raw_cards) != TYPE_PACKED_INT32_ARRAY \
			or typeof(raw_targets) != TYPE_PACKED_INT32_ARRAY \
			or typeof(raw_offers) != TYPE_PACKED_INT32_ARRAY \
			or typeof(raw_flags) != TYPE_PACKED_BYTE_ARRAY:
		return false
	var n: int = (raw_ticks as PackedInt32Array).size()
	if n > RING * SessionRules.MAX_PLAYERS:
		return false
	var moves: PackedVector2Array = raw_moves
	var aims: PackedVector2Array = raw_aims
	if (raw_slots as PackedInt32Array).size() != n \
			or moves.size() != n \
			or aims.size() != n \
			or (raw_cards as PackedInt32Array).size() != n \
			or (raw_targets as PackedInt32Array).size() != n \
			or (raw_offers as PackedInt32Array).size() != n \
			or (raw_flags as PackedByteArray).size() != n:
		return false
	for k in n:
		if not moves[k].is_finite() or not aims[k].is_finite():
			return false
	return true

## Merge a snapshot window into the ring WITHOUT overwriting any record already
## present — a cell whose record arrived on channel 0 while the snapshot was in
## flight on channel 1 is kept, because a record delivered once is never lost.
## Records outside (after_tick, after_tick + delay] or the ring window are
## ignored. Returns false on a malformed window rather than mutating partially.
func merge_window(raw, after_tick: int) -> bool:
	if not validate_window(raw):
		return false
	var ticks: PackedInt32Array = raw["ticks"]
	var slots: PackedInt32Array = raw["slots"]
	var moves: PackedVector2Array = raw["moves"]
	var aims: PackedVector2Array = raw["aims"]
	var cards: PackedInt32Array = raw["cards"]
	var targets: PackedInt32Array = raw["targets"]
	var offers: PackedInt32Array = raw["offers"]
	var flags: PackedByteArray = raw["flags"]
	var n: int = ticks.size()
	for k in n:
		var t: int = ticks[k]
		var slot: int = slots[k]
		if t <= after_tick or t > after_tick + delay:
			continue
		if not _valid_slot(slot):
			continue
		if t < executed or t >= executed + RING:
			continue
		var cell := t & _MASK
		if _tick_tag[cell] != t:
			_tick_tag[cell] = t
			_have[cell] = 0
		if (_have[cell] & (1 << slot)) != 0:
			continue                    # keep the record already delivered
		var idx := cell * SessionRules.MAX_PLAYERS + slot
		_moves[idx] = moves[k]
		_aims[idx] = aims[k]
		_cards[idx] = cards[k]
		_targets[idx] = targets[k]
		_offers[idx] = offers[k]
		_flags[idx] = flags[k]
		_have[cell] |= 1 << slot
	return true
