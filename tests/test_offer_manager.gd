extends SceneTree

## Pure unit tests for OfferManager: enums, constants, charge scaling, reroll
## costs, card-code predicates, deterministic rarity rolls, row lifecycle,
## banish tracking, live-mask round queries, and snapshot row encoding.

const EXPECTED_CHECKS := 148

var failures := 0
var checks := 0

func _initialize() -> void:
	print("ROOTKIT — offer manager\n")
	enums_and_constants()
	starting_charges_progression()
	reroll_cost_escalation()
	card_code_predicates()
	rarity_rolling()
	make_row_and_lifecycle()
	banish_tracking()
	round_and_open_queries()
	encode_decode_round_trip()
	print("")
	if checks != EXPECTED_CHECKS:
		print("  FAIL — ran %d checks, expected %d (a function aborted early)"
			% [checks, EXPECTED_CHECKS])
		failures += 1
	if failures == 0: print("  PASS — all cases")
	else: print("  FAIL — %d assertion(s)" % failures)
	quit(1 if failures > 0 else 0)

func _check(label: String, got, want) -> void:
	checks += 1
	if got == want or (got is float and want is float and abs(got - want) < 1e-5):
		print("  ok    %s" % label)
	else:
		print("  FAIL  %s — got %s, want %s" % [label, got, want])
		failures += 1

func _rng(seed_val: int) -> RandomNumberGenerator:
	var r := RandomNumberGenerator.new()
	r.seed = seed_val
	return r

func enums_and_constants() -> void:
	_check("OfferKind.LEVEL", OfferManager.OfferKind.LEVEL, 0)
	_check("OfferKind.SEEDED", OfferManager.OfferKind.SEEDED, 1)
	_check("OfferKind.RANK_ONLY", OfferManager.OfferKind.RANK_ONLY, 2)
	_check("OfferKind.FUSION", OfferManager.OfferKind.FUSION, 3)
	_check("OfferKind.ROUTE", OfferManager.OfferKind.ROUTE, 4)
	_check("CardMode.NORMAL", OfferManager.CardMode.NORMAL, 0)
	_check("CardMode.SEEDED", OfferManager.CardMode.SEEDED, 1)
	_check("CardMode.RANK_ONLY", OfferManager.CardMode.RANK_ONLY, 2)
	_check("Rarity.STANDARD", OfferManager.Rarity.STANDARD, 0)
	_check("Rarity.RARE", OfferManager.Rarity.RARE, 1)
	_check("Rarity.EPIC", OfferManager.Rarity.EPIC, 2)
	_check("CHOICE_DECLINE", OfferManager.CHOICE_DECLINE, -2)
	_check("CHOICE_REROLL", OfferManager.CHOICE_REROLL, -3)
	_check("CHOICE_BANISH", OfferManager.CHOICE_BANISH, -4)
	_check("SALVAGE_CODE", OfferManager.SALVAGE_CODE, -1)
	_check("FUSED_BASE", OfferManager.FUSED_BASE, -2)
	_check("RARITY_RARE_CHANCE", OfferManager.RARITY_RARE_CHANCE, 0.18)
	_check("RARITY_EPIC_CHANCE", OfferManager.RARITY_EPIC_CHANCE, 0.05)
	_check("OVERFLOW_SALVAGE", OfferManager.OVERFLOW_SALVAGE, 20)
	_check("DECLINE_SALVAGE", OfferManager.DECLINE_SALVAGE, 25)
	_check("FALLBACK_SALVAGE", OfferManager.FALLBACK_SALVAGE, 50)
	_check("REROLL_COSTS", OfferManager.REROLL_COSTS, [15, 30, 45])
	_check("BASE_REROLLS", OfferManager.BASE_REROLLS, 2)
	_check("BASE_BANISHES", OfferManager.BASE_BANISHES, 2)
	_check("TARGETED_ODDS", OfferManager.TARGETED_ODDS, 0.70)
	_check("SEQ_MAX", OfferManager.SEQ_MAX, 0x3FFFFFFF)
	_check("PAID_REROLL_MAX", OfferManager.PAID_REROLL_MAX, 1000)

