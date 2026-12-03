extends SceneTree

## Card and fusion offers as deterministic, per-slot INPUT state. A choice is a
## record in the lockstep ring naming an offer sequence; a stale or malformed
## record is no choice; deadlines resolve to the first option; a level-up is a
## ROUND every LIVE slot answers before the world resumes; and the movement in
## the same record is sanitised at application, never in the ring.

var failures := 0
var finished := {}
const DT := 1.0 / 60.0

const CASES := ["a_stale_sequence_is_no_choice", "the_deadline_takes_the_first_card",
	"two_rounds_open_from_one_tick", "a_payout_queues_behind_the_round",
	"slot_exit_resolves_to_the_first_card", "fusion_rides_the_same_record",
	"the_world_waits_for_every_live_slot", "movement_is_sanitised_on_application",
	"reroll_and_banish_over_lockstep", "multi_rank_placement_and_overflow_salvage",
	"mixed_and_all_fusion_rounds_with_decline_fallback",
	"rank_only_mode_preserved_across_promotion_reroll_and_banish",
	"banished_near_miss_falls_through_in_targeted_module",
	"campaign_banking_protects_banked_salvage_from_paid_rerolls",
	"coop_xp_integer_twentieths_and_remainder"]

func _initialize() -> void:
	print("ROOTKIT — offers as input\n")
	SaveGame.use_test_paths()
	SaveGame.use_fresh_state()
	await a_stale_sequence_is_no_choice()
	await the_deadline_takes_the_first_card()
	await two_rounds_open_from_one_tick()
	await a_payout_queues_behind_the_round()
	await slot_exit_resolves_to_the_first_card()
	await fusion_rides_the_same_record()
	await the_world_waits_for_every_live_slot()
	await movement_is_sanitised_on_application()
	await reroll_and_banish_over_lockstep()
	await multi_rank_placement_and_overflow_salvage()
	await mixed_and_all_fusion_rounds_with_decline_fallback()
	await rank_only_mode_preserved_across_promotion_reroll_and_banish()
	await banished_near_miss_falls_through_in_targeted_module()
	await campaign_banking_protects_banked_salvage_from_paid_rerolls()
	await coop_xp_integer_twentieths_and_remainder()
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

func _check_true(label: String, got: bool) -> void:
	_check(label, got, true)

## A run whose session names `players` slots, with a choice timeout of
## `timeout` ticks (zero for none), this process at slot zero.
func _run(players: int, timeout: int = 0, slot_buffs: Array = []) -> Node2D:
	var rows := []
	for s in players:
		var counters := SaveGame.session_counters()
		if s < slot_buffs.size() and typeof(slot_buffs[s]) == TYPE_DICTIONARY:
			for k in (slot_buffs[s] as Dictionary):
				counters["buffs"][k] = slot_buffs[s][k]
		rows.append({"slot": s, "name": "p%d" % s, "counters": counters})
	var desc := NetworkSession.validate_descriptor({
		"protocol": SessionRules.PROTOCOL, "session_id": 1, "seed": 20260830,
		"delay": 0, "choice_timeout": timeout, "roster": rows})
	var r: Node2D = load("res://scenes/run.tscn").instantiate()
	r.configure_session(NetworkSession.create(desc, 0, NetworkSession.Role.HOST))
	root.add_child(r)
	await process_frame
	r.input_override = Vector2.ZERO
	# This suite injects the LOCAL slot's records directly, so the engine must
	# not tick the run on its own: an automatic poll submits a neutral record
	# for the current tick first, and the ring — correctly — refuses the
	# duplicate. Godot re-enables _physics_process at ready, so the flag is
	# cleared AFTER the first frame, and the neutral record that frame already
	# submitted is consumed by one explicit tick so every later record is fresh.
	r.set_physics_process(false)
	_tick(r)
	return r

func _done(r: Node2D, name: String) -> void:
	r.free()
	await process_frame
	finished[name] = true

func _seq(r: Node2D, s: int) -> int:
	var open: Dictionary = r.offers.open[s]
	return int(open["seq"]) if not open.is_empty() else -1

func _is_open(r: Node2D, s: int) -> bool:
	return not (r.offers.open[s] as Dictionary).is_empty()

## Submit one slot's record for the tick about to execute.
func _record(r: Node2D, s: int, move: Vector2, card: int, target: int,
		offer: int) -> void:
	r.lockstep.submit(s, r.lockstep.executed, move, card, target, offer)

