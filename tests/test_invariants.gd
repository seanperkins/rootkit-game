extends SceneTree

## Cross-boundary invariant ratchets (from the /ambition invariants campaign).
##
## Pins every counterexample discovered across combat, populations, snapshots,
## lockstep roster transitions, and persistence so none can silently regress:
##   INV-01  grid is pure intra-tick derived state (zero pre-rebuild reads;
##           identical host vs restored client hash on tick R+1)
##   INV-03  DEAD return + DEAD -> LIVE subnet reboot never deadlocks Lockstep
##   INV-04  Hostile @worms, @milli, and @ring snapshots are refused transactionally
##   INV-05  HitQueue.drain_pass rejects negative targets and non-ALIVE entities
##   INV-06  Void collapse on a worm head retires body segments and erases trails
##   INV-07  _spawn_enemy_state resets _worm_seg on recycled enemy slots
##   INV-08  Orbiters with invalid (-1) or non-LIVE owners expire instead of
##           anchoring onto slot 0
##   INV-09  SaveGame.buy rejects unknown buffs, bank never decreases counters,
##           and _sanitise deduplicates unlocked
##   INV-10  Magnet clears on holder death/park so teammates' shard vacuum resumes
##   INV-11  Captured Subnet 2 relay pulse skips DEAD enemies and shielded bosses
##   INV-12  Multi-phase snapshot round-trip holds across offers, banishes,
##           rerolls, route votes, transfers, and all three subnet bosses

var failures := 0
var finished := {}

const CASES := [
	"inv01_grid_is_pure_intra_tick_derived_state",
	"inv03_dead_return_reboot_primes_lockstep",
	"inv04_hostile_derived_snapshots_refused_transactionally",
	"inv05_hitqueue_rejects_negative_and_dead_targets",
	"inv06_void_collapse_retires_worm_segments_and_trails",
	"inv07_spawn_enemy_state_resets_worm_seg",
	"inv08_orbiter_expires_on_invalid_or_dead_owner",
	"inv09_savegame_buy_bank_and_unlocked_dedup",
	"inv10_magnet_clears_on_holder_death_and_park",
	"inv11_relay_pulse_skips_dead_and_shielded_boss",
	"inv12_multi_phase_snapshot_roundtrip_all_subnets",
	"inv13_fast_grid_matches_reference",
]

func _initialize() -> void:
	print("ROOTKIT — cross-boundary invariants\n")
	SaveGame.use_test_paths()
	SaveGame.use_fresh_state()
	await inv01_grid_is_pure_intra_tick_derived_state()
	await inv03_dead_return_reboot_primes_lockstep()
	await inv04_hostile_derived_snapshots_refused_transactionally()
	inv05_hitqueue_rejects_negative_and_dead_targets()
	await inv06_void_collapse_retires_worm_segments_and_trails()
	await inv07_spawn_enemy_state_resets_worm_seg()
	await inv08_orbiter_expires_on_invalid_or_dead_owner()
	inv09_savegame_buy_bank_and_unlocked_dedup()
	await inv10_magnet_clears_on_holder_death_and_park()
	await inv11_relay_pulse_skips_dead_and_shielded_boss()
	await inv12_multi_phase_snapshot_roundtrip_all_subnets()
	inv13_fast_grid_matches_reference()
	print("")
	for c in CASES:
		if not finished.has(c):
			print("  FAIL  case '%s' never finished — it aborted part way" % c)
			failures += 1
	if failures == 0:
		print("  PASS — all cases")
	else:
		print("  FAIL — %d assertion(s)" % failures)
	quit(1 if failures > 0 else 0)

func _check(label: String, got, want) -> void:
	if got == want:
		print("  ok    %s" % label)
	else:
		print("  FAIL  %s — got %s, want %s" % [label, got, want])
		failures += 1

func _make_coop_run(delay: int = 4, programs: Array = ["virus", "bulwark"]) -> Node2D:
	var roster := []
	for s in programs.size():
		roster.append({
			"slot": s, "name": "p%d" % s,
			"counters": SaveGame.session_counters(),
			"program": programs[s],
		})
	var desc := NetworkSession.validate_descriptor({
		"protocol": SessionRules.PROTOCOL, "session_id": 777, "seed": 424242,
		"delay": delay, "choice_timeout": 0, "version": "dev", "roster": roster,
	})
	var sess := NetworkSession.create(desc, 0, NetworkSession.Role.HOST)
	var r: Node2D = load("res://scenes/run.tscn").instantiate()
	r.external_drive = true
	r.configure_session(sess)
	root.add_child(r)
	await process_frame
	return r

