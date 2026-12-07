extends SceneTree

## Windowed visual QA for the Wave 1/2 features, in one command:
##
##   godot -s res://tools/shot_wave2.gd      -> .tmp/wave2-shots/*.png
##
## Two runs. A frozen four-slot party (no world ticks, every actor staged by
## hand) covers the three subnets, the inspector, quick-peek and the draft. A
## live solo Test Bench run covers the drawer, so its DPS readout is made of
## real hits. Test save paths only.
##
## A shot whose feature is not on screen is still saved, then reported, and the
## tool exits 1: a wrong picture must not read as a pass.

const OUT := "res://.tmp/wave2-shots"
const SETTLE_FRAMES := 45
## Wall clock, not frames: an uncapped window would burn a frame budget before
## the bench had ticked, and a missing dependency must not hang the tool.
const TIMEOUT_MS := 30000
const SEED := 20260830
const BENCH_TICKS := 330
const NAMES := ["alpha", "bravo", "cipher", "delta"]

## Local slot: row 1 holds all of frag_packet() with one part under rank (radar
## CLOSE 3/3), row 2 is one card short of bulkhead() (the draft badge).
const LOCAL_BUILD := [
	[[&"packet", 3], [&"interval", 3], [&"fork_bomb", 2]],
	[[&"bounce", 3], [&"on_hit", 3]],
	[[&"chain", 2]],
	[[&"spike", 2]],
	[[&"broadcast", 1]],
]
const MATE_BUILDS := [
	[[[&"chain", 4], [&"on_kill", 2], [&"corrupt", 3]], [[&"packet", 2]]],
	[[[&"broadcast", 3], [&"interval", 2], [&"keylog", 2]], [[&"spike", 3]]],
	[[[&"spike", 4], [&"on_hit", 1]], [[&"bounce", 2]], [[&"packet", 1]]],
]

var run: Node2D
var ui: CanvasLayer
## [shot name or "", setup, ready(frames) -> bool, check -> bool]
var steps: Array = []
var failures := PackedStringArray()
var current := -1
var frames := 0
var step_since := 0
## When _process first found a dependency missing, or -1 while all are present.
var waiting_since := -1
var bench_from := 0
var bench_full_frames := 0

func _initialize() -> void:
	if DisplayServer.get_name() == "headless":
		printerr("shot_wave2 requires a window — run without --headless")
		quit(1)
		return
	SaveGame.use_test_paths()
	SaveGame.use_fresh_state()
	# So the fusion radar names the near-complete recipe instead of "???".
	(SaveGame.load_state()["discovered_fusions"] as Array).append("frag_packet")
	DirAccess.make_dir_recursive_absolute(OUT)
	_start_party_run()
	_plan()

func _process(_dt: float) -> bool:
	var missing := _missing_dependency()
	if missing != "":
		if waiting_since < 0:
			waiting_since = Time.get_ticks_msec()
		if Time.get_ticks_msec() - waiting_since < TIMEOUT_MS:
			return false
		printerr("shot_wave2: gave up waiting for %s (%s run)" % [missing,
			"party" if current < 0 else "bench"])
		quit(1)
		return true
	waiting_since = -1
	if current < 0:
		_begin(0)
		return false
	frames += 1
	var step: Array = steps[current]
	var ready: bool = step[2].call(frames)
	if not ready and Time.get_ticks_msec() - step_since < TIMEOUT_MS:
		return false
	if step[0] != "":
		if not ready:
			failures.append("%s: timed out" % step[0])
		if not step[3].call():
			failures.append("%s: the feature under test is not on screen" % step[0])
		_save(step[0])
	if current + 1 < steps.size():
		_begin(current + 1)
		return false
	for line in failures:
		printerr("FAIL ", line)
	print("shot_wave2: %d problem(s), shots in %s" % [failures.size(),
		ProjectSettings.globalize_path(OUT)])
	run.queue_free()
	quit(0 if failures.is_empty() else 1)
	return false

## What the current run still lacks, or "". Binds `ui` when it appears.
func _missing_dependency() -> String:
	if run == null:
		return "the run scene"
	if run.terrain == null:
		return "run.terrain"
	if ui == null:
		for child in run.get_children():
			if child is CanvasLayer and child.has_method("bind"):
				ui = child
	return "" if ui != null else "the run's UI layer"

func _begin(index: int) -> void:
	current = index
	frames = 0
	step_since = Time.get_ticks_msec()
	steps[index][1].call()

func _step(title: String, setup: Callable, check: Callable = func(): return true,
		ready: Callable = func(n: int): return n >= SETTLE_FRAMES) -> void:
	steps.append([title, setup, ready, check])