## Every LIVE slot but the local one sends a neutral record, then the tick runs.
## The local slot's record comes from the run's own poll.
func _tick(r: Node2D) -> void:
	for s in range(1, SessionRules.MAX_PLAYERS):
		if r.slot_state[s] == r.SlotState.LIVE:
			r.lockstep.submit(s, r.lockstep.executed, Vector2.ZERO, -1, -1, -1)
	r._physics_process(DT)

## A record naming any sequence but the open one is consumed and changes
## nothing; the right sequence resolves the offer.
func a_stale_sequence_is_no_choice() -> void:
	var r: Node2D = await _run(1)
	r._offer_cards(0)
	var seq := _seq(r, 0)
	_check_true("an offer is open", seq >= 1)
	_check("and the world is held", r.paused, true)
	var salvage_before: int = r.salvage
	_record(r, 0, Vector2.ZERO, -2, -1, seq - 1)     # a decline, one round stale
	_tick(r)
	_check("a stale decline left the offer open", _is_open(r, 0), true)
	_check("and paid nothing", r.salvage, salvage_before)
	_record(r, 0, Vector2.ZERO, -2, -1, seq)
	_tick(r)
	_check("the current sequence resolves it", _is_open(r, 0), false)
	_check("the decline paid out", r.salvage, salvage_before + 25)
	_check("and the world resumed", r.paused, false)
	await _done(r, "a_stale_sequence_is_no_choice")

## Unresolved at its deadline, an offer takes its first card — and a pick that
## was still in flight against the old sequence lands nowhere.
func the_deadline_takes_the_first_card() -> void:
	var r: Node2D = await _run(1, 3)
	r._offer_cards(0)
	var seq := _seq(r, 0)
	var first: Module = r._decode_card((r.offers.open[0]["contents"] as PackedInt32Array)[0])
	var salvage_before: int = r.salvage
	_tick(r)
	_tick(r)
	_check("before the deadline the offer stands", _is_open(r, 0), true)
	_tick(r)
	_check("at the deadline it resolved", _is_open(r, 0), false)
	if first != null:
		_check("to its first card", r.loadouts[0].holds(first.id) >= 0, true)
	else:
		_check("to the salvage card", r.salvage, salvage_before + 50)
	# A pick against the now-closed sequence is dropped, not applied late.
	_record(r, 0, Vector2.ZERO, -2, -1, seq)
	var after: int = r.salvage
	_tick(r)
	_check("a late pick against the closed offer pays nothing", r.salvage, after)
	await _done(r, "the_deadline_takes_the_first_card")

## Two thresholds crossed on one tick owe two rounds: the second opens the tick
## the first is fully resolved, with fresh sequence numbers.
func two_rounds_open_from_one_tick() -> void:
	var r: Node2D = await _run(2)
	r.pending_levels = 2
	r._settle_offers()
	_check("two rounds are owed while the first is open", r.pending_levels, 2)
	_check_true("both slots hold a LEVEL offer",
		_is_open(r, 0) and _is_open(r, 1)
		and int(r.offers.open[0]["kind"]) == r.OfferKind.LEVEL)
	var s0 := _seq(r, 0)
	var s1 := _seq(r, 1)
	_record(r, 0, Vector2.ZERO, -2, -1, s0)
	_record(r, 1, Vector2.ZERO, -2, -1, s1)
	r._physics_process(DT)
	_check("the first round closed and the second opened on that tick",
		r.pending_levels, 1)
	_check_true("both slots were re-offered with new sequences",
		_seq(r, 0) == s0 + 1 and _seq(r, 1) == s1 + 1)
	_check("the world is still held", r.paused, true)
	_record(r, 0, Vector2.ZERO, -2, -1, _seq(r, 0))
	_record(r, 1, Vector2.ZERO, -2, -1, _seq(r, 1))
	r._physics_process(DT)
	_check("resolving the second round clears the debt", r.pending_levels, 0)
	_check("and resumes the world", r.paused, false)
	await _done(r, "two_rounds_open_from_one_tick")

## A block payout landing during a round queues behind the slot's open level
## offer and opens when it resolves.
func a_payout_queues_behind_the_round() -> void:
	var r: Node2D = await _run(2)
	r.pending_levels = 1
	r._settle_offers()
	var level_seq := _seq(r, 0)
	r._offer_cards(0, r.CardMode.RANK_ONLY)
	_check("the level offer is still the open one", _seq(r, 0), level_seq)
	_check("the payout queued behind it", (r.offers.queue[0] as Array).size(), 1)
	_record(r, 0, Vector2.ZERO, -2, -1, level_seq)
	_tick(r)
	_check("resolving the level offer opened the queued payout",
		int(r.offers.open[0]["kind"]), r.OfferKind.RANK_ONLY)
	_check("with the next sequence", _seq(r, 0), level_seq + 1)
	await _done(r, "a_payout_queues_behind_the_round")