func _step_neutral(r: Node2D, ticks: int, flags0: int = 0, flags1: int = 0) -> void:
	for _k in ticks:
		var t: int = r.lockstep.executed + r.lockstep.delay
		for s in SessionRules.MAX_PLAYERS:
			if r.slot_state[s] == r.SlotState.LIVE:
				var fl := flags0 if s == 0 else (flags1 if s == 1 else 0)
				r.lockstep.submit(s, t, Vector2.ZERO, -1, -1, -1, Vector2.ZERO, fl)
		r._physics_process(SessionRules.TICK_DT)

## INV-01: Structural check (no grid.query_* in _step2_integrate) + behavioural
## check (host and restored client match byte-for-byte on tick R+1 when Bulwark
## skill, Virus aura, and shard vacuum fire).
func inv01_grid_is_pure_intra_tick_derived_state() -> void:
	var src := FileAccess.get_file_as_string("res://scripts/run/run.gd")
	var start_idx := src.find("func _step2_integrate(")
	var end_idx := src.find("\nfunc ", start_idx + 1)
	var body := src.substr(start_idx, end_idx - start_idx) if start_idx >= 0 and end_idx > start_idx else ""
	_check("_step2_integrate contains zero grid.query_* calls", body.find("grid.query_") < 0, true)

	var host := await _make_coop_run(0, ["bulwark", "virus"])
	var cli := await _make_coop_run(0, ["bulwark", "virus"])
	var p0: Vector2 = host.player_pos[0]
	for k in 6:
		var idx: int = host.enemies.spawn(p0 + Vector2(60 + k * 10, 0), Vector2.ZERO, 100.0, 14.0, 0)
		host._spawn_enemy_state(idx, 100.0)
	host.shards.spawn(p0 + Vector2(90, 0), Vector2.ZERO, 1.0, 6.0, 0)
	_step_neutral(host, 1)
	var snap: PackedByteArray = host.serialize_state(host.tick)
	_check("snapshot restores onto fresh client", cli.restore_state(snap, host.tick), true)
	_check("hashes match at boundary R", cli._state_hash(), host._state_hash())
	_step_neutral(host, 1, Lockstep.FLAG_SKILL, 0)
	_step_neutral(cli, 1, Lockstep.FLAG_SKILL, 0)
	_check("hashes stay identical on tick R+1 after restore", cli._state_hash(), host._state_hash())
	_check("both sides dealt Bulwark shockwave damage",
		host.enemies.integrity[0] < 100.0 and cli.enemies.integrity[0] == host.enemies.integrity[0], true)
	host.free()
	cli.free()
	await process_frame
	finished["inv01_grid_is_pure_intra_tick_derived_state"] = true

## INV-03: DEAD returnee rebooted to LIVE by _advance_subnet never stalls lockstep.
func inv03_dead_return_reboot_primes_lockstep() -> void:
	var r := await _make_coop_run(4, ["operator", "ghost"])
	_step_neutral(r, 10)
	r.player_health[1] = 0.0
	r._park(1)
	_step_neutral(r, 6)
	r._return(1, r.tick)
	_check("returned slot 1 is DEAD", r.slot_state[1], r.SlotState.DEAD)
	r.route_active = 0
	r.route_selected = 0
	r._advance_subnet()
	r._sync_ring_roster()
	_check("subnet advance rebooted slot 1 to LIVE", r.slot_state[1], r.SlotState.LIVE)
	_check("lockstep remains immediately ready after reboot", r.lockstep.ready(r.lockstep.executed), true)
	r.free()
	await process_frame
	finished["inv03_dead_return_reboot_primes_lockstep"] = true

