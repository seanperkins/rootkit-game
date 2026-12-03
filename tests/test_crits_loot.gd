extends SceneTree

## Milestone 3 & 5 telemetry integration tests: crits, branch_predict, exposed
## corruption (+25%), slowed-kill shatter, ArenaCaches break/pickups/chests,
## XP shard tier merging, and per-exploit telemetry report.

const DT := 1.0 / 60.0
var failures := 0
var finished := {}

const CASES := [
	"crits_scale_damage_and_emit_sfx_and_number",
	"exposed_corruption_adds_25_percent_damage",
	"slowed_kill_triggers_shatter_aoe",
	"caches_break_and_all_four_pickups_work",
	"miniboss_drops_chest_and_jackpot_opens",
	"shards_merge_tier1_and_tier2_and_grant_exact_xp",
	"telemetry_records_damage_kills_and_flips",
]

func _initialize() -> void:
	print("ROOTKIT — crits, caches, chests & shards\n")
	SaveGame.use_test_paths()
	SaveGame.use_fresh_state()
	await crits_scale_damage_and_emit_sfx_and_number()
	await exposed_corruption_adds_25_percent_damage()
	await slowed_kill_triggers_shatter_aoe()
	await caches_break_and_all_four_pickups_work()
	await miniboss_drops_chest_and_jackpot_opens()
	await shards_merge_tier1_and_tier2_and_grant_exact_xp()
	await telemetry_records_damage_kills_and_flips()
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

func _bare_run() -> Node2D:
	SaveGame.use_fresh_state()
	var r: Node2D = load("res://scenes/run.tscn").instantiate()
	r.external_drive = true
	root.add_child(r)
	await process_frame
	r.input_override = Vector2.ZERO
	r.director.elapsed = 999.0
	r.director.boss_spawned = true
	while r.enemies.count > 0:
		r.enemies.despawn(r.enemies.count - 1)
	return r

func _done(r: Node2D, name: String) -> void:
	r.free()
	await process_frame
	finished[name] = true

func crits_scale_damage_and_emit_sfx_and_number() -> void:
	var r := await _bare_run()
	# Verify PlayerStats.BASE and branch_predict shop buff scaling.
	_check("BASE crit_chance is 0.08", PlayerStats.BASE[&"crit_chance"], 0.08)
	_check("BASE crit_mult is 1.75", PlayerStats.BASE[&"crit_mult"], 1.75)
	var counters := SaveGame.session_counters()
	counters["buffs"]["branch_predict"] = 4
	var sheet := PlayerStats.sheet(SaveGame.player_sheet_from(counters))
	_check("4 ranks of branch_predict adds +10% crit chance", sheet[&"crit_chance"], 0.18)

	var gid: int = r._gid(0, 0)
	var res: ResolvedExploit = r.resolved[gid]
	var e: int = r.enemies.spawn(r.player_pos[0] + Vector2(100, 0), Vector2.ZERO, 500.0, r.ENEMY_RADIUS, 0)
	r._spawn_enemy_state(e, 500.0)

	# 0% crit chance: normal damage, no crit SFX.
	r._sheet[0][&"crit_chance"] = 0.0
	r.feel.drain_sfx()
	r.feel.numbers.clear()
	r.queue.begin_tick()
	r._hit(gid, res, e)
	_check("non-crit queues base damage", r.queue.amount[0], res.damage)
	_check("non-crit emits no crit_hit sfx", "crit_hit" in r.feel.drain_sfx(), false)

	# 100% crit chance: crit_mult damage, bold gold 'N!' number, crit_hit sfx.
	r._sheet[0][&"crit_chance"] = 1.0
	r.feel.drain_sfx()
	r.feel.numbers.clear()
	r.queue.begin_tick()
	r._hit(gid, res, e)
	var want_crit := res.damage * 1.75
	_check("crit queues damage * crit_mult", r.queue.amount[0], want_crit)
	_check("crit emits crit_hit sfx", "crit_hit" in r.feel.drain_sfx(), true)
	_check("crit emits N! damage number", r.feel.numbers.size() == 1 and r.feel.numbers[0][1] == "%d!" % roundi(want_crit), true)

	# Shielded Sentinel boss is ignored before crit roll or telemetry.
	var boss_i: int = r.enemies.spawn(r.player_pos[0] + Vector2(120, 0), Vector2.ZERO, 999.0, 48.0, r._boss_row)
	r._spawn_enemy_state(boss_i, 999.0)
	r._sentinel_exposed = false
	r.feel.drain_sfx()
	r.queue.begin_tick()
	var dmg_before: float = r._exploit_dmg[gid]
	r._hit(gid, res, boss_i)
	_check("shielded Sentinel queues no damage", r.queue.count, 0)
	_check("shielded Sentinel emits no crit_hit", "crit_hit" in r.feel.drain_sfx(), false)
	_check("shielded Sentinel adds no telemetry dmg", r._exploit_dmg[gid], dmg_before)
	await _done(r, "crits_scale_damage_and_emit_sfx_and_number")

