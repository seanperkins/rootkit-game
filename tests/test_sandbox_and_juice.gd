extends SceneTree

## The Test Bench and the presentation pass over the run.
##
## The bench must never reach the save, its dummies must give an honest rolling
## DPS, aim assist must arrive as an ordinary staged aim, and nothing added for
## looks may move the state hash.

var failures := 0
var finished := {}
const DT := 1.0 / 60.0

const CASES := ["the_dps_window_is_five_seconds", "the_bench_never_touches_the_save",
	"the_bench_runs_no_campaign", "only_a_solo_run_can_enter",
	"dummies_stand_and_read_dps", "waves_and_clearing", "build_edits",
	"aim_assist_stages_the_nearest", "comfort_prefs", "presentation_is_not_hashed",
	"the_camera_pulls_back", "every_new_draw_path_runs"]

func _initialize() -> void:
	SaveGame.use_test_paths()
	print("ROOTKIT — test bench and juice\n")
	the_dps_window_is_five_seconds()
	await the_bench_never_touches_the_save()
	await the_bench_runs_no_campaign()
	await only_a_solo_run_can_enter()
	await dummies_stand_and_read_dps()
	await waves_and_clearing()
	await build_edits()
	await aim_assist_stages_the_nearest()
	await comfort_prefs()
	await presentation_is_not_hashed()
	await the_camera_pulls_back()
	await every_new_draw_path_runs()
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

func _run(sandbox: bool, players: int = 1,
		role: int = NetworkSession.Role.SOLO) -> Node2D:
	var rows := []
	for s in players:
		rows.append({"slot": s, "name": "p%d" % s,
			"counters": SaveGame.session_counters()})
	var desc := NetworkSession.validate_descriptor({
		"protocol": SessionRules.PROTOCOL, "session_id": 1, "seed": 20260830,
		"delay": 0, "choice_timeout": 0, "roster": rows})
	# AFTER validation, which keeps only the keys it knows.
	if sandbox:
		desc["sandbox"] = true
	var r: Node2D = load("res://scenes/run.tscn").instantiate()
	r.external_drive = true
	r.configure_session(NetworkSession.create(desc, 0, role))
	root.add_child(r)
	await process_frame
	r.input_override = Vector2.ZERO
	return r

func _done(r: Node2D, name: String) -> void:
	r.free()
	await process_frame
	finished[name] = true

func _step(r: Node2D, ticks: int) -> void:
	for t in ticks:
		r._physics_process(DT)

func _enemy(r: Node2D, at: Vector2, id: StringName = &"daemon") -> int:
	var ti := EnemyTable.index_of(id)
	var i: int = r.enemies.spawn(at, Vector2.ZERO, 50.0, r.ENEMY_RADIUS, ti)
	r._spawn_enemy_state(i, 50.0, r.enemy_types[ti].behaviour)
	return i

func _save_copy() -> Dictionary:
	return SaveGame.load_state().duplicate(true)

func _recipe(interval: bool) -> RecipeTable.Recipe:
	for rec in RecipeTable.all():
		if (rec.fused.trigger_kind == Module.TriggerKind.INTERVAL) == interval:
			return rec
	return null

func the_dps_window_is_five_seconds() -> void:
	var c := SandboxController.new()
	for t in 300:
		c.record_damage(10.0)
		c.step_tick()
	_check("ten a tick reads as six hundred a second",
		roundi(c.rolling_dps()), 600)
	for t in 150:
		c.step_tick()
	_check("half the window gone, half the reading", roundi(c.rolling_dps()), 300)
	for t in 150:
		c.step_tick()
	_check("and nothing after five idle seconds", roundi(c.rolling_dps()), 0)
	c.record_damage(NAN)
	c.record_damage(INF)
	c.record_damage(-5.0)
	c.step_tick()
	_check("junk damage is ignored", c.rolling_dps(), 0.0)
	c.record_damage(500.0)
	c.step_tick()
	c.reset_dps()
	_check("reset empties the window", c.rolling_dps(), 0.0)
	finished["the_dps_window_is_five_seconds"] = true