## INV-04: Hostile @worms, @milli, and @ring snapshots are refused without mutating the run.
func inv04_hostile_derived_snapshots_refused_transactionally() -> void:
	var r := await _make_coop_run(2, ["operator"])
	var before_hash: int = r._state_hash()
	var base_dict: Dictionary = bytes_to_var(r.serialize_state(r.tick))
	var entries := []
	for e in r.STATE_FIELDS:
		if (int(e[2]) & r.SNAPSHOT) != 0:
			entries.append(e)
	var idx_worms := -1
	var idx_milli := -1
	var idx_ring := -1
	for k in entries.size():
		if entries[k][1] == "@worms": idx_worms = k
		elif entries[k][1] == "@milli": idx_milli = k
		elif entries[k][1] == "@ring": idx_ring = k

	var d_worms: Dictionary = base_dict.duplicate(true)
	var trail := PackedVector2Array(); trail.resize(r.WORM_TRAIL_LEN)
	d_worms["fields"][idx_worms] = [PackedInt32Array([1]), PackedInt32Array([-500]), trail]
	_check("negative @worms cursor refused", r.restore_state(var_to_bytes(d_worms), r.tick), false)

	var d_nan: Dictionary = base_dict.duplicate(true)
	var nan_trail := PackedVector2Array(); nan_trail.resize(r.WORM_TRAIL_LEN)
	nan_trail[0] = Vector2(NAN, 0.0)
	d_nan["fields"][idx_worms] = [PackedInt32Array([1]), PackedInt32Array([0]), nan_trail]
	_check("NaN @worms trail refused", r.restore_state(var_to_bytes(d_nan), r.tick), false)

	var d_milli: Dictionary = base_dict.duplicate(true)
	d_milli["fields"][idx_milli] = PackedInt32Array()
	_check("empty @milli refused", r.restore_state(var_to_bytes(d_milli), r.tick), false)

	var d_ring: Dictionary = base_dict.duplicate(true)
	d_ring["fields"][idx_ring] = {"ticks": "owned"}
	_check("malformed @ring refused", r.restore_state(var_to_bytes(d_ring), r.tick), false)

	var d_ring_nan: Dictionary = base_dict.duplicate(true)
	d_ring_nan["fields"][idx_ring] = {
		"ticks": PackedInt32Array([r.tick + 1]),
		"slots": PackedInt32Array([0]),
		"moves": PackedVector2Array([Vector2(NAN, 0.0)]),
		"aims": PackedVector2Array([Vector2.ZERO]),
		"cards": PackedInt32Array([-1]),
		"targets": PackedInt32Array([-1]),
		"offers": PackedInt32Array([-1]),
		"flags": PackedByteArray([0]),
	}
	_check("NaN @ring move vector refused", r.restore_state(var_to_bytes(d_ring_nan), r.tick), false)
	_check("live run untouched after all hostile snapshots", r._state_hash(), before_hash)
	r.free()
	await process_frame
	finished["inv04_hostile_derived_snapshots_refused_transactionally"] = true

## INV-05: HitQueue.drain_pass ignores negative targets and already-DEAD entities.
func inv05_hitqueue_rejects_negative_and_dead_targets() -> void:
	var pop := Population.new(16)
	var e0 := pop.spawn(Vector2.ZERO, Vector2.ZERO, 100.0, 10.0, 0)
	var q := HitQueue.new(32, 16)
	q.begin_tick()
	q.append(HitQueue.Kind.DAMAGE, 0, -1, pop.generation[15], 50.0)
	var thr := PackedFloat32Array([999.0])
	q.drain_pass(pop, thr)
	_check("negative target does not wrap to tail", pop.integrity[15], 0.0)
	_check("negative target records zero hits", q.hit_count, 0)
	pop.state[e0] = Population.DEAD
	q.begin_tick()
	q.append(HitQueue.Kind.DAMAGE, 0, e0, pop.generation[e0], 25.0)
	q.drain_pass(pop, thr)
	_check("non-ALIVE target takes no damage", pop.integrity[e0], 100.0)
	_check("non-ALIVE target records zero hits", q.hit_count, 0)
	finished["inv05_hitqueue_rejects_negative_and_dead_targets"] = true