func exposed_corruption_adds_25_percent_damage() -> void:
	var r := await _bare_run()
	r._sheet[0][&"crit_chance"] = 0.0
	var gid: int = r._gid(0, 0)
	var res: ResolvedExploit = r.resolved[gid]
	var clean: int = r.enemies.spawn(r.player_pos[0] + Vector2(100, 0), Vector2.ZERO, 500.0, r.ENEMY_RADIUS, 0)
	r._spawn_enemy_state(clean, 500.0)
	var corr: int = r.enemies.spawn(r.player_pos[0] + Vector2(120, 0), Vector2.ZERO, 500.0, r.ENEMY_RADIUS, 0)
	r._spawn_enemy_state(corr, 500.0)
	r.enemies.corruption[corr] = 2.0
	r.queue.begin_tick()
	r._hit(gid, res, clean)
	r._hit(gid, res, corr)
	_check("clean target takes base damage", r.queue.amount[0], res.damage)
	_check("corrupted target takes 1.25x damage", r.queue.amount[1], res.damage * 1.25)
	await _done(r, "exposed_corruption_adds_25_percent_damage")

func slowed_kill_triggers_shatter_aoe() -> void:
	var r := await _bare_run()
	r._sheet[0][&"crit_chance"] = 0.0
	var gid: int = r._gid(0, 0)
	var base: Vector2 = r.player_pos[0] + Vector2(200, 0)
	var e0: int = r.enemies.spawn(base, Vector2.ZERO, 10.0, r.ENEMY_RADIUS, 0)
	r._spawn_enemy_state(e0, 100.0)
	r.apply_slow(e0, 0.5, 2.0)
	var near: int = r.enemies.spawn(base + Vector2(50, 0), Vector2.ZERO, 200.0, r.ENEMY_RADIUS, 0)
	r._spawn_enemy_state(near, 200.0)
	var far: int = r.enemies.spawn(base + Vector2(200, 0), Vector2.ZERO, 200.0, r.ENEMY_RADIUS, 0)
	r._spawn_enemy_state(far, 200.0)
	r._step3_rebuild()
	r.feel.drain_sfx()
	r._fx.clear()
	r.queue.begin_tick()
	r.queue.append(HitQueue.Kind.DAMAGE, gid, e0, r.enemies.generation[e0], 20.0)
	r._steps78_drain()
	_check("slowed enemy died", r.enemies.state[e0], Population.DEAD)
	_check("nearby enemy took 35% of spawn HP shatter damage", r.enemies.integrity[near], 200.0 - 35.0)
	_check("distant enemy outside SHATTER_RADIUS was untouched", r.enemies.integrity[far], 200.0)
	_check("shatter sfx emitted", "shatter" in r.feel.drain_sfx(), true)
	var has_blast := false
	for fx in r._fx:
		if fx[0] == r.FxKind.BLAST:
			has_blast = true
	_check("shatter emitted FxKind.BLAST", has_blast, true)
	await _done(r, "slowed_kill_triggers_shatter_aoe")

