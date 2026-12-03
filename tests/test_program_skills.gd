extends SceneTree

## Milestone 2 Part B: Program active skills, passives, lockstep FLAG_SKILL
## sync, snapshot round-trip + hostile skill-state rejection, and HUD Skill
## readout.

var failures := 0
var finished := {}
const DT := 1.0 / 60.0

const CASES := [
	"operator_active_and_passive",
	"ghost_active_and_passive",
	"bulwark_active_and_passive",
	"virus_active_and_passive",
	"two_peer_lockstep_flag_skill_sync",
	"snapshot_round_trip_and_hostile_skill_rejection",
	"subnet_advance_park_return_reset_skill_state",
	"hud_skill_readout_transitions",
]

func _initialize() -> void:
	print("ROOTKIT — program skills\n")
	SaveGame.use_test_paths()
	SaveGame.use_fresh_state()
	await operator_active_and_passive()
	await ghost_active_and_passive()
	await bulwark_active_and_passive()
	await virus_active_and_passive()
	await two_peer_lockstep_flag_skill_sync()
	await snapshot_round_trip_and_hostile_skill_rejection()
	await subnet_advance_park_return_reset_skill_state()
	await hud_skill_readout_transitions()
	print("")
	for c in CASES:
		if not finished.has(c):
			print("  FAIL  case '%s' never finished — it aborted part way" % c)
			failures += 1
	if failures == 0: print("  PASS — all cases")
	else: print("  FAIL — %d assertion(s)" % failures)
	quit(1 if failures > 0 else 0)

func _check(label: String, got, want) -> void:
	if got == want or (got is float and want is float and absf(got - want) < 1e-4):
		print("  ok    %s" % label)
	else:
		print("  FAIL  %s — got %s, want %s" % [label, got, want])
		failures += 1

func _check_true(label: String, got: bool) -> void:
	_check(label, got, true)

func _run_program(program: String, buffs: Dictionary = {}, delay: int = 0) -> Node2D:
	SaveGame.use_fresh_state()
	var counters := SaveGame.session_counters()
	for k in buffs:
		counters["buffs"][k] = buffs[k]
	var rows := [{"slot": 0, "name": "p0", "program": program, "counters": counters}]
	var desc := NetworkSession.validate_descriptor({
		"protocol": SessionRules.PROTOCOL, "session_id": 1, "seed": 20260830,
		"delay": delay, "choice_timeout": 0, "roster": rows})
	var r: Node2D = load("res://scenes/run.tscn").instantiate()
	r.external_drive = true
	r.configure_session(NetworkSession.create(desc, 0, NetworkSession.Role.SOLO))
	root.add_child(r)
	await process_frame
	r.input_override = Vector2.ZERO
	r.aim_override = Vector2.ZERO
	r.skill_override = false
	return r

func _done(r: Node2D, name: String) -> void:
	r.free()
	await process_frame
	finished[name] = true

func _ui(r: Node2D) -> CanvasLayer:
	for c in r.get_children():
		if c is CanvasLayer and c.has_method("bind"):
			return c
	return null

func _spawn_enemy(r: Node2D, offset: Vector2, hp: float = 500.0, ti: int = 0) -> int:
	var idx: int = r.enemies.spawn(r.player_pos[0] + offset, Vector2.ZERO, hp, r.ENEMY_RADIUS, ti)
	if idx >= 0:
		r._spawn_enemy_state(idx, hp)
	return idx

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

func _refused(r: Node2D, label: String, bytes: PackedByteArray) -> void:
	var before: int = r._state_hash()
	var ok: bool = r.restore_state(bytes, r.tick)
	_check("%s is refused" % label, ok, false)
	_check("%s left run untouched" % label, r._state_hash(), before)