## INV-06: Void collapse on a worm head retires all segments and clears trail dicts.
func inv06_void_collapse_retires_worm_segments_and_trails() -> void:
	var r := await _make_coop_run(0, ["operator"])
	var c: Vector2 = r.terrain.arena().get_center()
	r._spawn_worm(c)
	var head := -1
	var wid := -1
	for i in r.enemies.count:
		if r._worm_id[i] != 0 and r._worm_seg[i] == 0:
			head = i
			wid = r._worm_id[i]
			break
	r.phase = r.Phase.CLEARED
	r.terrain.open_gate()
	r.terrain.build_distance_field()
	r.collapse_left = 1.0
	r.terrain.collapse_to(1)
	var void_pos := Vector2.ZERO
	var safe_pos := c
	for ci in r.terrain.voided.size():
		var cx: int = ci % r.terrain.w
		var cy: int = ci / r.terrain.w
		var wp: Vector2 = r.terrain.origin + Vector2(cx + 0.5, cy + 0.5) * r.CELL
		if r.terrain.voided[ci] != 0 and void_pos == Vector2.ZERO:
			void_pos = wp
		elif r.terrain.voided[ci] == 0 and not r.terrain.is_solid(wp):
			safe_pos = wp
	r.enemies.pos[head] = void_pos
	for i in r.enemies.count:
		if i != head and r._worm_id[i] == wid:
			r.enemies.pos[i] = safe_pos
	r._step2d_collapse(SessionRules.TICK_DT)
	var orphans := 0
	for i in r.enemies.count:
		if r._worm_id[i] == wid:
			orphans += 1
	_check("zero orphaned worm segments remain", orphans, 0)
	_check("worm trail erased on head void collapse", r._worm_trail.has(wid), false)
	_check("worm cursor erased on head void collapse", r._worm_cursor.has(wid), false)
	r.free()
	await process_frame
	finished["inv06_void_collapse_retires_worm_segments_and_trails"] = true

## INV-07: Recycled enemy slot resets _worm_seg to 0.
func inv07_spawn_enemy_state_resets_worm_seg() -> void:
	var r := await _make_coop_run(0, ["operator"])
	var c: Vector2 = r.terrain.arena().get_center()
	r._spawn_worm(c)
	var seg_idx := -1
	for i in r.enemies.count:
		if r._worm_seg[i] > 0:
			seg_idx = i
			break
	while r.enemies.count > 0:
		r.enemies.despawn(r.enemies.count - 1)
	for _k in seg_idx + 1:
		var idx: int = r.enemies.spawn(c, Vector2.ZERO, 20.0, 14.0, 0)
		r._spawn_enemy_state(idx, 20.0)
	_check("recycled non-worm enemy has _worm_seg == 0", r._worm_seg[seg_idx], 0)
	r.free()
	await process_frame
	finished["inv07_spawn_enemy_state_resets_worm_seg"] = true

## INV-08: Orbiter expires when owner is invalid (-1) or non-LIVE.
func inv08_orbiter_expires_on_invalid_or_dead_owner() -> void:
	var r := await _make_coop_run(0, ["operator", "ghost"])
	var pi: int = r.projectiles.spawn(Vector2(500, 500), Vector2.ZERO, 1.0, 8.0, 0)
	r._proj_owner[pi] = -1
	r._orbit_left[pi] = 2.0
	r._orbit_phase[pi] = 0.0
	r._mine_left[pi] = 0.0
	r._step2_integrate(SessionRules.TICK_DT)
	_check("invalid-owner (-1) orbiter marked DEAD", r.projectiles.state[pi], Population.DEAD)

	var p2: int = r.projectiles.spawn(Vector2(600, 600), Vector2.ZERO, 1.0, 8.0, 0)
	r._proj_owner[p2] = r._gid(1, 0)
	r._orbit_left[p2] = 2.0
	r._orbit_phase[p2] = 0.0
	r._mine_left[p2] = 0.0
	r._die(1)
	r._step2_integrate(SessionRules.TICK_DT)
	_check("dead-owner orbiter marked DEAD", r.projectiles.state[p2], Population.DEAD)
	r.free()
	await process_frame
	finished["inv08_orbiter_expires_on_invalid_or_dead_owner"] = true

## INV-09: SaveGame.buy rejects unknown keys, bank never lowers counters, unlocked deduplicates.
func inv09_savegame_buy_bank_and_unlocked_dedup() -> void:
	SaveGame.use_fresh_state()
	SaveGame.bank(500, 10, 10)
	var sal_before: int = int(SaveGame.load_state()["salvage"])
	_check("buy rejects unknown buff name", SaveGame.buy(&"totally_fake_buff"), false)
	_check("salvage untouched on rejected buy", int(SaveGame.load_state()["salvage"]), sal_before)
	_check("unknown key not injected into buffs", (SaveGame.load_state()["buffs"] as Dictionary).has("totally_fake_buff"), false)
	SaveGame.bank(-100, -50, -50)
	var d := SaveGame.load_state()
	_check("negative bank deltas never reduce salvage", int(d["salvage"]), sal_before)
	_check("negative bank deltas never reduce kills", int(d["kills"]), 10)
	_check("negative bank deltas never reduce flips", int(d["flips"]), 10)
	var f := FileAccess.open(SaveGame.PATH, FileAccess.WRITE)
	f.store_string('{"version":3,"unlocked":["beam","beam","worm","worm"]}')
	f.close()
	SaveGame._cache = {}
	var loaded := SaveGame.load_state()
	_check("duplicate unlocked ids deduplicated on load", (loaded["unlocked"] as Array).size(), 2)
	SaveGame.use_fresh_state()
	finished["inv09_savegame_buy_bank_and_unlocked_dedup"] = true