## A slot that dies or parks with offers pending resolves them all to their
## first option at once, so it can never hold the round open.
func slot_exit_resolves_to_the_first_card() -> void:
	var r: Node2D = await _run(2)
	r.pending_levels = 1
	r._settle_offers()
	r._offer_cards(1, r.CardMode.RANK_ONLY)         # queued behind the level offer
	var salvage_before: int = r.salvage
	var mods_before: int = r.loadouts[1].exploits.size()
	r._die(1)
	_check("a dead slot holds no open offer", _is_open(r, 1), false)
	_check("and no queue", (r.offers.queue[1] as Array).size(), 0)
	_check_true("its offers were taken, not discarded",
		r.salvage > salvage_before or r.loadouts[1].exploits.size() >= mods_before)
	_check("the round still waits on the live slot", r.paused, true)

	r._offer_cards(0, r.CardMode.RANK_ONLY)
	r.slot_state[0] = r.SlotState.ABSENT
	r._resolve_offer_on_slot_exit(0)
	_check("an absent slot's offers resolve the same way", _is_open(r, 0), false)
	_check("with nothing left queued", (r.offers.queue[0] as Array).size(), 0)
	await _done(r, "slot_exit_resolves_to_the_first_card")

## A fusion offer is answered by the same record: `card` names the match.
func fusion_rides_the_same_record() -> void:
	var r: Node2D = await _run(1)
	var mods := ModuleTable.by_id()
	var ex := Exploit.new()
	ex.place(mods[&"packet"]); ex.place(mods[&"on_kill"]); ex.place(mods[&"bitmask"])
	for em in ex.equipped():
		em.rank = em.module.max_rank          # fusion needs all three maxed
	# A second row keeps an INTERVAL trigger in the build: fusing the only one
	# away is refused, exactly as the loadout rules say.
	var keep := Exploit.new()
	keep.place(mods[&"broadcast"]); keep.place(mods[&"interval"])
	r.loadouts[0].exploits = [ex, keep]
	r._recompile()
	r._block_payout(0)
	_check("the payout opened a fusion offer",
		int(r.offers.open[0]["kind"]), r.OfferKind.FUSION)
	_check("the local notice carries the match", r._pending_fusions.size(), 1)
	_record(r, 0, Vector2.ZERO, 0, -1, _seq(r, 0))
	_tick(r)
	_check("the record fused the row", r.loadouts[0].exploits[0].head_is_fused(), true)
	_check("and the offer closed", _is_open(r, 0), false)
	_check("and the world resumed", r.paused, false)
	await _done(r, "fusion_rides_the_same_record")

## The world resumes only when EVERY LIVE slot has answered; the local slot,
## done early, is told how many it is waiting for.
func the_world_waits_for_every_live_slot() -> void:
	var r: Node2D = await _run(2)
	var waits := []
	r.offer_waiting.connect(func(n): waits.append(n))
	r.pending_levels = 1
	r._settle_offers()
	_record(r, 0, Vector2.ZERO, -2, -1, _seq(r, 0))
	_tick(r)
	_check("one answer does not resume the world", r.paused, true)
	_check("the local slot is waiting on one teammate", r._unresolved_count(), 1)
	_check("and was told so", waits.back() if not waits.is_empty() else -1, 1)
	_record(r, 1, Vector2.ZERO, -2, -1, _seq(r, 1))
	_tick(r)
	_check("the last answer resumes it", r.paused, false)
	await _done(r, "the_world_waits_for_every_live_slot")

## Movement is preserved exactly up to MOVE_COMPONENT_MAX and becomes zero one
## thousandth past it or with a non-finite component — at APPLICATION, from an
## unaltered record.
func movement_is_sanitised_on_application() -> void:
	var r: Node2D = await _run(1)
	var cap := SessionRules.MOVE_COMPONENT_MAX
	_check("a component at the cap is preserved",
		r._sanitise_move(Vector2(cap, -cap)), Vector2(cap, -cap))
	_check("a component past the cap zeroes the move",
		r._sanitise_move(Vector2(cap + 0.001, 0.0)), Vector2.ZERO)
	_check("a non-finite component zeroes the move",
		r._sanitise_move(Vector2(NAN, 0.0)), Vector2.ZERO)
	_check("a huge finite component zeroes the move",
		r._sanitise_move(Vector2(1e30, 0.0)), Vector2.ZERO)
	# Through the ring: the stored record is untouched, the applied input is not.
	r.input_override = null
	_record(r, 0, Vector2(cap + 0.001, 0.0), -1, -1, -1)
	r._physics_process(DT)
	_check("an oversized record applies as zero movement", r.inputs[0], Vector2.ZERO)
	await _done(r, "movement_is_sanitised_on_application")