func operator_active_and_passive() -> void:
	var r := await _run_program("operator", {"draft_control": 2})
	# Passive: +1 free reroll stacked with draft_control rank 2 (3 + 1 = 4) and +0.10 xp_gain.
	_check("operator passive grants +1 free reroll over draft_control",
		r.offers.rerolls_left[0], OfferManager.starting_rerolls(2) + 1)
	_check("operator passive grants +0.10 xp_gain",
		float(r._sheet[0][&"xp_gain"]), float(PlayerStats.BASE[&"xp_gain"]) + 0.10)
	_check("operator skill name", r.skill_name(0), "OVERCLOCK")
	_check("operator skill max cd", r.skill_cd_max(0), 8.0)

	# Put an event-trigger cooldown on slot 0 row 0 to verify _fire_cd ticks at 1.6x too.
	var gid: int = r._gid(0, 0)
	r._fire_acc[gid] = 0.0
	r._fire_cd[gid] = 1.0
	r.feel.drain_sfx()
	r._fx.clear()
	r.skill_override = true
	r._physics_process(DT)
	r.skill_override = false

	_check("operator active set cooldown to 8.0", r._skill_cd[0], 8.0)
	_check("operator active set duration to 2.5", r._skill_active[0], 2.5)
	_check("operator skill_is_active reports true", r.skill_is_active(0), true)
	_check_true("operator emitted skill_operator sfx",
		Array(r.feel.drain_sfx()).has("skill_operator"))
	var saw_ripple := false
	for fx in r._fx:
		if int(fx[0]) == r.FxKind.RIPPLE:
			saw_ripple = true
	_check("operator emitted RIPPLE fx", saw_ripple, true)
	_check("operator _fire_acc ticked at 1.6x during active", r._fire_acc[gid], DT * 1.6)
	_check("operator _fire_cd ticked down at 1.6x during active", r._fire_cd[gid], 1.0 - DT * 1.6)

	# Trying to re-trigger while on cooldown does not reset cooldown or active.
	var cd_before: float = r._skill_cd[0]
	r.skill_override = true
	r._physics_process(DT)
	r.skill_override = false
	_check_true("cooldown blocks re-activation", r._skill_cd[0] < cd_before)
	await _done(r, "operator_active_and_passive")

func ghost_active_and_passive() -> void:
	var r := await _run_program("ghost")
	_check("ghost skill name", r.skill_name(0), "PHASE BLINK")
	_check("ghost skill max cd", r.skill_cd_max(0), 4.5)
	var eff_speed: float = r._eff_clock_speed(0)

	# Passive: +20% damage in _hit while moving at >= 65% speed, 1.0x while still.
	var target := _spawn_enemy(r, Vector2(90.0, 0.0), 500.0)
	var gid: int = r._gid(0, 0)
	var res: ResolvedExploit = r.resolved[gid]
	r.player_vel[0] = Vector2.ZERO
	r.queue.begin_tick()
	r._hit(gid, res, target)
	var still_dmg: float = r.queue.amount[0]

	r.player_vel[0] = Vector2(eff_speed * 0.70, 0.0)
	r.queue.begin_tick()
	r._hit(gid, res, target)
	var moving_dmg: float = r.queue.amount[0]
	_check("ghost passive adds +20% damage when moving at speed", moving_dmg, still_dmg * 1.20)

	# Active: dash along input direction at 3.2x speed with iframes >= 0.28 - DT.
	var start_pos: Vector2 = r.player_pos[0]
	r.feel.drain_sfx()
	r._fx.clear()
	r.input_override = Vector2.RIGHT
	r.skill_override = true
	r._physics_process(DT)
	r.skill_override = false
	r.input_override = Vector2.ZERO

	_check("ghost active set cooldown to 4.5", r._skill_cd[0], 4.5)
	_check("ghost active set duration to 0.22", r._skill_active[0], 0.22)
	_check("ghost active locked dash direction", r._skill_dir[0], Vector2.RIGHT)
	_check_true("ghost active granted iframes", r.player_iframe[0] >= 0.28 - DT - 1e-4)
	var step_dist: float = r.player_pos[0].distance_to(start_pos)
	var normal_step: float = eff_speed * DT
	_check_true("ghost dash step is ~3.2x normal speed", step_dist > normal_step * 2.8)
	_check_true("ghost emitted skill_ghost sfx", Array(r.feel.drain_sfx()).has("skill_ghost"))
	var saw_dash := false
	for fx in r._fx:
		if int(fx[0]) == r.FxKind.DASH:
			saw_dash = true
	_check("ghost emitted DASH fx", saw_dash, true)

	# Continues dashing along locked _skill_dir even with zero input.
	var mid_pos: Vector2 = r.player_pos[0]
	r._physics_process(DT)
	_check_true("ghost dash continues on locked direction", r.player_pos[0].x > mid_pos.x + normal_step * 2.5)
	await _done(r, "ghost_active_and_passive")