## INV-10: Magnet clears immediately when holder dies or parks so teammates keep vacuuming shards.
func inv10_magnet_clears_on_holder_death_and_park() -> void:
	var r := await _make_coop_run(0, ["operator", "ghost"])
	r._magnet_slot = 1
	r._magnet_timer = 3.0
	r._die(1)
	_check("magnet timer cleared on holder death", r._magnet_timer, 0.0)
	_check("magnet slot cleared on holder death", r._magnet_slot, -1)
	r._magnet_slot = 0
	r._magnet_timer = 3.0
	r._park(0)
	_check("magnet timer cleared on holder park", r._magnet_timer, 0.0)
	_check("magnet slot cleared on holder park", r._magnet_slot, -1)
	r.free()
	await process_frame
	finished["inv10_magnet_clears_on_holder_death_and_park"] = true

## INV-11: Captured Subnet 2 relay pulse skips DEAD enemies and shielded bosses.
func inv11_relay_pulse_skips_dead_and_shielded_boss() -> void:
	var r := await _make_coop_run(0, ["operator"])
	r.subnet = 2
	r.phase = r.Phase.FIGHTING
	r.ops_state = 2
	r.ops_pos = r.player_pos[0]
	r.ops_pulse = 0.99
	var dead_e: int = r.enemies.spawn(r.ops_pos + Vector2(20, 0), Vector2.ZERO, 100.0, 14.0, 0)
	r._spawn_enemy_state(dead_e, 100.0)
	r.enemies.state[dead_e] = Population.DEAD
	var live_e: int = r.enemies.spawn(r.ops_pos + Vector2(30, 0), Vector2.ZERO, 100.0, 14.0, 0)
	r._spawn_enemy_state(live_e, 100.0)
	var boss_e: int = r.enemies.spawn(r.ops_pos + Vector2(40, 0), Vector2.ZERO, 500.0, 26.0, r._boss_row)
	r._spawn_enemy_state(boss_e, 500.0)
	r._sentinel_exposed = false
	r.queue.begin_tick()
	r._step_network_ops(0.05)
	_check("relay pulse queued exactly 1 event (only live unshielded enemy)", r.queue.count, 1)
	_check("relay pulse targeted the live unshielded enemy", r.queue.target[0] if r.queue.count > 0 else -1, live_e)
	r.free()
	await process_frame
	finished["inv11_relay_pulse_skips_dead_and_shielded_boss"] = true