func _make_ready_row(v_id: StringName, t_id: StringName, p_id: StringName) -> Exploit:
	var mods := ModuleTable.by_id()
	var ex := Exploit.new()
	ex.place(mods[v_id]); ex.place(mods[t_id]); ex.place(mods[p_id])
	for em in ex.equipped():
		em.rank = Exploit.FUSION_MIN_RANK
	return ex

## Lockstep reroll (free charges -> escalating salvage costs -> refusal) and
## banish (single-slot replacement, seq bump, salvage rejected, fused allowed).
func reroll_and_banish_over_lockstep() -> void:
	var r: Node2D = await _run(1, 0, [{"draft_control": 1}])
	_check("draft_control rank 1 + operator passive grants 4 rerolls", r.offers.rerolls_left[0], 4)
	_check("draft_control rank 1 grants 2 banishes", r.offers.banishes_left[0], 2)
	r._offer_cards(0)
	var s0 := _seq(r, 0)
	# Free reroll does NOT increment paid_rerolls and bumps seq.
	_record(r, 0, Vector2.ZERO, OfferManager.CHOICE_REROLL, -1, s0)
	_tick(r)
	_check("free reroll consumed 1 charge", r.offers.rerolls_left[0], 3)
	_check("free reroll did not increment paid_rerolls",
		int(r.offers.open[0]["paid_rerolls"]), 0)
	_check("free reroll bumped seq", _seq(r, 0), s0 + 1)
	# Stale seq is rejected.
	_record(r, 0, Vector2.ZERO, OfferManager.CHOICE_REROLL, -1, s0)
	_tick(r)
	_check("stale reroll did not consume charge", r.offers.rerolls_left[0], 3)
	# Exhaust remaining 3 free rerolls.
	for _i in 3:
		_record(r, 0, Vector2.ZERO, OfferManager.CHOICE_REROLL, -1, _seq(r, 0))
		_tick(r)
	_check("free rerolls exhausted", r.offers.rerolls_left[0], 0)
	# Paid reroll refused when unaffordable.
	r.salvage = 10
	var seq_before_paid := _seq(r, 0)
	_record(r, 0, Vector2.ZERO, OfferManager.CHOICE_REROLL, -1, seq_before_paid)
	_tick(r)
	_check("unaffordable paid reroll ignored", _seq(r, 0), seq_before_paid)
	_check("salvage unchanged on refused reroll", r.salvage, 10)
	# Escalating paid reroll costs: 15 -> 30 -> 45 -> 45.
	r.salvage = 150
	for want_cost in [15, 30, 45, 45]:
		var before_s: int = r.salvage
		_record(r, 0, Vector2.ZERO, OfferManager.CHOICE_REROLL, -1, _seq(r, 0))
		_tick(r)
		_check("paid reroll debited %d salvage" % want_cost, before_s - r.salvage, want_cost)
	_check("paid_rerolls tracked all 4 paid rerolls",
		int(r.offers.open[0]["paid_rerolls"]), 4)
	# Banish slot 0: replaces only slot 0, bumps seq, excludes from future rerolls.
	var before_contents: PackedInt32Array = (r.offers.open[0]["contents"] as PackedInt32Array).duplicate()
	var banished_code := before_contents[0]
	var keep_1 := before_contents[1]
	var keep_2 := before_contents[2]
	var bseq := _seq(r, 0)
	_record(r, 0, Vector2.ZERO, OfferManager.CHOICE_BANISH, 0, bseq)
	_tick(r)
	_check("banish decremented banishes_left", r.offers.banishes_left[0], 1)
	_check("banish recorded the code", r.offers.is_banished(0, banished_code), true)
	_check("banish bumped seq", _seq(r, 0), bseq + 1)
	var after_contents: PackedInt32Array = r.offers.open[0]["contents"]
	_check("banish kept slot 1 untouched", after_contents[1], keep_1)
	_check("banish kept slot 2 untouched", after_contents[2], keep_2)
	_check_true("banish replaced slot 0 with a different code", after_contents[0] != banished_code)
	# Subsequent rerolls never draw the banished code.
	r.salvage = 500
	var reappeared := false
	for _i in 6:
		_record(r, 0, Vector2.ZERO, OfferManager.CHOICE_REROLL, -1, _seq(r, 0))
		_tick(r)
		if (r.offers.open[0]["contents"] as PackedInt32Array).has(banished_code):
			reappeared = true
	_check("banished code never reappears on rerolls", reappeared, false)
	# Banishing SALVAGE_CODE (-1) is refused.
	var c_salv: PackedInt32Array = (r.offers.open[0]["contents"] as PackedInt32Array).duplicate()
	c_salv[2] = OfferManager.SALVAGE_CODE
	r.offers.open[0]["contents"] = c_salv
	var b_left_before: int = r.offers.banishes_left[0]
	_record(r, 0, Vector2.ZERO, OfferManager.CHOICE_BANISH, 2, _seq(r, 0))
	_tick(r)
	_check("banishing salvage card is rejected", r.offers.banishes_left[0], b_left_before)
	# Banishing a held fused module code (negative <= FUSED_BASE) is allowed.
	var mods := ModuleTable.by_id()
	var ex := _make_ready_row(&"packet", &"on_kill", &"bitmask")
	var keep := Exploit.new()
	keep.place(mods[&"broadcast"]); keep.place(mods[&"interval"])
	r.loadouts[0].exploits = [ex, keep]
	var rec := RecipeTable.match_exploit(ex)
	r.loadouts[0].fuse(0, rec.fused)
	r._recompile(0)
	var fused_code: int = r._encode_card(rec.fused)
	_check_true("fused module encodes <= FUSED_BASE", fused_code <= OfferManager.FUSED_BASE)
	var c_fused: PackedInt32Array = (r.offers.open[0]["contents"] as PackedInt32Array).duplicate()
	c_fused[1] = fused_code
	r.offers.open[0]["contents"] = c_fused
	_record(r, 0, Vector2.ZERO, OfferManager.CHOICE_BANISH, 1, _seq(r, 0))
	_tick(r)
	_check("banishing held fused code succeeds", r.offers.is_banished(0, fused_code), true)
	_check("banishes_left decremented to 0", r.offers.banishes_left[0], 0)
	await _done(r, "reroll_and_banish_over_lockstep")