func bulwark_active_and_passive() -> void:
	var r := await _run_program("bulwark")
	_check("bulwark skill name", r.skill_name(0), "KINETIC SLAM")
	_check("bulwark skill max cd", r.skill_cd_max(0), 7.0)
	# Clear starting weapon so only skill/reflect damage hits our test enemies.
	r.loadouts[0].exploits[0].vector = null
	r._recompile(0)

	var near := _spawn_enemy(r, Vector2(100.0, 0.0), 500.0)
	var far := _spawn_enemy(r, Vector2(260.0, 0.0), 500.0)
	var boss_row: int = EnemyTable.boss_index(1)
	var sentinel := _spawn_enemy(r, Vector2(80.0, 0.0), 500.0, boss_row)
	r._boss_row = boss_row
	r._sentinel_exposed = false
	r._step3_rebuild()

	r.feel.drain_sfx()
	r._fx.clear()
	r.player_shield[0] = 0.0
	r.skill_override = true
	r._physics_process(DT)
	r.skill_override = false

	_check("bulwark active set cooldown to 7.0", r._skill_cd[0], 7.0)
	_check("bulwark active granted 24 shield", r.player_shield[0], 24.0)
	_check("bulwark active dealt 28*subnet damage to near enemy",
		r.enemies.integrity[near], 500.0 - 28.0)
	_check("bulwark active spared far enemy", r.enemies.integrity[far], 500.0)
	_check("bulwark active skipped shielded sentinel", r.enemies.integrity[sentinel], 500.0)
	_check_true("bulwark active applied radial knockback to near enemy",
		r._knock[near].x > 200.0)
	_check_true("bulwark emitted skill_bulwark sfx", Array(r.feel.drain_sfx()).has("skill_bulwark"))
	var saw_pulse := false
	for fx in r._fx:
		if int(fx[0]) == r.FxKind.PULSE:
			saw_pulse = true
	_check("bulwark emitted PULSE fx", saw_pulse, true)

	# Shield gain caps at _eff_integrity.
	r.player_shield[0] = r._eff_integrity(0) - 5.0
	r._skill_cd[0] = 0.0
	r._activate_skill(0)
	_check("bulwark shield caps at eff_integrity", r.player_shield[0], r._eff_integrity(0))

	# Passive reflect: while player_shield > 0, _damage_player queues 18*subnet to <=140px living enemies.
	var near_r := _spawn_enemy(r, Vector2(90.0, 0.0), 300.0)
	var far_r := _spawn_enemy(r, Vector2(200.0, 0.0), 300.0)
	var arr_r := _spawn_enemy(r, Vector2(60.0, 0.0), 300.0)
	r._arriving[arr_r] = 0.5
	var sub_r := _spawn_enemy(r, Vector2(60.0, 0.0), 300.0)
	r._submerged[sub_r] = 1
	r.player_shield[0] = 10.0
	r.queue.begin_tick()
	r._damage_player(0, 10.0)
	r._steps78_drain()
	_check("bulwark reflect damaged nearby living enemy", r.enemies.integrity[near_r], 300.0 - 18.0)
	_check("bulwark reflect spared far enemy", r.enemies.integrity[far_r], 300.0)
	_check("bulwark reflect skipped arriving enemy", r.enemies.integrity[arr_r], 300.0)
	_check("bulwark reflect skipped submerged enemy", r.enemies.integrity[sub_r], 300.0)
	_check("bulwark reflect skipped shielded sentinel", r.enemies.integrity[sentinel], 500.0)

	# No reflect when unshielded.
	var hp_before: float = r.enemies.integrity[near_r]
	r.player_shield[0] = 0.0
	r.queue.begin_tick()
	r._damage_player(0, 5.0)
	r._steps78_drain()
	_check("bulwark does not reflect when unshielded", r.enemies.integrity[near_r], hp_before)
	await _done(r, "bulwark_active_and_passive")

