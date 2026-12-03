extends SceneTree

## Milestones 4 & 5 integration tests: wave theatre set-pieces (RING, STAMPEDE,
## COURIER), Data Courier AI + escape + kill jackpot, Turbo Mode, Fusion Codex
## unlock hook, Security Levels 0..5 scaling & win progression, and snapshot
## round-tripping.

const DT := 1.0 / 60.0
var failures := 0
var finished := {}

const CASES := [
	"wave_theatre_ring_stampede_and_courier_events",
	"courier_flees_expires_cleanly_and_drops_chest_on_kill",
	"turbo_mode_scales_clock_rate_xp_and_events",
	"security_levels_scale_combat_and_unlock_on_win",
	"fusion_codex_records_local_fusion",
	"turbo_and_security_snapshot_round_trip",
]

func _initialize() -> void:
	print("ROOTKIT — wave theatre, turbo, codex & security\n")
	SaveGame.use_test_paths()
	SaveGame.use_fresh_state()
	await wave_theatre_ring_stampede_and_courier_events()
	await courier_flees_expires_cleanly_and_drops_chest_on_kill()
	await turbo_mode_scales_clock_rate_xp_and_events()
	await security_levels_scale_combat_and_unlock_on_win()
	await fusion_codex_records_local_fusion()
	await turbo_and_security_snapshot_round_trip()
	print("")
	for c in CASES:
		if not finished.has(c):
			print("  FAIL  case '%s' never finished — it aborted part way" % c)
			failures += 1
	if failures == 0: print("  PASS — all cases")
	else: print("  FAIL — %d assertion(s)" % failures)
	quit(1 if failures > 0 else 0)

func _check(label: String, got, want) -> void:
	if got == want or (got is float and want is float and absf(got - want) < 1e-3):
		print("  ok    %s" % label)
	else:
		print("  FAIL  %s — got %s, want %s" % [label, got, want])
		failures += 1

func _check_true(label: String, got: bool) -> void:
	_check(label, got, true)

func _configured_run(turbo: bool = false, sec: int = 0, seed_val: int = 20260830) -> Node2D:
	SaveGame.use_fresh_state()
	var profile := {"slot": 0, "name": "p0", "counters": SaveGame.session_counters(), "program": "operator"}
	var desc := NetworkSession.validate_descriptor(
		NetworkSession.solo_descriptor(profile, seed_val, "", turbo, sec))
	var r: Node2D = load("res://scenes/run.tscn").instantiate()
	r.external_drive = true
	r.configure_session(NetworkSession.create(desc, 0, NetworkSession.Role.SOLO))
	root.add_child(r)
	await process_frame
	r.input_override = Vector2.ZERO
	return r

func _done(r: Node2D, name: String) -> void:
	r.free()
	await process_frame
	finished[name] = true