func starting_charges_progression() -> void:
	var want_rerolls := [2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7]
	var want_banishes := [2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7]
	for rank in range(0, 11):
		_check("starting_rerolls(rank %d)" % rank,
			OfferManager.starting_rerolls(rank), want_rerolls[rank])
		_check("starting_banishes(rank %d)" % rank,
			OfferManager.starting_banishes(rank), want_banishes[rank])
	_check("starting_rerolls clamps negative", OfferManager.starting_rerolls(-5), 2)
	_check("starting_banishes clamps negative", OfferManager.starting_banishes(-5), 2)
	_check("starting_rerolls clamps above BUFF_MAX", OfferManager.starting_rerolls(99), 7)
	_check("starting_banishes clamps above BUFF_MAX", OfferManager.starting_banishes(99), 7)

	var om := OfferManager.new()
	om.init_slot_charges(1, 5)
	_check("init_slot_charges sets rerolls on target slot", om.rerolls_left[1], 5)
	_check("init_slot_charges sets banishes on target slot", om.banishes_left[1], 4)
	_check("init_slot_charges leaves other slots untouched", om.rerolls_left[0], 0)
	om.init_slot_charges(-1, 5)
	om.init_slot_charges(99, 5)
	_check("init_slot_charges ignores out-of-range slots", om.rerolls_left[1], 5)

func reroll_cost_escalation() -> void:
	_check("reroll_cost(-1)", OfferManager.reroll_cost(-1), 15)
	_check("reroll_cost(0)", OfferManager.reroll_cost(0), 15)
	_check("reroll_cost(1)", OfferManager.reroll_cost(1), 30)
	_check("reroll_cost(2)", OfferManager.reroll_cost(2), 45)
	_check("reroll_cost(5)", OfferManager.reroll_cost(5), 45)
	_check("reroll_cost(100)", OfferManager.reroll_cost(100), 45)

func card_code_predicates() -> void:
	# Regular modules: 0..29
	_check("regular 0 valid", OfferManager.is_valid_card_code(0, 30, 20), true)
	_check("regular 29 valid", OfferManager.is_valid_card_code(29, 30, 20), true)
	_check("regular 30 invalid", OfferManager.is_valid_card_code(30, 30, 20), false)
	_check("regular 0 banishable", OfferManager.is_banishable_code(0, 30, 20), true)
	_check("regular 29 banishable", OfferManager.is_banishable_code(29, 30, 20), true)
	_check("regular 30 not banishable", OfferManager.is_banishable_code(30, 30, 20), false)
	# Salvage: -1
	_check("salvage -1 valid", OfferManager.is_valid_card_code(-1, 30, 20), true)
	_check("salvage -1 not banishable", OfferManager.is_banishable_code(-1, 30, 20), false)
	# Fused modules: -2..-21
	_check("fused -2 valid", OfferManager.is_valid_card_code(-2, 30, 20), true)
	_check("fused -21 valid", OfferManager.is_valid_card_code(-21, 30, 20), true)
	_check("fused -22 invalid", OfferManager.is_valid_card_code(-22, 30, 20), false)
	_check("fused -2 banishable", OfferManager.is_banishable_code(-2, 30, 20), true)
	_check("fused -21 banishable", OfferManager.is_banishable_code(-21, 30, 20), true)
	_check("fused -22 not banishable", OfferManager.is_banishable_code(-22, 30, 20), false)
	# Empty tables edge case
	_check("empty tables admit salvage", OfferManager.is_valid_card_code(-1, 0, 0), true)
	_check("empty tables reject 0", OfferManager.is_valid_card_code(0, 0, 0), false)
	_check("empty tables reject -2", OfferManager.is_banishable_code(-2, 0, 0), false)

