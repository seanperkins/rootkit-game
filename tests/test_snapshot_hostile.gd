extends SceneTree

## A snapshot is a peer's bytes, and a peer may be hostile. Every malformed
## payload here must be REFUSED — false, the live run untouched, no script
## error — and the movement sanitation rule that guards the eight bytes of
## input arriving sixty times a second is pinned alongside it.

var failures := 0
var finished := {}

const CASES := ["garbage_is_refused_untouched", "shapes_are_checked_before_writes",
	"movement_is_bounded_not_clamped", "offer_and_xp_invariants_are_validated"]

func _initialize() -> void:
	print("ROOTKIT — hostile snapshots\n")
	SaveGame.use_fresh_state()
	await garbage_is_refused_untouched()
	await shapes_are_checked_before_writes()
	await movement_is_bounded_not_clamped()
	await offer_and_xp_invariants_are_validated()
	print("")
	for c in CASES:
		if not finished.has(c):
			print("  FAIL  case '%s' never finished — it aborted part way" % c)
			failures += 1
	if failures == 0: print("  PASS — all cases")
	else: print("  FAIL — %d assertion(s)" % failures)
	quit(1 if failures > 0 else 0)

func _check(label: String, got, want) -> void:
	if got == want:
		print("  ok    %s" % label)
	else:
		print("  FAIL  %s — got %s, want %s" % [label, got, want])
		failures += 1

func _run() -> Node2D:
	var r: Node2D = load("res://scenes/run.tscn").instantiate()
	root.add_child(r)
	await process_frame
	r.set_physics_process(false)
	r.input_override = Vector2.ZERO
	return r

func _done(r: Node2D, name: String) -> void:
	r.free()
	await process_frame
	finished[name] = true

## Refuse `bytes` and prove the run did not move: same hash before and after.
func _refused(r: Node2D, label: String, bytes: PackedByteArray) -> void:
	var before: int = r._state_hash()
	var ok: bool = r.restore_state(bytes, r.tick)
	_check("%s is refused" % label, ok, false)
	_check("%s left the run untouched" % label, r._state_hash(), before)

func garbage_is_refused_untouched() -> void:
	var r: Node2D = await _run()
	var good: PackedByteArray = r.serialize_state(r.tick)
	_refused(r, "an empty payload", PackedByteArray())
	_refused(r, "a truncated payload", good.slice(0, good.size() / 2))
	var random := PackedByteArray()
	var rng := RandomNumberGenerator.new()
	rng.seed = 99
	for k in 4096:
		random.append(rng.randi_range(0, 255))
	_refused(r, "random bytes", random)
	_refused(r, "a non-dictionary root", var_to_bytes([1, 2, 3]))
	_refused(r, "a dictionary with no fields", var_to_bytes({"v": 1, "tick": r.tick}))
	var wrong_version = bytes_to_var(good)
	wrong_version["v"] = SessionRules.SNAPSHOT_VERSION + 1
	_refused(r, "a wrong version", var_to_bytes(wrong_version))
	var wrong_tick = bytes_to_var(good)
	wrong_tick["tick"] = r.tick + 7
	_refused(r, "a mislabelled tick", var_to_bytes(wrong_tick))
	var oversized := PackedByteArray()
	oversized.resize(SessionRules.SNAPSHOT_MAX + 1)
	_refused(r, "a payload over SNAPSHOT_MAX", oversized)
	await _done(r, "garbage_is_refused_untouched")

## Find the SNAPSHOT-field index of an entry by object key and property.
func _field_index(r: Node2D, key: String, prop: String) -> int:
	var k := 0
	for entry in r.STATE_FIELDS:
		if (int(entry[2]) & r.SNAPSHOT) == 0:
			continue
		if entry[0] == key and entry[1] == prop:
			return k
		k += 1
	return -1

func _mutated(r: Node2D, key: String, prop: String, value) -> PackedByteArray:
	var d = bytes_to_var(r.serialize_state(r.tick))
	d["fields"][_field_index(r, key, prop)] = value
	return var_to_bytes(d)