func wave_theatre_ring_stampede_and_courier_events() -> void:
	var r := await _configured_run(false, 0)
	var alerts := []
	r.theatre_alert.connect(func(msg): alerts.append(msg))

	# RING at 65s
	r.director.elapsed = SpawnDirector.EVENT_RING_TIME
	var evs: PackedInt32Array = r.director.step_events(false)
	_check("RING triggers at 65s", evs, PackedInt32Array([SpawnDirector.EventKind.RING]))
	r.feel.drain_sfx()
	var before: int = r.enemies.count
	r._trigger_wave_event(SpawnDirector.EventKind.RING)
	_check("RING spawned 20 daemons", r.enemies.count - before, 20)
	_check("RING emitted wave_alert", "wave_alert" in r.feel.drain_sfx(), true)
	_check("RING emitted theatre_alert", alerts.back(), "CLOSING RING DETECTED")

	# COURIER at 110s
	r.director.elapsed = SpawnDirector.EVENT_COURIER_TIME
	evs = r.director.step_events(false)
	_check("COURIER triggers at 110s", evs, PackedInt32Array([SpawnDirector.EventKind.COURIER]))
	r.feel.drain_sfx()
	before = r.enemies.count
	r._trigger_wave_event(SpawnDirector.EventKind.COURIER)
	_check("COURIER spawned 1 courier", r.enemies.count - before, 1)
	_check("active_courier_pos reports finite position", r.active_courier_pos().is_finite(), true)
	_check("COURIER emitted courier_arrive", "courier_arrive" in r.feel.drain_sfx(), true)
	_check("COURIER emitted theatre_alert", alerts.back(), "DATA COURIER DETECTED")

	# STAMPEDE at 155s
	r.director.elapsed = SpawnDirector.EVENT_STAMPEDE_TIME
	evs = r.director.step_events(false)
	_check("STAMPEDE triggers at 155s", evs, PackedInt32Array([SpawnDirector.EventKind.STAMPEDE]))
	r.feel.drain_sfx()
	r._fx.clear()
	before = r.enemies.count
	r._trigger_wave_event(SpawnDirector.EventKind.STAMPEDE)
	_check("STAMPEDE spawned 16 enemies", r.enemies.count - before, 16)
	var has_beam := false
	for fx in r._fx:
		if fx[0] == r.FxKind.BEAM:
			has_beam = true
	_check("STAMPEDE emitted BEAM telegraph", has_beam, true)
	_check("STAMPEDE emitted wave_alert", "wave_alert" in r.feel.drain_sfx(), true)
	_check("STAMPEDE emitted theatre_alert", alerts.back(), "STAMPEDE VECTOR")

	# Events never re-trigger once done.
	_check("no repeat events after all three fired", r.director.step_events(false), PackedInt32Array())
	await _done(r, "wave_theatre_ring_stampede_and_courier_events")

func courier_flees_expires_cleanly_and_drops_chest_on_kill() -> void:
	var r := await _configured_run(false, 0)
	r.director.elapsed = 999.0
	r.director.boss_spawned = true
	r.caches.reset()
	var c_ti: int = EnemyTable.index_of(&"data_courier")
	var start_pos: Vector2 = r.terrain.nearest_open(r.player_pos[0] + Vector2(180, 0))
	var c1: int = r.enemies.spawn(start_pos, Vector2.ZERO, 100.0, 16.0, c_ti)
	r._spawn_enemy_state(c1, 100.0, EnemyTable.Behaviour.COURIER)
	_check("courier initializes 25s flee timer", r._ai_timer[c1], 25.0)
	var d0: float = r.enemies.pos[c1].distance_to(r.player_pos[0])
	for _k in 10:
		r._step2_integrate(DT)
	_check_true("courier flees away from player", r.enemies.pos[c1].distance_to(r.player_pos[0]) > d0)

	# Expire timer -> clean despawn, no chest, no salvage.
	var sal_before: int = r.salvage
	r._ai_timer[c1] = 0.005
	r._step2_integrate(DT)
	r._step9_recycle()
	_check("expired courier despawned cleanly", r.enemies.count, 0)
	_check("expired courier dropped no chest", r.caches.chest_count, 0)
	_check("expired courier granted no salvage", r.salvage, sal_before)
	_check("active_courier_pos is INF when none live", r.active_courier_pos().is_finite(), false)

	# Kill a courier -> drops chest + 150*subnet salvage + courier_kill + alert.
	var alerts := []
	r.theatre_alert.connect(func(msg): alerts.append(msg))
	var c2: int = r.enemies.spawn(start_pos, Vector2.ZERO, 10.0, 16.0, c_ti)
	r._spawn_enemy_state(c2, 10.0, EnemyTable.Behaviour.COURIER)
	r.feel.drain_sfx()
	r.queue.begin_tick()
	r.queue.append(HitQueue.Kind.DAMAGE, r._gid(0, 0), c2, r.enemies.generation[c2], 50.0)
	r._steps78_drain()
	_check("killed courier dropped loot chest", r.caches.chest_count, 1)
	_check("killed courier granted 150 * subnet salvage", r.salvage, sal_before + 150 * r.subnet)
	_check("killed courier emitted courier_kill", "courier_kill" in r.feel.drain_sfx(), true)
	_check("killed courier emitted theatre_alert", alerts.back(), "DATA COURIER INTERCEPTED")
	await _done(r, "courier_flees_expires_cleanly_and_drops_chest_on_kill")