func _plan() -> void:
	for n in [1, 2]:
		_step("subnet-%d-combat" % n, _stage_combat.bind(n), _check_combat)
		_step("subnet-%d-collapse" % n, _stage_collapse, _check_collapse)
	_step("subnet-3-combat", _stage_combat.bind(3), _check_combat)
	_step("pause-inspector", func(): ui._toggle_pause(),
		func(): return ui._pause_panel.visible)
	_step("quick-peek", func():
		ui._toggle_pause()
		Input.action_press("peek"),
		func(): return ui._peek.visible and not run.paused and not run.user_paused)
	_step("draft-and-tip", _stage_draft,
		func(): return ui._overlay.visible and ui._tip_panel.visible)
	# No subnet-3 collapse: the last boss wins the campaign instead.
	_step("", _start_bench_run)
	_step("test-bench", _stage_bench, _check_bench, _bench_ready)

func _save(title: String) -> void:
	var path := "%s/%s.png" % [OUT, title]
	var texture := root.get_texture()
	var image: Image = texture.get_image() if texture != null else null
	if image == null or image.save_png(path) != OK:
		failures.append("%s: could not capture" % title)
		return
	print("Saved ", path)

# ------------------------------------------------------------------- runs ---

func _start_party_run() -> void:
	var rows := []
	for s in SessionRules.MAX_PLAYERS:
		rows.append({"slot": s, "name": NAMES[s],
			"program": ProgramTable.IDS[s % ProgramTable.IDS.size()],
			"counters": SaveGame.session_counters()})
	var desc := NetworkSession.validate_descriptor({
		"protocol": SessionRules.PROTOCOL, "session_id": 1, "seed": SEED,
		"delay": 0, "choice_timeout": 0, "roster": rows})
	run = load("res://scenes/run.tscn").instantiate()
	run.configure_session(NetworkSession.create(desc, 0, NetworkSession.Role.HOST))
	run.external_drive = true
	root.add_child(run)

## Replaces the party run. _process holds until the new run's UI is found.
func _start_bench_run() -> void:
	run.queue_free()
	ui = null
	var desc := NetworkSession.validate_descriptor(NetworkSession.solo_descriptor(
		{"slot": 0, "name": "", "program": "operator",
			"counters": SaveGame.session_counters()}, SEED))
	desc["sandbox"] = true
	run = load("res://scenes/run.tscn").instantiate()
	run.configure_session(NetworkSession.create(desc, 0, NetworkSession.Role.SOLO))
	run.input_override = Vector2.ZERO
	run.aim_override = Vector2.RIGHT
	root.add_child(run)

# ---------------------------------------------------------------- staging ---

func _equip(slot: int, build: Array) -> void:
	var table := ModuleTable.by_id()
	var lo: Loadout = run.loadouts[slot]
	lo.exploits.clear()
	for row in build.size():
		for pair in build[row]:
			var m: Module = table[pair[0]]
			lo.place_at(m, row, Exploit.slot_index_of(m.slot), pair[1])
	run._recompile(slot)

func _clear_pools() -> void:
	for pool in [run.enemies, run.projectiles, run.hostiles, run.shards, run.botnet]:
		while pool.count > 0:
			pool.despawn(pool.count - 1)
	run._hit_arcs.clear()
	run._falling.clear()

func _open(at: Vector2) -> Vector2:
	return run.terrain.nearest_open(at.clamp(
		run.terrain.arena().position + Vector2(64, 64),
		run.terrain.arena().end - Vector2(64, 64)))

func _place(slot: int, at: Vector2) -> void:
	run.player_pos[slot] = at
	run.player_prev_pos[slot] = at
	run.player_render_pos[slot] = at

func _enemy(at: Vector2, type: int) -> int:
	var hp: float = run.enemy_types[type].integrity
	var i: int = run.enemies.spawn(_open(at), Vector2.ZERO, hp, run.ENEMY_RADIUS, type)
	if i >= 0:
		run._spawn_enemy_state(i, hp)
		run._enemy_target[i] = 0
	return i

func _type_with(behaviour: int) -> int:
	for t in run.enemy_types.size():
		if run.enemy_types[t].behaviour == behaviour and not run._is_miniboss(t) \
				and not run.enemy_types[t].id in EnemyTable.BOSS_IDS:
			return t
	failures.append("no enemy with behaviour %d" % behaviour)
	return 0

func _shot(from: Vector2, toward: Vector2, slot: int) -> void:
	var dir := (toward - from).normalized()
	var p: int = run.projectiles.spawn(from, dir * 500.0, 1.0, run.PROJECTILE_RADIUS, 0)
	if p >= 0:
		run._proj_owner[p] = run._gid(slot, 0)
		run._mine_left[p] = 0.0
		run._orbit_left[p] = 0.0