func shapes_are_checked_before_writes() -> void:
	var r: Node2D = await _run()
	# At least one enemy, so a shorter parallel array is actually shorter.
	if r.enemies.count == 0:
		var e: int = r.enemies.spawn(Vector2(300, 0), Vector2.ZERO, 50.0, 12.0, 0)
		r._spawn_enemy_state(e, 50.0)
	_refused(r, "an enemy count over capacity",
		_mutated(r, "enemies", "count", r.MAX_ENEMIES + 1))
	_refused(r, "a negative count", _mutated(r, "enemies", "count", -1))
	var short := PackedVector2Array()
	short.resize(maxi(r.enemies.count - 1, 0))
	_refused(r, "a parallel array shorter than its count",
		_mutated(r, "enemies", "pos", short))
	var wrong_type := PackedInt32Array()
	wrong_type.resize(r.enemies.count)
	_refused(r, "a parallel array of the wrong type",
		_mutated(r, "enemies", "pos", wrong_type))
	_refused(r, "a bad phase enum", _mutated(r, "run", "phase", 7))
	var bad_slots := PackedByteArray()
	bad_slots.resize(SessionRules.MAX_PLAYERS)
	bad_slots.fill(9)
	_refused(r, "a bad slot state", _mutated(r, "run", "slot_state", bad_slots))
	var too_many_players := PackedFloat32Array()
	too_many_players.resize(SessionRules.MAX_PLAYERS + 1)
	_refused(r, "a fixed array of the wrong size",
		_mutated(r, "run", "player_health", too_many_players))
	_refused(r, "an out-of-range arena", _mutated(r, "terrain", "current", 99))
	_refused(r, "an offer table of the wrong shape",
		_mutated(r, "offers", "@offers", [1, 2, 3]))
	_refused(r, "a caches payload of the wrong shape",
		_mutated(r, "caches", "@caches", [1, 2, 3]))
	var bad_caches: Dictionary = r.caches.to_dict()
	bad_caches["cache_count"] = ArenaCaches.MAX_CACHES + 1
	_refused(r, "a caches payload with cache_count over cap",
		_mutated(r, "caches", "@caches", bad_caches))
	var bad_cache_hp: Dictionary = r.caches.to_dict()
	bad_cache_hp["cache_hp"][0] = bad_cache_hp["cache_max_hp"][0] + 5.0
	_refused(r, "a caches payload with hp > max_hp",
		_mutated(r, "caches", "@caches", bad_cache_hp))
	_refused(r, "a negative out-of-range _magnet_slot",
		_mutated(r, "run", "_magnet_slot", -2))
	_refused(r, "an over-cap _magnet_slot",
		_mutated(r, "run", "_magnet_slot", SessionRules.MAX_PLAYERS))
	_refused(r, "a negative _magnet_timer",
		_mutated(r, "run", "_magnet_timer", -0.5))
	_refused(r, "an oversized _magnet_timer",
		_mutated(r, "run", "_magnet_timer", 99.0))
	_refused(r, "a NaN _magnet_timer",
		_mutated(r, "run", "_magnet_timer", NAN))
	_refused(r, "a string where a number belongs", _mutated(r, "run", "level", "nine"))
	# And the unmodified snapshot is still accepted, so the refusals above are
	# the checks and not a broken codec.
	_check("the untouched snapshot restores",
		r.restore_state(r.serialize_state(r.tick), r.tick), true)
	await _done(r, "shapes_are_checked_before_writes")

## Exactly at MOVE_COMPONENT_MAX is preserved; anything past it, or non-finite,
## makes the WHOLE move zero. Never clamped to the bound: a hostile peer must
## not get a free maximum-speed input out of an oversized one.
func movement_is_bounded_not_clamped() -> void:
	var r: Node2D = await _run()
	var cap := SessionRules.MOVE_COMPONENT_MAX
	_check("at the cap, preserved", r._sanitise_move(Vector2(cap, cap)), Vector2(cap, cap))
	_check("a hair over on x zeroes both", r._sanitise_move(Vector2(cap + 0.001, 0.5)),
		Vector2.ZERO)
	_check("a hair over on y zeroes both", r._sanitise_move(Vector2(0.5, -cap - 0.001)),
		Vector2.ZERO)
	_check("NaN zeroes the move", r._sanitise_move(Vector2(NAN, 0.0)), Vector2.ZERO)
	_check("INF zeroes the move", r._sanitise_move(Vector2(0.0, INF)), Vector2.ZERO)
	_check("a finite 1e30 zeroes the move", r._sanitise_move(Vector2(1e30, 0.0)),
		Vector2.ZERO)
	await _done(r, "movement_is_bounded_not_clamped")

func _run_timed(timeout: int) -> Node2D:
	var rows := [{"slot": 0, "name": "p0", "counters": SaveGame.session_counters()}]
	var desc := NetworkSession.validate_descriptor({
		"protocol": SessionRules.PROTOCOL, "session_id": 1, "seed": 20260830,
		"delay": 0, "choice_timeout": timeout, "roster": rows})
	var r: Node2D = load("res://scenes/run.tscn").instantiate()
	r.configure_session(NetworkSession.create(desc, 0, NetworkSession.Role.HOST))
	root.add_child(r)
	await process_frame
	r.set_physics_process(false)
	r.input_override = Vector2.ZERO
	return r

func _mutated_multi(r: Node2D, edits: Array) -> PackedByteArray:
	var d = bytes_to_var(r.serialize_state(r.tick))
	for pair in edits:
		d["fields"][_field_index(r, pair[0], pair[1])] = pair[2]
	return var_to_bytes(d)