func caches_break_and_all_four_pickups_work() -> void:
	var r := await _bare_run()
	_check("level 0 populates 10 caches", r.caches.cache_count, 10)
	var cpos: Vector2 = r.caches.cache_pos[0]
	var cmax: float = r.caches.cache_max_hp[0]
	r.feel.drain_sfx()
	r._damage_caches(cpos, 4.0, cmax + 10.0)
	_check("damaged cache broke", r.caches.cache_alive[0], 0)
	_check("breaking cache spawned pickup", r.caches.pickup_count >= 1, true)
	_check("breaking cache emitted cache_break", "cache_break" in r.feel.drain_sfx(), true)

	# Clear existing pickups to test each DropKind cleanly.
	r.caches.reset()
	var p0: Vector2 = r.player_pos[0]

	# 1. REPAIR
	var max_hp: float = r._eff_integrity(0)
	r.player_health[0] = max_hp * 0.5
	r.caches.spawn_pickup(p0, ArenaCaches.DropKind.REPAIR)
	r.feel.drain_sfx()
	r._step2_integrate(DT)
	_check("REPAIR healed 25% max HP", r.player_health[0], max_hp * 0.75)
	_check("REPAIR emitted pickup_repair", "pickup_repair" in r.feel.drain_sfx(), true)

	# 2. MAGNET
	var far_shard: int = r.shards.spawn(p0 + Vector2(900, 0), Vector2.ZERO, 1.0, 4.0, 0)
	var d_before: float = r.shards.pos[far_shard].distance_to(p0)
	r.caches.spawn_pickup(p0, ArenaCaches.DropKind.MAGNET)
	r.feel.drain_sfx()
	r._step2_integrate(DT)
	_check("MAGNET armed slot 0", r._magnet_slot, 0)
	_check_true("MAGNET armed timer", r._magnet_timer > 2.5)
	_check_true("MAGNET pulled far shard toward player", r.shards.pos[far_shard].distance_to(p0) < d_before)
	_check("MAGNET emitted pickup_magnet", "pickup_magnet" in r.feel.drain_sfx(), true)
	r._magnet_timer = 0.0
	r._magnet_slot = -1

	# 3. EMP
	var e_near: int = r.enemies.spawn(p0 + Vector2(150, 0), Vector2.ZERO, 200.0, r.ENEMY_RADIUS, 0)
	r._spawn_enemy_state(e_near, 200.0)
	var h_near: int = r.hostiles.spawn(p0 + Vector2(120, 0), Vector2.ZERO, 1.0, 5.0, 0)
	r._hostile_life[h_near] = 3.0
	var h_far: int = r.hostiles.spawn(p0 + Vector2(600, 0), Vector2.ZERO, 1.0, 5.0, 0)
	r._hostile_life[h_far] = 1.5
	r.caches.spawn_pickup(p0, ArenaCaches.DropKind.EMP)
	r.feel.drain_sfx()
	r.queue.begin_tick()
	r._step2_integrate(DT)
	r._steps78_drain()
	_check("EMP dealt 40 * subnet damage to nearby enemy", r.enemies.integrity[e_near], 200.0 - 40.0 * float(r.subnet))
	_check("EMP cleared nearby hostile and kept distant hostile", r.hostiles.count, 1)
	_check("EMP relocated surviving hostile life", r._hostile_life[0], 1.5)
	_check("EMP emitted pickup_emp", "pickup_emp" in r.feel.drain_sfx(), true)

	# 4. SALVAGE
	var sal_before: int = r.salvage
	r.caches.spawn_pickup(p0, ArenaCaches.DropKind.SALVAGE)
	r.feel.drain_sfx()
	r._step2_integrate(DT)
	_check("SALVAGE added 60 * subnet", r.salvage, sal_before + 60 * r.subnet)
	_check("SALVAGE emitted pickup", "pickup" in r.feel.drain_sfx(), true)
	await _done(r, "caches_break_and_all_four_pickups_work")