## Somewhere with a floor zone on screen: the zone nearest the arena centre.
func _viewpoint() -> Vector2:
	var centre: Vector2 = run.terrain.arena().get_center()
	var best := centre
	var best_d := INF
	for entry in run.terrain.rects:
		if entry[1] == Terrain.Kind.WALL:
			continue
		var mid: Vector2 = (entry[0] as Rect2).get_center()
		if mid.distance_squared_to(centre) < best_d:
			best_d = mid.distance_squared_to(centre)
			best = mid
	return _open(best + Vector2(-170.0, 70.0))

func _stage_hud(n: int) -> void:
	ui.tips_enabled = false
	run._stalled_ticks = 0
	run.director.elapsed = 127.0
	run.level = 17
	run.salvage = 1420
	run.xp = 42
	run.xp_needed = 100
	_equip(0, LOCAL_BUILD)
	for s in range(1, SessionRules.MAX_PLAYERS):
		_equip(s, MATE_BUILDS[s - 1])
	# Seeded so the per-row DPS and share bars read like a run in progress.
	for s in SessionRules.MAX_PLAYERS:
		run.kills[s] = 640 - s * 90
		run.flips[s] = 31 - s * 4
		for e in run.loadouts[s].exploits.size():
			var gid: int = run._gid(s, e)
			run._exploit_dmg[gid] = float(48000 / (e + 1) - s * 700) * n
			run._exploit_kills[gid] = 210 / (e + 1)
			run._exploit_flips[gid] = 12 / (e + 1)

func _stage_combat(n: int) -> void:
	while run.subnet < n:
		run._advance_subnet()
	_clear_pools()
	_stage_hud(n)
	var p := _viewpoint()
	var mate := _open(p + Vector2(-180.0, 60.0))
	run.slot_state[3] = run.SlotState.DEAD
	_place(0, p)
	_place(1, mate)
	_place(2, _open(p + Vector2(1300.0, -300.0)))
	_place(3, _open(p + Vector2(-300.0, 1200.0)))
	run.player_health[0] = run._eff_integrity(0) * 0.7
	run.player_health[1] = run._eff_integrity(1) * 0.9
	run.player_health[2] = run._eff_integrity(2) * 0.45
	run.player_health[3] = 0.0
	run.player_shield[0] = 26.0

	# One objective off screen for a pip, one chest each side of the screen edge.
	run.ops_state = 1
	run.ops_pos = _open(p + Vector2(900.0, -900.0))
	run.ops_start = run.ops_pos
	run.ops_end = run.ops_pos
	run.ops_progress = 5.0
	var chests := [_open(p + Vector2(40.0, -280.0)), _open(p + Vector2(-1000.0, 700.0))]
	for c in chests.size():
		run.caches.chest_pos[c] = chests[c]
		run.caches.chest_subnet[c] = n
		run.caches.chest_alive[c] = 1
	run.caches.chest_count = chests.size()

	var chaser := _type_with(EnemyTable.Behaviour.CHASE)
	var ranged := _type_with(EnemyTable.Behaviour.RANGED)
	for k in 28:
		var around := DetMath.unit(float(k) * 2.39996)
		var i := _enemy(p + around * (190.0 + 52.0 * sqrt(float(k))), chaser)
		if i >= 0 and k % 5 == 0:
			run.apply_slow(i, 0.5, 999.0)
	for k in 3:
		var frosted := _enemy(p + Vector2(110.0 - 45.0 * k, 90.0 + 25.0 * k), chaser)
		if frosted >= 0:
			run.apply_slow(frosted, 0.5, 999.0)

	var charger := _enemy(p + Vector2(210.0, -70.0), _type_with(EnemyTable.Behaviour.CHARGER))
	if charger >= 0:
		run._ai_phase[charger] = run.CH_WINDUP
		run._ai_timer[charger] = run.CHARGE_WINDUP * 0.25

	for offset in [Vector2(-60.0, -300.0), Vector2(300.0, 120.0), Vector2(-320.0, -80.0)]:
		var from := _open(p + offset)
		_enemy(from, ranged)
		run._fire_hostile(from.lerp(p, 0.4), (p - from).normalized())
		run._fire_hostile(from.lerp(p, 0.65), (p - from).normalized())
	for k in 5:
		_shot(mate + Vector2(-30.0 - 28.0 * k, 12.0 * k), mate + Vector2(-300.0, 120.0), 1)
		_shot(p + Vector2(40.0 + 28.0 * k, 30.0 + 10.0 * k), p + Vector2(400.0, 180.0), 0)

	run.player_facing[0] = Vector2(210.0, -70.0).normalized()
	run.player_facing[1] = Vector2(-1.0, 0.4).normalized()
	run._skill_cd[0] = run.skill_cd_max(0) * 0.4
	run._hit_arcs.append([Vector2(-0.3, -1.0).normalized(), run.HIT_ARC_LIFE])
	_finish_staging(run.ZOOM_NORMAL)