func virus_active_and_passive() -> void:
	var r := await _run_program("virus")
	_check("virus skill name", r.skill_name(0), "CORRUPT PULSE")
	_check("virus skill max cd", r.skill_cd_max(0), 7.5)
	# Passive: +4 botnet cap per LIVE virus slot.
	_check("virus passive adds +4 to botnet cap", r._botnet_cap(), r.BOTNET_BASE_CAP + 4)

	# Clear starting weapon so only skill/aura corruption hits test enemies.
	r.loadouts[0].exploits[0].vector = null
	r._recompile(0)

	# Spawn a botnet unit to verify +3.0s life extension.
	var bi: int = r.botnet.spawn(r.player_pos[0] + Vector2(300.0, 0.0), Vector2.ZERO, 1.0, 12.0, 0)
	r._botnet_life[bi] = 5.0
	r._botnet_ratio[bi] = 0.5

	# Raise enemy threshold so corruption is observable without flipping immediately.
	r.thresholds[0] = 500.0
	var near := _spawn_enemy(r, Vector2(150.0, 0.0), 500.0)
	var far := _spawn_enemy(r, Vector2(300.0, 0.0), 500.0)
	var boss_row: int = EnemyTable.boss_index(1)
	var sentinel := _spawn_enemy(r, Vector2(80.0, 0.0), 500.0, boss_row)
	r._boss_row = boss_row
	r._sentinel_exposed = false
	r._step3_rebuild()

	r.feel.drain_sfx()
	r._fx.clear()
	r.skill_override = true
	r._physics_process(DT)
	r.skill_override = false

	var want_corr: float = 18.0 * SpawnDirector.threshold_mult(r.subnet)
	_check("virus active set cooldown to 7.5", r._skill_cd[0], 7.5)
	_check("virus active corrupted near enemy", r.enemies.corruption[near], want_corr)
	_check("virus active spared far enemy", r.enemies.corruption[far], 0.0)
	_check("virus active skipped shielded sentinel", r.enemies.corruption[sentinel], 0.0)
	_check("virus active extended live botnet life by +3.0s", r._botnet_life[bi], 8.0 - DT)
	_check_true("virus emitted skill_virus sfx", Array(r.feel.drain_sfx()).has("skill_virus"))
	var saw_ripple := false
	for fx in r._fx:
		if int(fx[0]) == r.FxKind.RIPPLE:
			saw_ripple = true
	_check("virus emitted RIPPLE fx", saw_ripple, true)

	# Passive aura: every 0.5s during FIGHTING queues 1.25 corruption within 110px.
	var aura_e := _spawn_enemy(r, Vector2(70.0, 0.0), 500.0)
	var aura_far := _spawn_enemy(r, Vector2(160.0, 0.0), 500.0)
	r.enemies.corruption[aura_e] = 0.0
	r.enemies.corruption[aura_far] = 0.0
	r._virus_aura_acc[0] = 0.0
	r._step3_rebuild()
	for _t in 30:
		r._physics_process(DT)
	_check_true("virus passive aura applied 1.25 corruption within 110px",
		r.enemies.corruption[aura_e] >= 1.24)
	_check("virus passive aura spared enemy beyond 110px", r.enemies.corruption[aura_far], 0.0)
	_check("virus passive aura skipped shielded sentinel", r.enemies.corruption[sentinel], 0.0)
	await _done(r, "virus_active_and_passive")