func miniboss_drops_chest_and_jackpot_opens() -> void:
	var r := await _bare_run()
	r.caches.reset()
	var mb_idx: int = EnemyTable.index_of(&"fork_bomb")
	var pos: Vector2 = r.player_pos[0] + Vector2(200, 0)
	var e: int = r.enemies.spawn(pos, Vector2.ZERO, 10.0, 26.0, mb_idx)
	r._spawn_enemy_state(e, 10.0, EnemyTable.Behaviour.CHARGER)
	r.queue.begin_tick()
	r.queue.append(HitQueue.Kind.DAMAGE, r._gid(0, 0), e, r.enemies.generation[e], 50.0)
	r._steps78_drain()
	_check("miniboss death spawned a loot chest", r.caches.chest_count, 1)
	_check("chest is alive at miniboss pos", r.caches.chest_alive[0] == 1 and r.caches.chest_pos[0] == pos, true)

	# Resolve the miniboss level-up offer so we can test chest collection cleanly.
	r._apply_first(0)
	var rank_before: int = 0
	for ex in r.loadouts[0].exploits:
		for em in ex.equipped():
			rank_before += em.rank
	var sal_before: int = r.salvage
	var opened_msg := []
	r.chest_opened.connect(func(msg): opened_msg.append(msg))
	r.player_pos[0] = pos
	r.hitstop_ticks = 0
	r.feel.drain_sfx()
	r._step2_integrate(DT)
	var rank_after: int = 0
	for ex in r.loadouts[0].exploits:
		for em in ex.equipped():
			rank_after += em.rank
	_check("chest consumed", r.caches.chest_alive[0], 0)
	_check("chest granted +100 * subnet salvage", r.salvage, sal_before + 100 * r.subnet)
	_check("chest granted +1 rank-up to equipped module", rank_after, rank_before + 1)
	_check("chest triggered hitstop", r.hitstop_ticks, SessionRules.HITSTOP_TICKS)
	_check("chest emitted chest_open sfx", "chest_open" in r.feel.drain_sfx(), true)
	_check("chest emitted chest_opened signal", opened_msg.size(), 1)

	# Chest opening with a fusion-ready row enqueues OfferKind.FUSION.
	var mods := ModuleTable.by_id()
	var fx_row := Exploit.new()
	fx_row.place(mods[&"packet"]); fx_row.place(mods[&"on_kill"]); fx_row.place(mods[&"bitmask"])
	for em in fx_row.equipped():
		em.rank = Exploit.FUSION_MIN_RANK
	var keep := Exploit.new()
	keep.place(mods[&"broadcast"]); keep.place(mods[&"interval"])
	r.loadouts[0].exploits = [fx_row, keep]
	r._recompile(0)
	r.caches.spawn_chest(r.player_pos[0], r.subnet)
	r._step2_integrate(DT)
	_check("fusion-ready chest opened FUSION offer", int(r.offers.open[0].get("kind", -1)), r.OfferKind.FUSION)
	await _done(r, "miniboss_drops_chest_and_jackpot_opens")

func shards_merge_tier1_and_tier2_and_grant_exact_xp() -> void:
	var r := await _bare_run()
	var origin: Vector2 = r.player_pos[0] + Vector2(400, 0)
	# Spawn 25 Tier-0 shards in a tight cluster: 25 -> 5 Tier-1 -> 1 Tier-2 (25 XP).
	for k in 25:
		r.shards.spawn(origin + Vector2(float(k % 5) * 4.0, float(k / 5) * 4.0), Vector2.ZERO, 1.0, 4.0, 0)
	r._merge_shards()
	_check("25 clustered Tier-0 shards merged down to 1 Tier-2 shard", r.shards.count, 1)
	_check("merged shard is Tier-2", r.shards.type_index[0], 2)
	_check("merged shard carries exact 25 XP", r.shards.integrity[0], 25.0)

	# Collect the Tier-2 shard through _step6_detect and verify 25 XP gained.
	r._sheet[0][&"xp_gain"] = 1.0
	r.shards.pos[0] = r.player_pos[0]
	r.xp = 0
	r._xp_rem = 0
	r.xp_needed = 100
	r._step3_rebuild()
	r._step6_detect(DT)
	_check("collecting Tier-2 shard granted 25 XP", r.xp, 25)
	await _done(r, "shards_merge_tier1_and_tier2_and_grant_exact_xp")

func telemetry_records_damage_kills_and_flips() -> void:
	var r := await _bare_run()
	r._sheet[0][&"crit_chance"] = 0.0
	var gid: int = r._gid(0, 0)
	var res: ResolvedExploit = r.resolved[gid]
	var e1: int = r.enemies.spawn(r.player_pos[0] + Vector2(100, 0), Vector2.ZERO, 1.0, r.ENEMY_RADIUS, 0)
	r._spawn_enemy_state(e1, 1.0)
	var e2: int = r.enemies.spawn(r.player_pos[0] + Vector2(140, 0), Vector2.ZERO, 500.0, r.ENEMY_RADIUS, 0)
	r._spawn_enemy_state(e2, 500.0)
	r.queue.begin_tick()
	r._hit(gid, res, e1)
	r.queue.append(HitQueue.Kind.CORRUPTION, gid, e2, r.enemies.generation[e2], 999.0)
	r._steps78_drain()
	var rep: Array = r.exploit_report(0)
	_check("report lists 1 active exploit", rep.size(), 1)
	_check("report records exact damage", float(rep[0]["damage"]), res.damage)
	_check_true("report computes positive dps", float(rep[0]["dps"]) > 0.0)
	_check("report records 1 kill", int(rep[0]["kills"]), 1)
	_check("report records 1 flip", int(rep[0]["flips"]), 1)
	await _done(r, "telemetry_records_damage_kills_and_flips")