## Multi-rank placement from rarity rolls clamps at max_rank and rebates overflow
## ranks into shared salvage at OVERFLOW_SALVAGE per rank.
func multi_rank_placement_and_overflow_salvage() -> void:
	var r: Node2D = await _run(1)
	var lo: Loadout = r.loadouts[0]
	var starter_em: EquippedModule = lo.exploits[0].vector
	starter_em.rank = starter_em.module.max_rank - 1   # rank 4 of 5
	var code: int = r._encode_card(starter_em.module)
	r._open_offer(0, r.OfferKind.LEVEL,
		PackedInt32Array([code, OfferManager.SALVAGE_CODE, OfferManager.SALVAGE_CODE]),
		PackedInt32Array([OfferManager.Rarity.EPIC, OfferManager.Rarity.STANDARD, OfferManager.Rarity.STANDARD]))
	var salvage_before: int = r.salvage
	_record(r, 0, Vector2.ZERO, 0, 0, _seq(r, 0))
	_tick(r)
	_check("epic rank-up clamped at max_rank", starter_em.rank, starter_em.module.max_rank)
	_check("2 overflow ranks rebated +40 salvage",
		r.salvage - salvage_before, 2 * OfferManager.OVERFLOW_SALVAGE)
	await _done(r, "multi_rank_placement_and_overflow_salvage")