func rarity_rolling() -> void:
	var r_salvage := _rng(42)
	var before_state := r_salvage.state
	_check("SALVAGE_CODE always rolls STANDARD",
		OfferManager.roll_rarity(OfferManager.SALVAGE_CODE, r_salvage),
		OfferManager.Rarity.STANDARD)
	_check("SALVAGE_CODE does not advance RNG state", r_salvage.state, before_state)
	_check("null rng falls back to STANDARD",
		OfferManager.roll_rarity(0, null), OfferManager.Rarity.STANDARD)

	var a := _rng(20261202)
	var b := _rng(20261202)
	var all_match := true
	var counts := [0, 0, 0]
	for i in 2000:
		var ra := OfferManager.roll_rarity(i % 30, a)
		var rb := OfferManager.roll_rarity(i % 30, b)
		if ra != rb:
			all_match = false
		counts[ra] += 1
	_check("roll_rarity is deterministic for identical seeds", all_match, true)
	_check("EPIC frequency near 5% (50..160 / 2000)",
		counts[OfferManager.Rarity.EPIC] >= 50 and counts[OfferManager.Rarity.EPIC] <= 160, true)
	_check("RARE frequency near 18% (280..440 / 2000)",
		counts[OfferManager.Rarity.RARE] >= 280 and counts[OfferManager.Rarity.RARE] <= 440, true)
	_check("STANDARD frequency near 77% (1440..1640 / 2000)",
		counts[OfferManager.Rarity.STANDARD] >= 1440 and counts[OfferManager.Rarity.STANDARD] <= 1640, true)

func make_row_and_lifecycle() -> void:
	var src_c := PackedInt32Array([1, 2, 3])
	var src_r := PackedInt32Array([0, 1, 2])
	var row := OfferManager.make_row(OfferManager.OfferKind.LEVEL, src_c, src_r, true)
	src_c[0] = 99
	src_r[0] = 2
	_check("make_row seq starts 0", row["seq"], 0)
	_check("make_row kind", row["kind"], OfferManager.OfferKind.LEVEL)
	_check("make_row in_round", row["in_round"], true)
	_check("make_row paid_rerolls starts 0", row["paid_rerolls"], 0)
	_check("make_row deadline starts -1", row["deadline"], -1)
	_check("make_row isolates contents copy", (row["contents"] as PackedInt32Array)[0], 1)
	_check("make_row isolates rarities copy", (row["rarities"] as PackedInt32Array)[0], 0)

	var om := OfferManager.new()
	_check("default slot count equals MAX_PLAYERS", om.seq.size(), SessionRules.MAX_PLAYERS)
	_check("round_open starts false", om.round_open, false)
	_check("open[0] starts empty", (om.open[0] as Dictionary).is_empty(), true)
	_check("queue[0] starts empty", (om.queue[0] as Array).is_empty(), true)

	# First enqueue opens immediately with fresh seq and deadline.
	var opened := om.enqueue(0, row, 100, 1800)
	_check("first enqueue opens immediately", opened, true)
	_check("open[0] gets seq 1", int(om.open[0]["seq"]), 1)
	_check("om.seq[0] incremented to 1", om.seq[0], 1)
	_check("open[0] deadline stamped", int(om.open[0]["deadline"]), 1900)
	_check("queue[0] remains empty", (om.queue[0] as Array).size(), 0)

	# Second enqueue queues behind open[0] and zeroes seq/deadline/paid_rerolls.
	var row2 := OfferManager.make_row(OfferManager.OfferKind.RANK_ONLY,
		PackedInt32Array([4, 5, 6]), PackedInt32Array([0, 0, 0]), false)
	row2["seq"] = 77
	row2["deadline"] = 500
	row2["paid_rerolls"] = 3
	var opened2 := om.enqueue(0, row2, 120, 1800)
	_check("second enqueue queues", opened2, false)
	_check("queue[0] has 1 item", (om.queue[0] as Array).size(), 1)
	var q0: Dictionary = om.queue[0][0]
	_check("queued row seq forced to 0", int(q0["seq"]), 0)
	_check("queued row deadline forced to -1", int(q0["deadline"]), -1)
	_check("queued row paid_rerolls forced to 0", int(q0["paid_rerolls"]), 0)
	_check("seq[0] unchanged when queueing", om.seq[0], 1)

	# Promoting via open_now allocates fresh seq and stamps new deadline (solo timeout <= 0 -> -1).
	var next_row: Dictionary = (om.queue[0] as Array).pop_front()
	om.open_now(0, next_row, 250, 0)
	_check("promoted row gets fresh seq 2", int(om.open[0]["seq"]), 2)
	_check("promoted row solo deadline is -1", int(om.open[0]["deadline"]), -1)
	_check("other slot seq stays 0", om.seq[1], 0)

	# SEQ_MAX cap guard.
	om.seq[2] = OfferManager.SEQ_MAX - 2
	_check("allocate_seq reaches SEQ_MAX - 1", om.allocate_seq(2), OfferManager.SEQ_MAX - 1)
	_check("allocate_seq stays strictly under SEQ_MAX", om.allocate_seq(2), OfferManager.SEQ_MAX - 1)