## Drive every write site the run has. `_earn` is the control: the same calls on
## an ordinary run must change the save, or the bench's silence proves nothing.
func _earn(r: Node2D) -> void:
	var rec := _recipe(true)
	var lo: Loadout = r.loadouts[0]
	var table := ModuleTable.by_id()
	lo.exploits[0].vector = EquippedModule.new(table[rec.vector_id], Exploit.FUSION_MIN_RANK)
	lo.exploits[0].trigger = EquippedModule.new(table[rec.trigger_id], Exploit.FUSION_MIN_RANK)
	lo.exploits[0].payloads[0] = EquippedModule.new(table[rec.payload_id], Exploit.FUSION_MIN_RANK)
	r._recompile(0)
	r._open_offer(0, r.OfferKind.FUSION, r._fusion_pairs(0))
	r._apply_choice(0, 0, -1, int(r.offers.open[0]["seq"]))
	_check_true("the fusion compiled", lo.exploits[0].head_is_fused())
	r.kills[0] = 500
	r.flips[0] = 50
	r.salvage = 1000
	r._bank_progress(true)
	r._terminal(NetworkSession.Outcome.WIN)

func the_bench_never_touches_the_save() -> void:
	var r: Node2D = await _run(true)
	_check_true("the descriptor key opens the bench", r.sandbox_mode)
	var before := _save_copy()
	_earn(r)
	_check("bank, fusion and win leave the save alone", SaveGame.load_state(), before)
	r.free()
	await process_frame

	var live: Node2D = await _run(false)
	var start := _save_copy()
	_earn(live)
	var after := SaveGame.load_state()
	_check_true("control: a real run banks salvage", after["salvage"] > start["salvage"])
	_check_true("control: a real run records the fusion",
		after["discovered_fusions"].size() > start["discovered_fusions"].size())
	_check_true("control: a real win raises security",
		int(after["max_security"]) > int(start["max_security"]))
	SaveGame.use_test_paths()
	await _done(live, "the_bench_never_touches_the_save")

func the_bench_runs_no_campaign() -> void:
	var r: Node2D = await _run(true)
	_step(r, 900)
	_check("no wave ever spawns", r.enemies.count, 0)
	_check("the director never ran", r.director.elapsed, 0.0)
	_check("no block appeared", r.blocks.alive, false)
	_check("and no caches are placed", r.caches.cache_count, 0)
	r._gain_xp(100000, 0)
	_check("no XP", r.xp, 0)
	_check("no level", r.level, 1)
	var i := _enemy(r, r.player_pos[0] + Vector2(200, 0), &"fork_bomb")
	r.queue.begin_tick()
	r.queue.append(HitQueue.Kind.DAMAGE, r._gid(0, 0), i, r.enemies.generation[i], 9999.0)
	r._steps78_drain()
	_check("a mini-boss kill drops no chest", r.caches.chest_count, 0)
	_check("and owes no level", r.pending_levels, 0)
	_check("so no draft opens", r.paused, false)
	await _done(r, "the_bench_runs_no_campaign")

func only_a_solo_run_can_enter() -> void:
	var r: Node2D = await _run(true, 2, NetworkSession.Role.HOST)
	_check("a networked run ignores the descriptor key", r.sandbox_mode, false)
	_check("and refuses the call", r.enter_sandbox(), false)
	r.free()
	await process_frame
	var s: Node2D = await _run(false)
	_enemy(s, s.player_pos[0] + Vector2(300, 0))
	_check("a solo run can switch over after ready", s.enter_sandbox(), true)
	_check("which empties the arena", s.enemies.count, 0)
	await _done(s, "only_a_solo_run_can_enter")

func dummies_stand_and_read_dps() -> void:
	var r: Node2D = await _run(true)
	var c: SandboxController = r._sandbox
	_check("a lone dummy", c.spawn_dummies(r, false), 1)
	var anchor: Vector2 = r.enemies.pos[0]
	var health: float = r.player_health[0]
	r.aim_override = (anchor - r.player_pos[0]).normalized()
	_step(r, 600)
	_check_true("the starter weapon registers DPS", c.rolling_dps() > 0.0)
	_check("the dummy is still there", r.enemies.count, 1)
	_check("at full integrity", r.enemies.integrity[0], SandboxController.DUMMY_HP)
	_check("and where it was put", r.enemies.pos[0], anchor)
	_check("having hurt nobody", r.player_health[0], health)

	# Standing inside one costs nothing either.
	r.player_pos[0] = anchor
	_step(r, 60)
	_check("a dummy deals no contact damage", r.player_health[0], health)

	r.enemies.state[0] = Population.FLIPPED
	r.enemies.integrity[0] = SandboxController.DUMMY_HP - 40.0
	c.reset_dps()
	c.step_dummies(r)
	c.step_tick()
	_check("a flipped dummy stands back up", r.enemies.state[0], Population.ALIVE)
	_check("and what it took is counted", roundi(c.rolling_dps() * 5.0), 40)

	_check("a cluster replaces it", c.spawn_dummies(r, true), 12)
	_check("with no stragglers", r.enemies.count, 12)
	_step(r, 120)
	_check("the cluster holds", r.enemies.count, 12)
	await _done(r, "dummies_stand_and_read_dps")