## Mixed fusion+level and all-fusion co-op rounds track `in_round` cleanly,
## declining a level-round FUSION converts in-place into LEVEL without paying
## salvage or closing the round, and executing fusion fires fanfare + hitstop.
func mixed_and_all_fusion_rounds_with_decline_fallback() -> void:
	var r: Node2D = await _run(2)
	var mods := ModuleTable.by_id()
	var compiled_names := []
	r.fusion_compiled.connect(func(n: String): compiled_names.append(n))
	var keep0 := Exploit.new()
	keep0.place(mods[&"broadcast"]); keep0.place(mods[&"interval"])
	r.loadouts[0].exploits = [_make_ready_row(&"packet", &"on_kill", &"bitmask"), keep0]
	r._recompile()
	r.pending_levels = 2
	r._settle_offers()
	_check("mixed round opens FUSION for slot 0",
		int(r.offers.open[0]["kind"]), r.OfferKind.FUSION)
	_check("slot 0 FUSION has in_round=true",
		bool(r.offers.open[0]["in_round"]), true)
	_check("is_round_fusion_open() reports true for local slot 0",
		r.is_round_fusion_open(), true)
	_check("mixed round opens LEVEL for slot 1",
		int(r.offers.open[1]["kind"]), r.OfferKind.LEVEL)
	# Slot 1 resolves its LEVEL card first: round must stay open because slot 0
	# still has in_round == true.
	_record(r, 1, Vector2.ZERO, OfferManager.CHOICE_DECLINE, -1, _seq(r, 1))
	_tick(r)
	_check("round stays open while slot 0 fusion is unresolved",
		r.offers.round_open and r.pending_levels == 2, true)
	# Slot 0 declines its level-round FUSION: converts in-place into LEVEL
	# keeping in_round=true, pays 0 salvage, fresh seq.
	var salv_before: int = r.salvage
	var fseq := _seq(r, 0)
	_record(r, 0, Vector2.ZERO, OfferManager.CHOICE_DECLINE, -1, fseq)
	_tick(r)
	_check("declining round FUSION converted to LEVEL in-place",
		int(r.offers.open[0]["kind"]), r.OfferKind.LEVEL)
	_check("converted LEVEL kept in_round=true",
		bool(r.offers.open[0]["in_round"]), true)
	_check("converted LEVEL allocated fresh seq", _seq(r, 0), fseq + 1)
	_check("declining round FUSION paid no salvage", r.salvage, salv_before)
	_check("pending_levels still 2 until converted draft resolves", r.pending_levels, 2)
	# Give slot 1 a fusion-ready row too so round 2 becomes an ALL-FUSION round.
	var keep1 := Exploit.new()
	keep1.place(mods[&"broadcast"]); keep1.place(mods[&"interval"])
	r.loadouts[1].exploits = [_make_ready_row(&"packet", &"on_kill", &"bitmask"), keep1]
	r._recompile()
	# Slot 0 finishes round 1's converted LEVEL draft -> round 2 opens ALL-FUSION!
	_record(r, 0, Vector2.ZERO, OfferManager.CHOICE_DECLINE, -1, _seq(r, 0))
	_tick(r)
	_check("round 1 retired and round 2 opened", r.pending_levels, 1)
	_check("all-fusion round opens FUSION on both slots",
		int(r.offers.open[0]["kind"]) == r.OfferKind.FUSION \
			and int(r.offers.open[1]["kind"]) == r.OfferKind.FUSION, true)
	# Both slots compile fusion.
	r.feel.drain_sfx()
	_record(r, 0, Vector2.ZERO, 0, -1, _seq(r, 0))
	_record(r, 1, Vector2.ZERO, 0, -1, _seq(r, 1))
	r._physics_process(DT)
	_check("all-fusion round retired cleanly", r.pending_levels, 0)
	_check("world unpaused after all-fusion round", r.paused, false)
	# _apply_records sets HITSTOP_TICKS, and the hitstop gate freezes that same
	# tick and decrements it by 1 -> HITSTOP_TICKS - 1 remaining.
	_check("fusion set deterministic hitstop",
		r.hitstop_ticks, SessionRules.HITSTOP_TICKS - 1)
	_check("fusion emitted fusion_compiled signal", compiled_names.size(), 2)
	_check_true("fusion emitted fusion_complete audio event",
		Array(r.feel.drain_sfx()).has("fusion_complete"))
	await _done(r, "mixed_and_all_fusion_rounds_with_decline_fallback")