func turbo_mode_scales_clock_rate_xp_and_events() -> void:
	var r := await _configured_run(true, 0)
	_check("turbo_mode enabled from descriptor", r.turbo_mode, true)
	_check("turbo subnet clock starts at 180s", r.time_left(), SessionRules.TURBO_SUBNET_SECONDS)
	_check("turbo scales director rate_mult by 1.35", r.director.rate_mult, SessionRules.TURBO_RATE_MULT)

	# XP bonus: +8/20 twentieths per pickup (isolate from operator +10% xp_gain).
	r._sheet[0][&"xp_gain"] = 1.0
	r.xp = 0
	r._xp_rem = 0
	r.xp_needed = 100
	r._gain_xp(1, 0)
	_check("turbo _gain_xp(1) yields 1 whole XP", r.xp, 1)
	_check("turbo _gain_xp(1) banks +8 remainder twentieths", r._xp_rem, SessionRules.TURBO_XP_BONUS)

	# Turbo event times: 40 / 65 / 95 and boss at 180s.
	r.director.elapsed = SpawnDirector.TURBO_EVENT_RING_TIME
	_check("turbo RING at 40s", r.director.step_events(true), PackedInt32Array([SpawnDirector.EventKind.RING]))
	r.director.elapsed = SpawnDirector.TURBO_EVENT_COURIER_TIME
	_check("turbo COURIER at 65s", r.director.step_events(true), PackedInt32Array([SpawnDirector.EventKind.COURIER]))
	r.director.elapsed = SpawnDirector.TURBO_EVENT_STAMPEDE_TIME
	_check("turbo STAMPEDE at 95s", r.director.step_events(true), PackedInt32Array([SpawnDirector.EventKind.STAMPEDE]))
	r.director.elapsed = SessionRules.TURBO_SUBNET_SECONDS
	_check("turbo boss spawns at 180s", r.director.should_spawn_boss(true), true)
	await _done(r, "turbo_mode_scales_clock_rate_xp_and_events")