func waves_and_clearing() -> void:
	var r: Node2D = await _run(true)
	var c: SandboxController = r._sandbox
	c.spawn_dummies(r, false)
	_check("a wave of ten", c.spawn_test_wave(r, 0, 10), 10)
	_check("joins the dummy", r.enemies.count, 11)
	for id in EnemyTable.BOSS_IDS:
		_check("boss %s is refused" % id,
			c.spawn_test_wave(r, EnemyTable.index_of(id), 1), 0)
	_check("a bad index is refused", c.spawn_test_wave(r, 999, 1), 0)
	_check_true("worms spawn as chains", c.spawn_test_wave(r, r.WORM_TYPE, 2) == 2)

	# Replacing a dummy buried under the wave must keep the parallel arrays whole.
	var marked: int = r.enemies.count - 1
	r._spawn_hp[marked] = 1234.0
	var gen: int = r.enemies.generation[marked]
	c.spawn_dummies(r, false)
	var found := -1
	for i in r.enemies.count:
		if r.enemies.generation[i] == gen:
			found = i
	_check_true("the tail enemy survived the removal", found >= 0)
	_check("and kept its own spawn integrity", r._spawn_hp[found], 1234.0)

	c.clear_arena(r)
	_check("clear empties the enemies", r.enemies.count, 0)
	_check("and the projectiles", r.projectiles.count, 0)
	_check("and forgets the dummies", c.dummy_count(), 0)
	_check("and the reading", c.rolling_dps(), 0.0)
	_step(r, 5)
	await _done(r, "waves_and_clearing")

func build_edits() -> void:
	var r: Node2D = await _run(true)
	var c: SandboxController = r._sandbox
	var lo: Loadout = r.loadouts[0]
	_check_true("a vector lands on a second row",
		c.set_slot_module(r, 0, 1, &"broadcast", 3))
	_check("at the asked rank", lo.exploits[1].vector.rank, 3)
	_check_true("and compiles", r._resolved(r._gid(0, 1)) != null)
	_check_true("re-placing it moves it",
		c.set_slot_module(r, 0, 2, &"broadcast", 5))
	_check("one id, one slot", lo.holds(&"broadcast"), 2)
	_check_true("an event trigger goes where another row still fires",
		c.set_slot_module(r, 0, 2, &"on_kill", 1))
	_check("but not onto the last self-firing row",
		c.set_slot_module(r, 0, 0, &"on_hit", 1), false)
	_check("which leaves the board as it was", lo.exploits[2].trigger.module.id, &"on_kill")
	_check("an unknown id is refused", c.set_slot_module(r, 0, 0, &"nope", 1), false)
	_check("a row past the board is refused",
		c.set_slot_module(r, 0, Loadout.MAX_EXPLOITS, &"chain", 1), false)
	_check_true("rank zero removes", c.set_slot_module(r, 0, 2, &"on_kill", 0))
	_check("it is gone", lo.holds(&"on_kill"), -1)

	var found := SaveGame.discovered_fusions().size()
	var rec := _recipe(true)
	_check_true("a fusion assembles and compiles",
		c.apply_fusion(r, 0, 0, rec.fused.id))
	_check("on the asked row", lo.holds(rec.fused.id), 0)
	_check("without touching the codex", SaveGame.discovered_fusions().size(), found)
	var event := _recipe(false)
	c.switch_program(r, 0, "operator")
	lo = r.loadouts[0]
	_check("an event fusion cannot replace the only weapon",
		c.apply_fusion(r, 0, 0, event.fused.id), false)
	_check("and the starter is untouched", lo.holds(&"packet"), 0)

	_check_true("switching to virus", c.switch_program(r, 0, "virus"))
	lo = r.loadouts[0]
	_check("takes its vector", lo.exploits[0].vector.module.id, &"chain")
	_check("and its payload", lo.exploits[0].payloads[0].module.id, &"corrupt")
	_check("and its skill", r.skill_name(0), "CORRUPT PULSE")
	_check("an unknown program is refused", c.switch_program(r, 0, "nobody"), false)
	r.free()
	await process_frame

	var live: Node2D = await _run(false)
	var inert := SandboxController.new()
	_check("outside the bench: no module edits",
		inert.set_slot_module(live, 0, 1, &"broadcast", 1), false)
	_check("no program switch", inert.switch_program(live, 0, "ghost"), false)
	_check("no dummies", inert.spawn_dummies(live, true), 0)
	_check("no wave", inert.spawn_test_wave(live, 0, 5), 0)
	await _done(live, "build_edits")