## The arena half gone, seen from just inside the frontier.
func _stage_collapse() -> void:
	_clear_pools()
	var ground: Terrain = run.terrain
	ground.open_gate()
	ground.build_distance_field()
	run.phase = run.Phase.CLEARED
	run.collapse_left = run._collapse_seconds() * 0.5
	ground.collapse_to(int(ground.max_dist * 0.55))
	ground.collapse_to(int(ground.max_dist * 0.50))
	var band: Array = []
	for c in ground.just_voided:
		band.append(ground.origin + Vector2(float(c % ground.w), float(c / ground.w)) * Terrain.CELL)
	if band.is_empty():
		failures.append("collapse: nothing voided on subnet %d" % run.subnet)
		return
	var centre := ground.arena().get_center()
	var edge: Vector2 = band[0]
	for at in band:
		if at.distance_squared_to(centre) < edge.distance_squared_to(centre):
			edge = at
	var out := (ground.teleporter_pos() - edge).normalized()
	var p := edge
	for d in range(180, 1400, 32):
		p = edge + out * float(d)
		if not ground.is_solid(p) and not ground.is_void(p):
			break
	run.ops_state = 0
	run.caches.chest_count = 0
	_place(0, p)
	_place(1, _open(p + out * 90.0))
	_place(2, _open(p + out * 1200.0))
	_place(3, _open(p + out * 700.0))
	for k in band.size():
		if run._falling.size() >= run.MAX_FALLING:
			break
		if band[k].distance_to(p) < 800.0:
			run._falling.append([band[k], 0.04 + fmod(float(k) * 0.083, 0.6)])
	run._route_cell = ground.cell_index(p)
	run._route = ground.route_from(p)
	var chaser := _type_with(EnemyTable.Behaviour.CHASE)
	for k in 10:
		var at := p + DetMath.unit(float(k) * 2.39996) * (170.0 + 20.0 * k)
		if not ground.is_void(_open(at)):
			_enemy(at, chaser)
	_finish_staging(run.ZOOM_WIDE)

func _finish_staging(zoom: float) -> void:
	run._camera.zoom = Vector2(zoom, zoom)
	run._depth_sort()
	run._snapshot_render_state()
	ui._refresh()

## Three fixed cards: one that completes bulkhead() on row 2, one plain, one
## top rarity, so every border and badge is on screen.
func _stage_draft() -> void:
	Input.action_release("peek")
	ui.tips_enabled = true
	var slot: int = run.local_slot
	run._offer_cards(slot)
	var table := ModuleTable.by_id()
	var open: Dictionary = run.offers.open[slot]
	if open.is_empty():
		failures.append("draft: no offer opened")
		return
	open["contents"] = PackedInt32Array([run._encode_card(table[&"harden"]),
		run._encode_card(table[&"keylog"]), run._encode_card(table[&"overclock"])])
	open["rarities"] = PackedInt32Array([OfferManager.Rarity.RARE,
		OfferManager.Rarity.STANDARD, OfferManager.Rarity.EPIC])
	run._emit_local_offer()

func _stage_bench() -> void:
	if not run.sandbox_mode or ui._drawer == null:
		printerr("shot_wave2: the Test Bench run did not enter sandbox mode")
		quit(1)
		return
	var slot: int = run.local_slot
	var rows := [[0, &"packet", 3], [0, &"interval", 3], [0, &"fork_bomb", 2],
		[1, &"chain", 3], [2, &"broadcast", 3], [3, &"spike", 3], [4, &"mirror", 2]]
	for r in rows:
		if not run._sandbox.set_slot_module(run, slot, r[0], r[1], r[2]):
			failures.append("test-bench: refused %s on row %d" % [r[1], r[0] + 1])
	ui._drawer._spawn_dummies(true)
	bench_from = run.tick
	ui._refresh()

## A full DPS window counted from the dummies, not from the run's creation (the
## bench ticks all through the step before), then frames for the drawer to draw
## it.
func _bench_ready(_n: int) -> bool:
	if run.tick - bench_from < BENCH_TICKS:
		return false
	bench_full_frames += 1
	return bench_full_frames > 3

# ----------------------------------------------------------------- checks ---

func _check_combat() -> bool:
	return ui._radar.visible and not ui._pips.pips.is_empty() \
		and run.hostiles.count > 0 and run.projectiles.count > 0

func _check_collapse() -> bool:
	return run.phase == run.Phase.CLEARED and not run._falling.is_empty()

func _check_bench() -> bool:
	return ui._drawer.is_visible_in_tree() and run._sandbox.dummy_count() > 0 \
		and run._sandbox.rolling_dps() > 0.0 \
		and not ui._drawer.dps_label.text.begins_with("DPS (5s) 0.0 ") \
		and run.loadouts[run.local_slot].exploits.size() == Loadout.MAX_EXPLOITS