func two_peer_lockstep_flag_skill_sync() -> void:
	SaveGame.use_fresh_state()
	var rows := [
		{"slot": 0, "name": "p0", "program": "ghost", "counters": SaveGame.session_counters()},
		{"slot": 1, "name": "p1", "program": "bulwark", "counters": SaveGame.session_counters()},
	]
	var desc := NetworkSession.validate_descriptor({
		"protocol": SessionRules.PROTOCOL, "session_id": 7, "seed": 20260830,
		"delay": 2, "choice_timeout": 0, "roster": rows})
	var peers: Array = []
	for s in 2:
		var r: Node2D = load("res://scenes/run.tscn").instantiate()
		var role := NetworkSession.Role.HOST if s == 0 else NetworkSession.Role.CLIENT
		r.configure_session(NetworkSession.create(desc, s, role))
		r.external_drive = true
		r.input_override = Vector2.ZERO
		r.aim_override = Vector2.ZERO
		r.skill_override = false
		root.add_child(r)
		peers.append(r)
	await process_frame

	var diverged_at := -1
	var ghost_fired := false
	var bulwark_fired := false
	for step_i in 180:
		for k in 2:
			var r: Node2D = peers[k]
			var t: int = r.lockstep.executed + r.lockstep.delay
			var f0: int = Lockstep.FLAG_SKILL if t == 10 else 0
			var f1: int = Lockstep.FLAG_SKILL if t == 20 else 0
			var moves := [Vector2.RIGHT, Vector2.LEFT]
			var flags := [f0, f1]
			r.input_override = moves[r.local_slot]
			r.skill_override = flags[r.local_slot] != 0
			var other: int = 1 - int(r.local_slot)
			r.lockstep.submit(other, t, (moves[other] as Vector2).normalized(),
				-1, -1, -1, Vector2.ZERO, flags[other])
			r._physics_process(DT)
		if peers[0]._skill_cd[0] > 0.0 and peers[1]._skill_cd[0] > 0.0:
			ghost_fired = true
		if peers[0]._skill_cd[1] > 0.0 and peers[1]._skill_cd[1] > 0.0:
			bulwark_fired = true
		if peers[0]._state_hash() != peers[1]._state_hash():
			diverged_at = step_i
			break

	_check("slot 0 ghost skill synced on both peers", ghost_fired, true)
	_check("slot 1 bulwark skill synced on both peers", bulwark_fired, true)
	_check("two peers with FLAG_SKILL agree for 180 ticks (-1 = no divergence)", diverged_at, -1)
	for r in peers:
		r.free()
	await process_frame
	finished["two_peer_lockstep_flag_skill_sync"] = true

func snapshot_round_trip_and_hostile_skill_rejection() -> void:
	# Rank-10 draft_control Operator starts with 8 rerolls and must round-trip cleanly.
	var a := await _run_program("operator", {"draft_control": SaveGame.BUFF_MAX})
	var b := await _run_program("operator", {"draft_control": SaveGame.BUFF_MAX})
	_check("max draft_control operator starts with 8 rerolls", a.offers.rerolls_left[0], 8)
	a._skill_cd[0] = 4.25
	a._skill_active[0] = 1.75
	a._skill_dir[0] = Vector2(0.6, 0.8)
	a._virus_aura_acc[0] = 0.35
	a._flags[0] = Lockstep.FLAG_SKILL
	var snap: PackedByteArray = a.serialize_state(a.tick)
	_check_true("valid skill snapshot restores cleanly", b.restore_state(snap, a.tick))
	_check("restored _skill_cd", b._skill_cd[0], 4.25)
	_check("restored _skill_active", b._skill_active[0], 1.75)
	_check("restored _skill_dir", b._skill_dir[0], Vector2(0.6, 0.8))
	_check("restored _virus_aura_acc", b._virus_aura_acc[0], 0.35)
	_check("restored _flags", b._flags[0], Lockstep.FLAG_SKILL)
	_check("restored hashes agree", b._state_hash(), a._state_hash())

	# Hostile skill-state payloads must be refused untouched.
	var bad_cd := PackedFloat32Array([31.0, 0.0, 0.0, 0.0])
	_refused(b, "_skill_cd > 30", _mutated(b, "run", "_skill_cd", bad_cd))
	var neg_cd := PackedFloat32Array([-0.1, 0.0, 0.0, 0.0])
	_refused(b, "negative _skill_cd", _mutated(b, "run", "_skill_cd", neg_cd))
	var nan_cd := PackedFloat32Array([NAN, 0.0, 0.0, 0.0])
	_refused(b, "NaN _skill_cd", _mutated(b, "run", "_skill_cd", nan_cd))

	var bad_act := PackedFloat32Array([10.5, 0.0, 0.0, 0.0])
	_refused(b, "_skill_active > 10", _mutated(b, "run", "_skill_active", bad_act))
	var neg_act := PackedFloat32Array([-1.0, 0.0, 0.0, 0.0])
	_refused(b, "negative _skill_active", _mutated(b, "run", "_skill_active", neg_act))

	var bad_dir := PackedVector2Array([Vector2(2.0, 0.0), Vector2.RIGHT, Vector2.RIGHT, Vector2.RIGHT])
	_refused(b, "oversized _skill_dir", _mutated(b, "run", "_skill_dir", bad_dir))
	var nan_dir := PackedVector2Array([Vector2(NAN, 0.0), Vector2.RIGHT, Vector2.RIGHT, Vector2.RIGHT])
	_refused(b, "NaN _skill_dir", _mutated(b, "run", "_skill_dir", nan_dir))

	var bad_aura := PackedFloat32Array([1.2, 0.0, 0.0, 0.0])
	_refused(b, "_virus_aura_acc > 1.0", _mutated(b, "run", "_virus_aura_acc", bad_aura))
	var neg_aura := PackedFloat32Array([-0.2, 0.0, 0.0, 0.0])
	_refused(b, "negative _virus_aura_acc", _mutated(b, "run", "_virus_aura_acc", neg_aura))

	var bad_flags := PackedByteArray([2, 0, 0, 0])
	_refused(b, "_flags > 1", _mutated(b, "run", "_flags", bad_flags))

	a.free()
	await _done(b, "snapshot_round_trip_and_hostile_skill_rejection")