func banish_tracking() -> void:
	var om := OfferManager.new()
	_check("not banished initially", om.is_banished(0, 5), false)
	om.add_banish(0, 5)
	om.add_banish(0, -3)
	om.add_banish(0, 5) # idempotent duplicate
	_check("regular code banished", om.is_banished(0, 5), true)
	_check("fused code banished", om.is_banished(0, -3), true)
	_check("duplicate add_banish is idempotent", (om.banished[0] as PackedInt32Array).size(), 2)
	_check("banish is slot-isolated", om.is_banished(1, 5), false)

func round_and_open_queries() -> void:
	var om := OfferManager.new()
	var live_01 := PackedByteArray([1, 1, 0, 0])
	var live_none := PackedByteArray([0, 0, 0, 0])
	_check("empty manager has_any_open false", om.has_any_open(live_01), false)
	_check("empty manager has_any_in_round false", om.has_any_in_round(live_01), false)

	# Open non-round offer on non-live slot 2 -> ignored by live_01.
	om.enqueue(2, OfferManager.make_row(OfferManager.OfferKind.LEVEL,
		PackedInt32Array([0, 1, 2]), PackedInt32Array([0, 0, 0]), true), 10, 0)
	_check("has_any_open ignores non-live slot", om.has_any_open(live_01), false)
	_check("has_any_in_round ignores non-live slot", om.has_any_in_round(live_01), false)

	# Open non-round Block SEEDED on live slot 0 -> open true, in_round false.
	om.enqueue(0, OfferManager.make_row(OfferManager.OfferKind.SEEDED,
		PackedInt32Array([0, 1, 2]), PackedInt32Array([0, 0, 0]), false), 10, 0)
	_check("has_any_open sees live SEEDED", om.has_any_open(live_01), true)
	_check("has_any_in_round false for non-round SEEDED", om.has_any_in_round(live_01), false)

	# Queue an in_round FUSION behind slot 0's SEEDED -> has_any_in_round sees queued FUSION!
	om.enqueue(0, OfferManager.make_row(OfferManager.OfferKind.FUSION,
		PackedInt32Array([0, 3]), PackedInt32Array(), true), 10, 0)
	_check("has_any_in_round sees queued in_round FUSION", om.has_any_in_round(live_01), true)

	# Clear slot 0, open in_round FUSION directly on live slot 1 -> detected!
	om.open[0] = {}
	(om.queue[0] as Array).clear()
	om.enqueue(1, OfferManager.make_row(OfferManager.OfferKind.FUSION,
		PackedInt32Array([0, 1]), PackedInt32Array(), true), 20, 0)
	_check("has_any_in_round sees open in_round FUSION", om.has_any_in_round(live_01), true)
	_check("has_any_open false when no slots live", om.has_any_open(live_none), false)
	_check("has_any_in_round false when no slots live", om.has_any_in_round(live_none), false)