## RANK_ONLY mode eligibility holds across queue promotion, reroll, and banish.
func rank_only_mode_preserved_across_promotion_reroll_and_banish() -> void:
	var r: Node2D = await _run(1, 0, [{"draft_control": 4}])
	var mods := ModuleTable.by_id()
	# Hold 4 rank-1 modules so RANK_ONLY has a well-defined 4-module pool.
	var ex0 := Exploit.new()
	ex0.place(mods[&"packet"]); ex0.place(mods[&"interval"]); ex0.place(mods[&"bitmask"])
	var ex1 := Exploit.new()
	ex1.place(mods[&"broadcast"])
	r.loadouts[0].exploits = [ex0, ex1]
	r._recompile(0)
	var held_codes := [
		r._encode_card(mods[&"packet"]),
		r._encode_card(mods[&"interval"]),
		r._encode_card(mods[&"bitmask"]),
		r._encode_card(mods[&"broadcast"]),
	]
	# Open a LEVEL offer and queue a RANK_ONLY offer behind it.
	r._offer_cards(0, r.CardMode.NORMAL)
	r._offer_cards(0, r.CardMode.RANK_ONLY)
	var queued_code: int = (r.offers.queue[0][0]["contents"] as PackedInt32Array)[0]
	# Banish queued_code before promotion.
	r.offers.add_banish(0, queued_code)
	# Resolve the open LEVEL offer -> promotes queued RANK_ONLY offer.
	_record(r, 0, Vector2.ZERO, OfferManager.CHOICE_DECLINE, -1, _seq(r, 0))
	_tick(r)
	_check("promoted offer is RANK_ONLY", int(r.offers.open[0]["kind"]), r.OfferKind.RANK_ONLY)
	var p_contents: PackedInt32Array = r.offers.open[0]["contents"]
	_check("banished code was replaced on promotion", p_contents.has(queued_code), false)
	var all_rank_eligible := true
	for c in p_contents:
		if c != OfferManager.SALVAGE_CODE and not held_codes.has(c):
			all_rank_eligible = false
	_check("promoted RANK_ONLY offer contains only RANK_UP cards", all_rank_eligible, true)
	# Reroll on RANK_ONLY keeps only RANK_UP cards.
	_record(r, 0, Vector2.ZERO, OfferManager.CHOICE_REROLL, -1, _seq(r, 0))
	_tick(r)
	all_rank_eligible = true
	for c in (r.offers.open[0]["contents"] as PackedInt32Array):
		if c != OfferManager.SALVAGE_CODE and (not held_codes.has(c) or c == queued_code):
			all_rank_eligible = false
	_check("rerolled RANK_ONLY offer preserves RANK_ONLY eligibility", all_rank_eligible, true)
	# Banish slot 0 on RANK_ONLY replaces with another RANK_UP card or SALVAGE_CODE.
	var ban_target: int = (r.offers.open[0]["contents"] as PackedInt32Array)[0]
	_record(r, 0, Vector2.ZERO, OfferManager.CHOICE_BANISH, 0, _seq(r, 0))
	_tick(r)
	var rep_code: int = (r.offers.open[0]["contents"] as PackedInt32Array)[0]
	_check("banish replacement on RANK_ONLY is valid RANK_UP or salvage",
		rep_code == OfferManager.SALVAGE_CODE or (held_codes.has(rep_code) and rep_code != ban_target), true)
	await _done(r, "rank_only_mode_preserved_across_promotion_reroll_and_banish")

## _targeted_module skips banished candidates in BOTH the near-miss loop and
## the incomplete-row fallback loop, returning null only when both exhaust.
func banished_near_miss_falls_through_in_targeted_module() -> void:
	var r: Node2D = await _run(1)
	var mods := ModuleTable.by_id()
	# Row 0: broadcast + interval -> near-miss for pulse_train is "overclock".
	var ex0 := Exploit.new()
	ex0.place(mods[&"broadcast"]); ex0.place(mods[&"interval"])
	# Row 1: incomplete (packet vector, missing trigger).
	var ex1 := Exploit.new()
	ex1.place(mods[&"packet"])
	r.loadouts[0].exploits = [ex0, ex1]
	r._recompile(0)
	var first: Module = r._targeted_module(0)
	_check("unbanished near-miss returns overclock", first.id if first != null else &"", &"overclock")
	# Banish overclock -> near-miss loop skips it and falls through to incomplete-row trigger!
	r.offers.add_banish(0, r._encode_card(mods[&"overclock"]))
	var fallback: Module = r._targeted_module(0)
	_check_true("banished near-miss fell through to incomplete-row trigger",
		fallback != null and fallback.id != &"overclock" and fallback.slot == Module.Slot.TRIGGER)
	# Banish every unlocked trigger -> fallback loop also skips all banished and returns null.
	for m in r._unlocked[0]:
		if m.slot == Module.Slot.TRIGGER:
			r.offers.add_banish(0, r._encode_card(m))
	_check("all fallback triggers banished yields null", r._targeted_module(0), null)
	await _done(r, "banished_near_miss_falls_through_in_targeted_module")