func aim_assist_stages_the_nearest() -> void:
	SaveGame.load_state()["prefs"]["aim_mode"] = 1.0
	var r: Node2D = await _run(true)
	var here: Vector2 = r.player_pos[0]
	r._poll_local_input()
	_check("nothing in range, no aim", r.aims[0], Vector2.ZERO)
	_enemy(r, here + Vector2(0, -950))
	r._poll_local_input()
	_check("past 900 px is out of range", r.aims[0], Vector2.ZERO)
	_enemy(r, here + Vector2(0, 600))
	var near := _enemy(r, here + Vector2(-300, 0))
	r._poll_local_input()
	_check_true("aims at the nearest", r.aims[0].dot(Vector2.LEFT) > 0.999)
	r._arriving[near] = 1.0
	r._poll_local_input()
	_check_true("an arriving enemy is not a target", r.aims[0].dot(Vector2.DOWN) > 0.999)
	r._arriving[near] = 0.0
	r.aim_override = Vector2.UP
	r._poll_local_input()
	_check_true("manual aim wins", r.aims[0].dot(Vector2.UP) > 0.999)
	r.aim_override = null
	r._mouse_aim_left = 1.0
	r._mouse_iso = r.to_iso(here + Vector2(100, 0))
	r.player_render_pos[0] = here
	r._poll_local_input()
	_check_true("a mouse that just moved wins", r.aims[0].dot(Vector2.RIGHT) > 0.999)
	r._mouse_aim_left = 0.0
	# The ring keeps the FIRST record submitted for a tick, and the polls above
	# left an empty one for the next. Consume that, then step a fresh one.
	r._physics_process(DT)
	r._physics_process(DT)
	_check_true("and the tick turns the ship to it",
		r.player_facing[0].dot(Vector2.LEFT) > 0.99)
	SaveGame.load_state()["prefs"]["aim_mode"] = 0.0
	r.refresh_comfort_prefs()
	r._poll_local_input()
	_check("manual mode leaves the aim empty", r.aims[0], Vector2.ZERO)
	await _done(r, "aim_assist_stages_the_nearest")

func comfort_prefs() -> void:
	var prefs: Dictionary = SaveGame.load_state()["prefs"]
	var saved := prefs.duplicate()
	prefs["flash_intensity"] = "loud"
	prefs["ally_fx_opacity"] = NAN
	var r: Node2D = await _run(false, 2)
	_check("junk flash intensity falls back", r._flash_pref, 1.0)
	_check("a NaN opacity falls back", r._ally_fx_pref, 0.65)
	prefs["flash_intensity"] = 0.25
	prefs["ally_fx_opacity"] = 0.5
	r.user_paused = true
	r.user_paused = false
	_check("leaving pause applies a changed pref", r._flash_pref, 0.25)
	r._damage_player(0, 1.0)
	_check("the vignette scales with it", r._vignette, 0.25)

	for s in 2:
		var p: int = r.projectiles.spawn(r.player_pos[s], Vector2.RIGHT, 1.0, 4.0, 0)
		r._proj_owner[p] = r._gid(s, 0)
		r._mine_left[p] = 0.0
		r._orbit_left[p] = 0.0
	r._update_renderers()
	var mm: MultiMesh = r._mm_proj.multimesh
	# The headless dummy renderer stores no instance data: every colour reads
	# back as opaque black. Run this suite windowed to exercise these.
	var readable := DisplayServer.get_name() != "headless"
	if readable:
		_check_true("own shots stay opaque",
			is_equal_approx(mm.get_instance_color(0).a, 1.0))
		_check_true("a teammate's are dimmed",
			absf(mm.get_instance_color(1).a - 0.5) < 0.01)
	else:
		print("  skip  ally shot dimming — no renderer to read colours back from")

	var e := _enemy(r, r.player_pos[0] + Vector2(100, 0))
	r._depth_sort()
	r._update_renderers()
	var plain: Color = r._mm_enemy.multimesh.get_instance_color(0)
	r.apply_slow(e, 0.5, 2.0)
	r._update_renderers()
	var frosted: Color = r._mm_enemy.multimesh.get_instance_color(0)
	if readable:
		_check_true("a slowed enemy frosts", frosted.b > plain.b)
	else:
		print("  skip  frost tint — no renderer to read colours back from")
	# Restored, not erased: every later run builds a settings panel that reads
	# both keys, and a sanitised save always holds them.
	for key in ["flash_intensity", "ally_fx_opacity"]:
		prefs[key] = saved[key]
	await _done(r, "comfort_prefs")