## INV-12: Multi-phase snapshot/restore round-trip holds across offers, banishes,
## rerolls, route votes, transfers, and all three subnet bosses.
func inv12_multi_phase_snapshot_roundtrip_all_subnets() -> void:
	var r := await _make_coop_run(0, ["operator", "virus", "ghost", "bulwark"])
	_step_neutral(r, 10)
	r._collect_pickup(0, ArenaCaches.DropKind.MAGNET)
	r._collect_pickup(1, ArenaCaches.DropKind.EMP)
	r.caches.spawn_chest(r.player_pos[0] + Vector2(200, 0), 1)
	r._gain_xp(r.xp_needed, 0)
	r._settle_offers()
	_check("round-trip during open level offer", r.restore_state(r.serialize_state(r.tick), r.tick), true)
	for s in 4:
		var op: Dictionary = r.offers.open[s]
		if not op.is_empty():
			r._apply_choice(s, OfferManager.CHOICE_BANISH, 0, int(op["seq"]))
			op = r.offers.open[s]
			if not op.is_empty():
				r._apply_choice(s, OfferManager.CHOICE_REROLL, -1, int(op["seq"]))
	_check("round-trip after banish+reroll", r.restore_state(r.serialize_state(r.tick), r.tick), true)
	var drain_guard := 0
	while r.paused and drain_guard < 32:
		drain_guard += 1
		for s in 4:
			if not (r.offers.open[s] as Dictionary).is_empty():
				r._apply_first(s)
	r.director.boss_spawned = true
	r._spawn_boss(0)
	_check("round-trip on Subnet 1 Sentinel spawn", r.restore_state(r.serialize_state(r.tick), r.tick), true)
	for k in 4:
		r._spire_progress[k] = r.SENTINEL_CAPTURE_TIME
		r._spire_captured[k] = 1
	r._sentinel_spires_left = 0
	r._sentinel_exposed = true
	_check("round-trip on Sentinel exposed", r.restore_state(r.serialize_state(r.tick), r.tick), true)
	r.phase = r.Phase.CLEARED
	r.collapse_left = r._collapse_seconds()
	r._open_route_vote()
	_check("round-trip during open route vote", r.restore_state(r.serialize_state(r.tick), r.tick), true)
	for s in 4:
		if not (r.offers.open[s] as Dictionary).is_empty():
			r._apply_choice(s, 0, -1, int(r.offers.open[s]["seq"]))
	_check("route vote armed transfer_ticks", r.transfer_ticks, 90)
	_check("round-trip during transfer_ticks=90", r.restore_state(r.serialize_state(r.tick), r.tick), true)
	while r.transfer_ticks > 0:
		r._step_transfer()
		if r.transfer_ticks == 36 or r.transfer_ticks == 20 or r.transfer_ticks == 0:
			_check("round-trip at transfer_ticks=%d" % r.transfer_ticks,
				r.restore_state(r.serialize_state(r.tick), r.tick), true)
	r.director.boss_spawned = true
	r._spawn_boss(0)
	_check("round-trip on Subnet 2 Worm.exe", r.restore_state(r.serialize_state(r.tick), r.tick), true)
	r.route_selected = 1
	r.route_active = 1
	r._advance_subnet()
	r.director.boss_spawned = true
	r._spawn_boss(0)
	_check("round-trip on Subnet 3 Root Cause", r.restore_state(r.serialize_state(r.tick), r.tick), true)
	r.free()
	await process_frame
	finished["inv12_multi_phase_snapshot_roundtrip_all_subnets"] = true

## INV-13: Enemies-only fast Grid paths (rebuild_enemies, query_first_enemy,
## separation_push, has_enemy_in_radius) match the general multi-population Grid
## bit-for-bit.
func inv13_fast_grid_matches_reference() -> void:
	var g_ref := Grid.new(Vector2.ZERO, Vector2(1024, 1024), 32.0, 256)
	var g_fast := Grid.new(Vector2.ZERO, Vector2(1024, 1024), 32.0, 256)
	var pos := PackedVector2Array()
	var skip := PackedByteArray()
	var rng := RandomNumberGenerator.new()
	rng.seed = 9001
	for i in 80:
		pos.append(Vector2(rng.randf_range(40.0, 980.0), rng.randf_range(40.0, 980.0)))
		skip.append(1 if i % 7 == 0 else 0)
	var dummy := PackedVector2Array([Vector2(200, 200), Vector2(400, 400)])
	g_ref.rebuild([pos, dummy, dummy, dummy], PackedInt32Array([pos.size(), 2, 2, 2]), [skip, null, null, null])
	g_fast.rebuild_enemies(pos, pos.size(), skip)
	var buf_ref := PackedInt32Array(); buf_ref.resize(256)
	var buf_fast := PackedInt32Array(); buf_fast.resize(256)
	var all_match := true
	for i in pos.size():
		var p := pos[i]
		var nr := g_ref.query_radius_into(p, 90.0, buf_ref, Grid.M_ENEMY)
		var nf := g_fast.query_radius_into(p, 90.0, buf_fast, Grid.M_ENEMY)
		if nr != nf:
			all_match = false
			break
		for k in nr:
			if Grid.index_of(buf_ref[k]) != Grid.index_of(buf_fast[k]):
				all_match = false
				break
		if g_ref.query_first_enemy(p, 40.0, i) != g_fast.query_first_enemy(p, 40.0, i):
			all_match = false
			break
		if g_ref.has_enemy_in_radius(p, 40.0) != g_fast.has_enemy_in_radius(p, 40.0):
			all_match = false
			break
		if g_ref.separation_push(p, 24.0, i) != g_fast.separation_push(p, 24.0, i):
			all_match = false
			break
	_check("enemies-only fast grid matches general grid bit-for-bit", all_match, true)
	finished["inv13_fast_grid_matches_reference"] = true