func security_levels_scale_combat_and_unlock_on_win() -> void:
	var r0 := await _configured_run(false, 0)
	var r5 := await _configured_run(false, 5)

	_check("sec 0 caches count is 10", r0.caches.cache_count, 10)
	_check("sec 5 caches count is 6", r5.caches.cache_count, 6)
	_check("sec 0 collapse is 75s", r0._collapse_seconds(), 75.0)
	_check("sec 5 collapse is 60s", r5._collapse_seconds(), 60.0)
	_check("sec 0 rate_mult is 1.0", r0.director.rate_mult, 1.0)
	_check("sec 5 rate_mult is 1.30", r5.director.rate_mult, 1.30)
	_check("sec 5 _hp_mult is 1.35x sec 0", r5._hp_mult() / r0._hp_mult(), 1.35)

	# Boss HP scales by security_hp_mult * security_boss_hp_mult.
	r0._spawn_boss(0)
	r5._spawn_boss(0)
	_check("sec 5 boss HP scales by 1.35 * 1.40",
		r5._spawn_hp[0] / r0._spawn_hp[0], 1.35 * 1.40)

	# Enemy speed scales by security_speed_mult (1.14 at sec 5).
	while r0.enemies.count > 0: r0.enemies.despawn(r0.enemies.count - 1)
	while r5.enemies.count > 0: r5.enemies.despawn(r5.enemies.count - 1)
	var e0: int = r0.enemies.spawn(r0.player_pos[0] + Vector2(200, 0), Vector2.ZERO, 100.0, r0.ENEMY_RADIUS, 0)
	r0._spawn_enemy_state(e0, 100.0)
	r0._refresh_live_cache()
	var e5: int = r5.enemies.spawn(r5.player_pos[0] + Vector2(200, 0), Vector2.ZERO, 100.0, r5.ENEMY_RADIUS, 0)
	r5._spawn_enemy_state(e5, 100.0)
	r5._refresh_live_cache()
	var v0: Vector2 = r0._behave(e0, r0.enemy_types[0], DT)
	var v5: Vector2 = r5._behave(e5, r5.enemy_types[0], DT)
	_check("sec 5 enemy speed is 1.14x sec 0", v5.length() / v0.length(), 1.14)

	# Hostile shot damage scales by security_dmg_mult (1.30 at sec 5).
	var hp0_before: float = r0.player_health[0]
	var hp5_before: float = r5.player_health[0]
	var h0: int = r0.hostiles.spawn(r0.player_pos[0], Vector2.ZERO, 1.0, 5.0, 0)
	r0._hostile_life[h0] = 2.0
	var h5: int = r5.hostiles.spawn(r5.player_pos[0], Vector2.ZERO, 1.0, 5.0, 0)
	r5._hostile_life[h5] = 2.0
	r0._step6b_hostiles(DT)
	r5._step6b_hostiles(DT)
	var loss0: float = hp0_before - r0.player_health[0]
	var loss5: float = hp5_before - r5.player_health[0]
	_check("sec 5 hostile damage is 1.30x sec 0", loss5 / loss0, 1.30)

	# Banked salvage scales by security_salvage_mult (2.25 at sec 5).
	SaveGame.use_fresh_state()
	r5.salvage = 100
	r5._bank_slot(0, true)
	_check("sec 5 banks 2.25x salvage", int(SaveGame.load_state()["salvage"]), 225)

	# Terminal WIN unlocks next security level.
	SaveGame.use_fresh_state()
	_check("fresh save starts at max_security 0", SaveGame.max_security(), 0)
	r0._terminal(NetworkSession.Outcome.WIN)
	_check("winning sec 0 unlocks max_security 1", SaveGame.max_security(), 1)
	r5._terminal(NetworkSession.Outcome.WIN)
	_check("winning sec 5 (>= cur 1) unlocks max_security 2", SaveGame.max_security(), 2)

	r0.free()
	await _done(r5, "security_levels_scale_combat_and_unlock_on_win")

func fusion_codex_records_local_fusion() -> void:
	var r := await _configured_run(false, 0)
	var mods := ModuleTable.by_id()
	var ex := Exploit.new()
	ex.place(mods[&"packet"]); ex.place(mods[&"on_kill"]); ex.place(mods[&"bitmask"])
	for em in ex.equipped():
		em.rank = Exploit.FUSION_MIN_RANK
	var keep := Exploit.new()
	keep.place(mods[&"broadcast"]); keep.place(mods[&"interval"])
	r.loadouts[0].exploits = [ex, keep]
	r._recompile(0)
	var pairs: PackedInt32Array = r._fusion_pairs(0)
	_check_true("row is fusion-ready", pairs.size() >= 2)
	var expected_id := String(r._recipes[pairs[1]].fused.id)
	r._open_offer(0, r.OfferKind.FUSION, pairs)
	var seq: int = int(r.offers.open[0]["seq"])
	r._apply_choice(0, 0, -1, seq)
	_check("local fusion recorded in SaveGame Fusion Codex",
		expected_id in SaveGame.discovered_fusions(), true)
	await _done(r, "fusion_codex_records_local_fusion")

func turbo_and_security_snapshot_round_trip() -> void:
	var a := await _configured_run(true, 5, 20260999)
	var b := await _configured_run(true, 5, 20260999)
	a.director.ring_done = true
	a.director.courier_done = true
	a._magnet_slot = 0
	a._magnet_timer = 2.0
	a.caches.damage_cache(0, 12.0)
	var h: int = a._state_hash()
	var snap: PackedByteArray = a.serialize_state(a.tick)
	_check("turbo+sec5 snapshot restores cleanly", b.restore_state(snap, a.tick), true)
	_check("restored hash matches", b._state_hash(), h)
	_check("director flags restored", b.director.ring_done and b.director.courier_done, true)
	_check("rate_mult restored", b.director.rate_mult, a.director.rate_mult)
	a.free()
	await _done(b, "turbo_and_security_snapshot_round_trip")