func presentation_is_not_hashed() -> void:
	var r: Node2D = await _run(false, 2)
	_step(r, 1)
	r.director.boss_spawned = true
	r._damage_player(0, 2.0, r.player_pos[0] + Vector2(50, 0))
	_check("a hit leaves a direction arc", r._hit_arcs.size(), 1)
	_check_true("pointing at its source", r._hit_arcs[0][0].dot(Vector2.RIGHT) > 0.999)
	r._skill_cd[0] = 1.0
	r._activate_skill(1)
	_check("a teammate's skill rings", r._skill_rings.size(), 1)
	r._present(DT)
	r._skill_cd[0] = 0.0
	var before: int = r._state_hash()
	r._present(DT)
	_check_true("cooldown reaching zero pulses", r._skill_ready_pulse > 0.0)
	for t in 120:
		r._present(DT)
	_check("the arcs expire", r._hit_arcs.size(), 0)
	_check("the rings expire", r._skill_rings.size(), 0)
	_check("the pulse expires", r._skill_ready_pulse, 0.0)
	_check_true("the camera moved", r._camera.zoom.x < r.ZOOM_NORMAL)
	_check("and the hash never did", r._state_hash(), before)
	r._skill_rings.clear()
	r._activate_skill(0)
	_check("the local player's own skill rings nothing", r._skill_rings.size(), 0)
	await _done(r, "presentation_is_not_hashed")

func the_camera_pulls_back() -> void:
	var r: Node2D = await _run(false)
	_check_true("at rest", is_equal_approx(r._camera.zoom.x, r.ZOOM_NORMAL))
	var rest: Rect2 = r._visible_world_rect()
	r.phase = r.Phase.CLEARED
	for t in 300:
		r._present(DT)
	_check_true("pulled back for the collapse",
		absf(r._camera.zoom.x - r.ZOOM_WIDE) < 0.001)
	var wide: Rect2 = r._visible_world_rect()
	_check_true("the cull widens with it",
		wide.size.x > rest.size.x * 1.1 and wide.size.y > rest.size.y * 1.1)
	_check_true("and still contains the resting one", wide.encloses(rest))
	r.phase = r.Phase.FIGHTING
	r.director.boss_spawned = true
	for t in 60:
		r._present(DT)
	_check_true("held back for the boss", r._camera.zoom.x < r.ZOOM_NORMAL - 0.05)
	r.director.boss_spawned = false
	for t in 300:
		r._present(DT)
	_check_true("and eases home", absf(r._camera.zoom.x - r.ZOOM_NORMAL) < 0.001)
	await _done(r, "the_camera_pulls_back")

## A script error inside a draw callback is only visible if the callback runs,
## so build every state the new drawing reads and let frames go by.
func every_new_draw_path_runs() -> void:
	var r: Node2D = await _run(false, 2)
	var drawn := [0, 0]
	r.draw.connect(func(): drawn[0] += 1)
	r._clarity.draw.connect(func(): drawn[1] += 1)
	var here: Vector2 = r.player_pos[0]
	var charger := _enemy(r, here + Vector2(150, 0), &"sentinel")
	r._ai_phase[charger] = r.CH_WINDUP
	r._ai_timer[charger] = 0.3
	r._enemy_target[charger] = 0
	var panic := _enemy(r, here + Vector2(-150, 0), &"kernel_panic")
	r._ai_aim[panic] = Vector2(0.5, 0.0)
	r.hostiles.spawn(here + Vector2(0, 120), Vector2(0, -260), 1.0, 5.0, 0)
	r._damage_player(0, 1.0, here + Vector2(0, 100))
	r._skill_cd[0] = 2.0
	r._skill_ready_pulse = 0.2
	r._activate_skill(1)
	r.director.boss_spawned = true
	r._spire_progress[0] = 3.0
	r._depth_sort()
	for t in 3:
		await process_frame
	r.director.boss_spawned = false
	r.ops_state = 1
	r.ops_pos = here + Vector2(60, 60)
	r.ops_progress = 6.0
	for t in 3:
		await process_frame
	_check_true("the world canvas drew", drawn[0] > 0)
	_check_true("the clarity canvas drew", drawn[1] > 0)
	_check_true("the clarity canvas sits over the swarm",
		r._clarity.z_index > r._mm_enemy.z_index
		and r._clarity.z_index > r._mm_proj.z_index
		and r._clarity.z_index < r.PROPS_Z)
	await _done(r, "every_new_draw_path_runs")