func encode_decode_round_trip() -> void:
	var src := OfferManager.new()
	var r0 := OfferManager.make_row(OfferManager.OfferKind.LEVEL,
		PackedInt32Array([0, 4, -2]), PackedInt32Array([0, 1, 2]), true)
	src.enqueue(0, r0, 50, 1800)
	src.open[0]["paid_rerolls"] = 2
	var q0 := OfferManager.make_row(OfferManager.OfferKind.FUSION,
		PackedInt32Array([0, 5, 1, 9]), PackedInt32Array(), false)
	src.enqueue(0, q0, 55, 1800)
	var r2 := OfferManager.make_row(OfferManager.OfferKind.ROUTE,
		PackedInt32Array([0, 1, 2]), PackedInt32Array(), false)
	src.enqueue(2, r2, 60, 0)

	var encoded := src.encode_rows()
	_check("encode_rows has MAX_PLAYERS entries", encoded.size(), SessionRules.MAX_PLAYERS)
	# Round-trip through Godot binary serialization (primitives only).
	var wire := var_to_bytes(encoded)
	var decoded_wire = bytes_to_var(wire)
	_check("wire bytes decode to Array", typeof(decoded_wire) == TYPE_ARRAY, true)

	# Mutate encoded copy and verify src is isolated.
	encoded[0]["open"]["paid_rerolls"] = 99
	var c_mut: PackedInt32Array = encoded[0]["open"]["contents"]
	c_mut[0] = 777
	encoded[0]["open"]["contents"] = c_mut
	_check("mutating encode_rows output does not mutate src paid_rerolls",
		int(src.open[0]["paid_rerolls"]), 2)
	_check("mutating encode_rows output does not mutate src contents",
		(src.open[0]["contents"] as PackedInt32Array)[0], 0)

	var dst := OfferManager.new()
	dst.decode_rows(decoded_wire)
	_check("dst open[0] seq", int(dst.open[0]["seq"]), 1)
	_check("dst open[0] kind", int(dst.open[0]["kind"]), OfferManager.OfferKind.LEVEL)
	_check("dst open[0] in_round", bool(dst.open[0]["in_round"]), true)
	_check("dst open[0] contents", dst.open[0]["contents"], PackedInt32Array([0, 4, -2]))
	_check("dst open[0] rarities", dst.open[0]["rarities"], PackedInt32Array([0, 1, 2]))
	_check("dst open[0] paid_rerolls", int(dst.open[0]["paid_rerolls"]), 2)
	_check("dst open[0] deadline", int(dst.open[0]["deadline"]), 1850)
	_check("dst queue[0] size", (dst.queue[0] as Array).size(), 1)
	_check("dst queue[0][0] kind", int(dst.queue[0][0]["kind"]), OfferManager.OfferKind.FUSION)
	_check("dst queue[0][0] seq", int(dst.queue[0][0]["seq"]), 0)
	_check("dst queue[0][0] contents", dst.queue[0][0]["contents"], PackedInt32Array([0, 5, 1, 9]))
	_check("dst open[1] empty", (dst.open[1] as Dictionary).is_empty(), true)
	_check("dst open[2] ROUTE kind", int(dst.open[2]["kind"]), OfferManager.OfferKind.ROUTE)
	_check("dst open[2] deadline -1", int(dst.open[2]["deadline"]), -1)

	# Mutate decoded_wire after decode_rows and verify dst is isolated.
	decoded_wire[0]["open"]["paid_rerolls"] = 88
	_check("mutating input after decode_rows does not mutate dst",
		int(dst.open[0]["paid_rerolls"]), 2)