func offer_and_xp_invariants_are_validated() -> void:
	# 1. Timed session: open offer with deadline == -1 must be rejected.
	var rt: Node2D = await _run_timed(120)
	rt._offer_cards(0)
	var rows_timed = bytes_to_var(rt.serialize_state(rt.tick))
	var offers_idx := _field_index(rt, "offers", "@offers")
	rows_timed["fields"][offers_idx][0]["open"]["deadline"] = -1
	_refused(rt, "open timed offer with deadline == -1", var_to_bytes(rows_timed))
	rt.free()
	await process_frame

	# 2. Solo run with open card offer + queued card offer.
	var r: Node2D = await _run()
	r.salvage = 50
	r._offer_cards(0)
	r._offer_cards(0, r.CardMode.RANK_ONLY)
	var base_raw = bytes_to_var(r.serialize_state(r.tick))
	var idx_offers := _field_index(r, "offers", "@offers")
	var idx_seq := _field_index(r, "offers", "seq")
	var idx_rerolls := _field_index(r, "offers", "rerolls_left")
	var idx_banishes := _field_index(r, "offers", "banishes_left")
	var idx_banished := _field_index(r, "offers", "banished")
	var idx_round := _field_index(r, "offers", "round_open")
	var idx_pending := _field_index(r, "run", "pending_levels")
	var idx_paused := _field_index(r, "run", "paused")
	var idx_banked := _field_index(r, "run", "@banked")

	# Out-of-range _xp_rem (-1 and 20).
	_refused(r, "negative _xp_rem", _mutated(r, "run", "_xp_rem", -1))
	_refused(r, "_xp_rem >= XP_SCALE", _mutated(r, "run", "_xp_rem", r.XP_SCALE))

	# Out-of-range counters: seq, rerolls_left, banishes_left, paid_rerolls, _banked.salvage > salvage.
	var bad_seq: PackedInt32Array = base_raw["fields"][idx_seq].duplicate()
	bad_seq[0] = OfferManager.SEQ_MAX
	_refused(r, "seq >= SEQ_MAX", _mutated(r, "offers", "seq", bad_seq))
	var stale_seq: PackedInt32Array = base_raw["fields"][idx_seq].duplicate()
	stale_seq[0] = int(base_raw["fields"][idx_offers][0]["open"]["seq"]) + 2
	_refused(r, "open seq behind candidate_seq", _mutated(r, "offers", "seq", stale_seq))
	var bad_rr: PackedInt32Array = base_raw["fields"][idx_rerolls].duplicate()
	bad_rr[0] = 9
	_refused(r, "rerolls_left > 8", _mutated(r, "offers", "rerolls_left", bad_rr))
	var bad_bn: PackedInt32Array = base_raw["fields"][idx_banishes].duplicate()
	bad_bn[0] = 8
	_refused(r, "banishes_left > 7", _mutated(r, "offers", "banishes_left", bad_bn))
	var d_paid = bytes_to_var(r.serialize_state(r.tick))
	d_paid["fields"][idx_offers][0]["open"]["paid_rerolls"] = OfferManager.PAID_REROLL_MAX + 1
	_refused(r, "paid_rerolls > PAID_REROLL_MAX", var_to_bytes(d_paid))
	var d_bank = bytes_to_var(r.serialize_state(r.tick))
	d_bank["fields"][idx_banked][0][0] = r.salvage + 1
	_refused(r, "_banked.salvage > salvage", var_to_bytes(d_bank))

	# Open card offer with locked module.
	var locked_code := int(r._module_index[ModuleTable.LOCKED[0]])
	var d_locked = bytes_to_var(r.serialize_state(r.tick))
	d_locked["fields"][idx_offers][0]["open"]["contents"][0] = locked_code
	_refused(r, "open card offer with locked module", var_to_bytes(d_locked))

	# Open card offer with unheld fused module code.
	var d_unheld = bytes_to_var(r.serialize_state(r.tick))
	d_unheld["fields"][idx_offers][0]["open"]["contents"][0] = OfferManager.FUSED_BASE
	_refused(r, "open card offer with unheld fused code", var_to_bytes(d_unheld))

	# Open card offer containing a banished module code.
	var d_ban_open = bytes_to_var(r.serialize_state(r.tick))
	var shown0: int = d_ban_open["fields"][idx_offers][0]["open"]["contents"][0]
	d_ban_open["fields"][idx_banished][0] = PackedInt32Array([shown0])
	_refused(r, "open card offer containing banished code", var_to_bytes(d_ban_open))

	# Open card offer with duplicate non-salvage codes.
	var d_dup = bytes_to_var(r.serialize_state(r.tick))
	d_dup["fields"][idx_offers][0]["open"]["contents"][1] = shown0
	_refused(r, "open card offer with duplicate non-salvage codes", var_to_bytes(d_dup))

	# Open card offer with SALVAGE_CODE having non-STANDARD rarity.
	var d_srar = bytes_to_var(r.serialize_state(r.tick))
	d_srar["fields"][idx_offers][0]["open"]["contents"][2] = OfferManager.SALVAGE_CODE
	d_srar["fields"][idx_offers][0]["open"]["rarities"][2] = OfferManager.Rarity.RARE
	_refused(r, "open SALVAGE_CODE with RARE rarity", var_to_bytes(d_srar))

	# Queued card offer with duplicate non-salvage codes.
	var d_qdup = bytes_to_var(r.serialize_state(r.tick))
	var q0: int = d_qdup["fields"][idx_offers][0]["queue"][0]["contents"][0]
	d_qdup["fields"][idx_offers][0]["queue"][0]["contents"][1] = q0
	_refused(r, "queued card offer with duplicate non-salvage codes", var_to_bytes(d_qdup))

	# Queued card offer with SALVAGE_CODE having non-STANDARD rarity.
	var d_qsrar = bytes_to_var(r.serialize_state(r.tick))
	d_qsrar["fields"][idx_offers][0]["queue"][0]["contents"][2] = OfferManager.SALVAGE_CODE
	d_qsrar["fields"][idx_offers][0]["queue"][0]["rarities"][2] = OfferManager.Rarity.EPIC
	_refused(r, "queued SALVAGE_CODE with EPIC rarity", var_to_bytes(d_qsrar))

	# Non-empty queue with empty open offer.
	var d_orphan_q = bytes_to_var(r.serialize_state(r.tick))
	d_orphan_q["fields"][idx_offers][0]["open"] = {}
	d_orphan_q["fields"][idx_paused] = false
	_refused(r, "non-empty queue with empty open offer", var_to_bytes(d_orphan_q))

	# Inconsistent round_open / in_round / pending_levels / paused.
	var d_round_no_row = bytes_to_var(r.serialize_state(r.tick))
	d_round_no_row["fields"][idx_round] = true
	d_round_no_row["fields"][idx_pending] = 1
	_refused(r, "round_open true with no in_round rows", var_to_bytes(d_round_no_row))

	var d_round_no_lvl = bytes_to_var(r.serialize_state(r.tick))
	d_round_no_lvl["fields"][idx_offers][0]["open"]["in_round"] = true
	d_round_no_lvl["fields"][idx_round] = true
	d_round_no_lvl["fields"][idx_pending] = 0
	_refused(r, "round_open true with pending_levels == 0", var_to_bytes(d_round_no_lvl))

	var d_two_in_round = bytes_to_var(r.serialize_state(r.tick))
	d_two_in_round["fields"][idx_offers][0]["open"]["in_round"] = true
	d_two_in_round["fields"][idx_offers][0]["queue"][0]["in_round"] = true
	d_two_in_round["fields"][idx_round] = true
	d_two_in_round["fields"][idx_pending] = 2
	_refused(r, "two in_round rows on same slot", var_to_bytes(d_two_in_round))

	var d_unpaused = bytes_to_var(r.serialize_state(r.tick))
	d_unpaused["fields"][idx_paused] = false
	_refused(r, "paused == false while offer open", var_to_bytes(d_unpaused))

	# Open FUSION offer with mismatched/un-fusable pair.
	var d_bad_fuse = bytes_to_var(r.serialize_state(r.tick))
	d_bad_fuse["fields"][idx_offers][0]["open"]["kind"] = r.OfferKind.FUSION
	d_bad_fuse["fields"][idx_offers][0]["open"]["contents"] = PackedInt32Array([0, 0])
	d_bad_fuse["fields"][idx_offers][0]["open"]["rarities"] = PackedInt32Array()
	_refused(r, "mismatched open FUSION pair", var_to_bytes(d_bad_fuse))

	# Unheld fused code in banished[0] and non-empty banished[1] on null slot.
	var d_ban_fused = bytes_to_var(r.serialize_state(r.tick))
	d_ban_fused["fields"][idx_banished][0] = PackedInt32Array([OfferManager.FUSED_BASE])
	_refused(r, "unheld fused code in banished[0]", var_to_bytes(d_ban_fused))

	var d_ban_null = bytes_to_var(r.serialize_state(r.tick))
	d_ban_null["fields"][idx_banished][1] = PackedInt32Array([0])
	_refused(r, "non-empty banished on unused slot", var_to_bytes(d_ban_null))

	# Clean snapshot still restores.
	_check("valid offer snapshot restores cleanly",
		r.restore_state(r.serialize_state(r.tick), r.tick), true)
	await _done(r, "offer_and_xp_invariants_are_validated")