func subnet_advance_park_return_reset_skill_state() -> void:
	var r := await _run_program("operator")
	r._skill_cd[0] = 5.0
	r._skill_active[0] = 2.0
	r._skill_dir[0] = Vector2.UP
	r._virus_aura_acc[0] = 0.4
	r._flags[0] = Lockstep.FLAG_SKILL
	r._advance_subnet()
	_check("_advance_subnet resets _skill_cd", r._skill_cd[0], 0.0)
	_check("_advance_subnet resets _skill_active", r._skill_active[0], 0.0)
	_check("_advance_subnet resets _virus_aura_acc", r._virus_aura_acc[0], 0.0)
	_check("_advance_subnet resets _flags", r._flags[0], 0)

	r._skill_cd[0] = 3.0
	r._skill_active[0] = 1.0
	r._virus_aura_acc[0] = 0.3
	r._flags[0] = Lockstep.FLAG_SKILL
	r._park(0)
	_check("_park resets _skill_cd", r._skill_cd[0], 0.0)
	_check("_park resets _skill_active", r._skill_active[0], 0.0)
	_check("_park resets _flags", r._flags[0], 0)

	r._skill_cd[0] = 2.0
	r._return(0, r.lockstep.executed)
	_check("_return resets _skill_cd", r._skill_cd[0], 0.0)
	await _done(r, "subnet_advance_park_return_reset_skill_state")

func hud_skill_readout_transitions() -> void:
	var r := await _run_program("operator")
	var ui := _ui(r)
	ui._refresh()
	var lbl: Label = ui._hud.get_node("Skill")
	_check("HUD Skill starts READY", lbl.text, "[SPACE/SHIFT] OVERCLOCK: READY")

	r._skill_cd[0] = 8.0
	r._skill_active[0] = 2.5
	ui._refresh()
	_check("HUD Skill shows ACTIVE while active", lbl.text, "[SPACE/SHIFT] OVERCLOCK: ACTIVE")

	r._skill_active[0] = 0.0
	r._skill_cd[0] = 4.2
	ui._refresh()
	_check("HUD Skill shows cooldown seconds", lbl.text, "[SPACE/SHIFT] OVERCLOCK: 4.2s")

	r._skill_cd[0] = 0.0
	ui._refresh()
	_check("HUD Skill returns to READY", lbl.text, "[SPACE/SHIFT] OVERCLOCK: READY")
	await _done(r, "hud_skill_readout_transitions")