## Campaign banking protects previously banked salvage from paid rerolls across
## both a second subnet clear and a subsequent loss.
func campaign_banking_protects_banked_salvage_from_paid_rerolls() -> void:
	SaveGame.use_test_paths()
	SaveGame.use_fresh_state()
	var r: Node2D = await _run(1)
	r.offers.rerolls_left[0] = 0
	r.salvage = 100
	r._bank_progress(true)    # Subnet 1 clear banks 100
	_check("subnet 1 clear banked 100 to SaveGame", int(SaveGame.load_state()["salvage"]), 100)
	_check("spendable_salvage is 0 right after bank", r.spendable_salvage(), 0)
	r._offer_cards(0)
	var seq0 := _seq(r, 0)
	# Total salvage (100) >= cost (15), but spendable_salvage() == 0 -> MUST refuse!
	_record(r, 0, Vector2.ZERO, OfferManager.CHOICE_REROLL, -1, seq0)
	_tick(r)
	_check("paid reroll refused when only banked salvage exists", _seq(r, 0), seq0)
	_check("run salvage untouched", r.salvage, 100)
	# Earn 50 unbanked salvage in subnet 2, spend 15 + 30 = 45 on 2 paid rerolls.
	r.salvage += 50
	_check("spendable_salvage is 50 in subnet 2", r.spendable_salvage(), 50)
	_record(r, 0, Vector2.ZERO, OfferManager.CHOICE_REROLL, -1, _seq(r, 0))
	_tick(r)
	_record(r, 0, Vector2.ZERO, OfferManager.CHOICE_REROLL, -1, _seq(r, 0))
	_tick(r)
	_check("two paid rerolls left 105 total / 5 spendable",
		r.salvage == 105 and r.spendable_salvage() == 5, true)
	# Clear subnet 2: only the remaining +5 unbanked salvage banks.
	r._bank_progress(true)
	_check("second clear banks exact net 105 to SaveGame",
		int(SaveGame.load_state()["salvage"]), 105)
	r.free()
	await process_frame

	# Loss path: bank 100 on subnet 1 clear, earn 20, spend 15, then die.
	SaveGame.use_fresh_state()
	var r2: Node2D = await _run(1)
	r2.offers.rerolls_left[0] = 0
	r2.salvage = 100
	r2._bank_progress(true)
	r2.salvage += 20
	r2._offer_cards(0)
	_record(r2, 0, Vector2.ZERO, OfferManager.CHOICE_REROLL, -1, _seq(r2, 0))
	_tick(r2)
	_check("loss path spent 15 of unbanked 20", r2.salvage, 105)
	r2._die(0)
	_check("dying after spending unbanked salvage preserves exact 100 in SaveGame",
		int(SaveGame.load_state()["salvage"]), 100)
	await _done(r2, "campaign_banking_protects_banked_salvage_from_paid_rerolls")

## Exact integer-twentieths XP accumulation from real shard pickups across
## differently upgraded co-op slots, plus _xp_rem snapshot round-trip.
func coop_xp_integer_twentieths_and_remainder() -> void:
	# Both slots default to operator (+10% xp_gain). Slot 0 also has overclock_xp
	# rank 3 (+15% -> 25/20). Slot 1 has rank 0 (22/20).
	var r: Node2D = await _run(2, 0, [{"overclock_xp": 3}, {"overclock_xp": 0}])
	var copy: Node2D = await _run(2, 0, [{"overclock_xp": 3}, {"overclock_xp": 0}])
	r.xp_needed = 10000
	copy.xp_needed = 10000
	# Place players far apart so each picks up only its own shards via _step6_detect.
	r.player_pos[0] = Vector2(-500.0, 0.0)
	r.player_pos[1] = Vector2(500.0, 0.0)
	for _k in 20:
		r.shards.spawn(r.player_pos[0], Vector2.ZERO, 1.0, 4.0, 0)
	r._step3_rebuild()
	r._step6_detect(DT)
	_check("20 real shard pickups by rank-3 operator slot yield exact 25 XP", r.xp, 25)
	_check("remainder returns to 0 after 20 pickups", r._xp_rem, 0)
	# 1 pickup by slot 0 (+25/20 -> +1 XP, rem 5) and 1 by slot 1 (+22/20 -> +1 XP, rem 7).
	r.shards.spawn(r.player_pos[0], Vector2.ZERO, 1.0, 4.0, 0)
	r.shards.spawn(r.player_pos[1], Vector2.ZERO, 1.0, 4.0, 0)
	r._step3_rebuild()
	r._step6_detect(DT)
	_check("mixed co-op pickups yield 27 XP", r.xp, 27)
	_check("exact remainder is 7 twentieths", r._xp_rem, 7)
	# Snapshot round-trip preserves _xp_rem.
	var snap: PackedByteArray = r.serialize_state(r.tick)
	_check_true("snapshot with non-zero _xp_rem restores", copy.restore_state(snap, r.tick))
	_check("restored _xp_rem matches", copy._xp_rem, 7)
	_check("hashes agree with non-zero _xp_rem", copy._state_hash(), r._state_hash())
	copy.free()
	await _done(r, "coop_xp_integer_twentieths_and_remainder")
