extends SceneTree

## Edge pips and the wireframe radar: the projection math with no run, then
## both nodes mounted in a real run's HUD. Every live case also proves the HUD
## leaves the state hash alone.

const Pips := preload("res://scripts/ui/edge_pips.gd")
const Radar := preload("res://scripts/ui/wireframe_radar.gd")

const VP := Vector2(1280, 720)
const HALF := Vector2(640, 360)
const MARGIN := 30.0

var failures := 0
var finished := {}

const CASES := ["targets_on_screen_get_no_pip", "offscreen_targets_clamp_to_the_border",
	"zoom_decides_what_is_offscreen", "bad_input_is_not_a_pip", "solo_loot_and_ops",
	"coop_teammates", "sentinel_spires", "the_worm_is_one_pip", "the_cap_keeps_priority",
	"collapse_lights_the_teleporter", "the_radar_caches_walls", "the_radar_toggles"]

func _initialize() -> void:
	print("ROOTKIT — tactical hud\n")
	SaveGame.use_test_paths()
	SaveGame.use_fresh_state()
	await process_frame
	targets_on_screen_get_no_pip()
	offscreen_targets_clamp_to_the_border()
	zoom_decides_what_is_offscreen()
	bad_input_is_not_a_pip()
	await solo_loot_and_ops()
	await coop_teammates()
	await sentinel_spires()
	await the_worm_is_one_pip()
	await the_cap_keeps_priority()
	await collapse_lights_the_teleporter()
	await the_radar_caches_walls()
	await the_radar_toggles()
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

# ------------------------------------------------------------------ math ---

## The world point that lands `screen_off` pixels from the middle of the view.
func _world_at(centre: Vector2, screen_off: Vector2, zoom := Vector2.ONE) -> Vector2:
	return Pips.uniso(centre + screen_off / zoom)

func targets_on_screen_get_no_pip() -> void:
	var centre := Vector2(120, -40)
	for off in [Vector2.ZERO, Vector2(600, 0), Vector2(0, -350), Vector2(-620, 340)]:
		var pip := Pips.compute_edge_pip(_world_at(centre, off), centre, HALF, MARGIN, Vector2.ONE)
		_check("on screen at %s is not a pip" % off, pip["visible"], false)
	finished["targets_on_screen_get_no_pip"] = true

func offscreen_targets_clamp_to_the_border() -> void:
	var centre := Vector2(120, -40)
	# [screen direction, expected clamped position]
	var rows := [
		["N", Vector2(0, -1), Vector2(640, 30)],
		["S", Vector2(0, 1), Vector2(640, 690)],
		["E", Vector2(1, 0), Vector2(1250, 360)],
		["W", Vector2(-1, 0), Vector2(30, 360)],
		["NE", Vector2(1, -1), Vector2(970, 30)],
		["SE", Vector2(1, 1), Vector2(970, 690)],
		["SW", Vector2(-1, 1), Vector2(310, 690)],
		["NW", Vector2(-1, -1), Vector2(310, 30)],
	]
	for row in rows:
		var dir: Vector2 = row[1]
		var world := _world_at(centre, dir * 2000.0)
		var pip := Pips.compute_edge_pip(world, centre, HALF, MARGIN, Vector2.ONE)
		_check("%s is a pip" % row[0], pip["visible"], true)
		_check("%s sits on the inset border" % row[0],
			(pip["pos"] as Vector2).distance_to(row[2]) < 0.1, true)
		_check("%s points at the target" % row[0],
			absf(angle_difference(pip["angle"], dir.angle())) < 0.001, true)
		_check("%s reports world distance" % row[0],
			pip["dist_m"], int(Pips.uniso(centre).distance_to(world)))
	finished["offscreen_targets_clamp_to_the_border"] = true

func zoom_decides_what_is_offscreen() -> void:
	var world := _world_at(Vector2.ZERO, Vector2(500, 0))
	_check("500 px east is on screen at zoom 1",
		Pips.compute_edge_pip(world, Vector2.ZERO, HALF, MARGIN, Vector2.ONE)["visible"], false)
	_check("and off it at zoom 1.5",
		Pips.compute_edge_pip(world, Vector2.ZERO, HALF, MARGIN, Vector2(1.5, 1.5))["visible"], true)
	finished["zoom_decides_what_is_offscreen"] = true

func bad_input_is_not_a_pip() -> void:
	_check("the no-courier sentinel is not a pip",
		Pips.compute_edge_pip(Vector2(INF, INF), Vector2.ZERO, HALF, MARGIN, Vector2.ONE)["visible"], false)
	_check("a zero zoom does not divide anything by nothing",
		Pips.compute_edge_pip(Vector2(9000, 0), Vector2.ZERO, HALF, MARGIN, Vector2.ZERO)["visible"], true)
	finished["bad_input_is_not_a_pip"] = true

# ------------------------------------------------------------------ live ---

func _run(players: int = 1) -> Node2D:
	SaveGame.use_fresh_state()
	var rows := []
	for s in players:
		rows.append({"slot": s, "name": "p%d" % s, "counters": {}})
	var desc := NetworkSession.validate_descriptor({"protocol": SessionRules.PROTOCOL,
		"session_id": 1, "seed": 42, "delay": 0, "choice_timeout": 0, "roster": rows})
	var r: Node2D = load("res://scenes/run.tscn").instantiate()
	r.external_drive = true
	r.input_override = Vector2.ZERO
	r.configure_session(NetworkSession.create(desc, 0,
		NetworkSession.Role.SOLO if players == 1 else NetworkSession.Role.HOST))
	root.add_child(r)
	await process_frame
	return r

## The Wave 2 mounting snippet, verbatim in shape.
func _mount(r: Node2D) -> Array:
	var ui: CanvasLayer = null
	for c in r.get_children():
		if c is CanvasLayer and c.has_method("bind"):
			ui = c
	var out := []
	for script in [Pips, Radar]:
		var node := Control.new()
		node.set_script(script)
		ui._hud.add_child(node)
		node.bind(r)
		out.append(node)
	await process_frame
	return out

func _put(r: Node2D, slot: int, p: Vector2) -> void:
	r.player_pos[slot] = p
	r.player_prev_pos[slot] = p
	r.player_render_pos[slot] = p

## Let the camera follow, draw both nodes for real, and check nothing moved.
func _settle(r: Node2D, hud: Array) -> void:
	await process_frame
	var before: int = r._state_hash()
	hud[0].refresh()
	hud[1]._void_age = Radar.VOID_REFRESH
	hud[1].refresh()
	hud[0].queue_redraw()
	hud[1].queue_redraw()
	await process_frame
	await process_frame
	_check("the HUD leaves the state hash alone", r._state_hash(), before)

func _kinds(entries: Array) -> Array:
	return entries.map(func(e): return e["kind"])

func _count(entries: Array, kind: int) -> int:
	return _kinds(entries).count(kind)

func solo_loot_and_ops() -> void:
	var r := await _run()
	var hud := await _mount(r)
	var pips: Control = hud[0]
	var radar: Control = hud[1]
	var drawn := [0, 0]
	pips.draw.connect(func():
		if not pips.pips.is_empty(): drawn[0] += 1)
	radar.draw.connect(func(): drawn[1] += 1)
	_check("the HUD is viewport sized", pips.size, VP)
	_check("the radar keeps its compact size", radar.size, Radar.SIZE)
	for p in [Vector2(300, -170), Vector2(-4000, 900)]:
		_check("the copied projection matches run.to_iso at %s" % p, Pips.iso(p), r.to_iso(p))
	_put(r, 0, Vector2.ZERO)
	await _settle(r, hud)
	_check("an opening subnet has nothing to point at", pips.pips.size(), 0)

	var far := Vector2(2600, 300)
	var chest: int = r.caches.spawn_chest(far, 1)
	await _settle(r, hud)
	_check("an offscreen chest gets a pip", _kinds(pips.pips), [Pips.Kind.CHEST])
	_check("labelled with the player's distance", pips.pips[0]["dist_m"], int(far.length()))
	_check("the radar marks the chest", _count(radar.blips(), Pips.Kind.CHEST), 1)
	_check("the pips drew", drawn[0] > 0, true)
	_check("the radar drew", drawn[1] > 0, true)

	_put(r, 0, far + Vector2(60, 60))
	await _settle(r, hud)
	_check("a chest on screen needs no pip", pips.pips.size(), 0)
	_put(r, 0, Vector2.ZERO)
	r.caches.chest_alive[chest] = 0
	await _settle(r, hud)
	_check("a collected chest leaves", pips.pips.size(), 0)

	r.ops_pos = Vector2(-2400, 500)
	await _settle(r, hud)
	_check("an unplaced terminal is not pointed at", pips.pips.size(), 0)
	r.ops_state = 1
	await _settle(r, hud)
	_check("an available terminal is", _kinds(pips.pips), [Pips.Kind.OPS])
	_check("and sits on the radar", _count(radar.blips(), Pips.Kind.OPS), 1)
	r.ops_state = 2
	await _settle(r, hud)
	_check("a completed terminal is not", pips.pips.size(), 0)

	r._spawn_enemy_state(r.enemies.spawn(Vector2(0, 2200), Vector2.ZERO, 10.0, 16.0, r._courier_index),
		10.0, r.enemy_types[r._courier_index].behaviour)
	await _settle(r, hud)
	_check("a live courier gets a pip", _kinds(pips.pips), [Pips.Kind.COURIER])
	r.free()
	finished["solo_loot_and_ops"] = true

func coop_teammates() -> void:
	var r := await _run(3)
	var hud := await _mount(r)
	var pips: Control = hud[0]
	var radar: Control = hud[1]
	_put(r, 0, Vector2.ZERO)
	_put(r, 1, Vector2(2500, 0))
	_put(r, 2, Vector2(-2500, 0))
	r.slot_state[2] = r.SlotState.DEAD
	await _settle(r, hud)
	_check("both teammates get pips, never the local slot",
		_kinds(pips.pips), [Pips.Kind.PLAYER, Pips.Kind.PLAYER])
	_check("the live one wears its hue", pips.pips[0]["color"], r.slot_hue(1))
	_check("the live one is not downed", pips.pips[0]["downed"], false)
	_check("the dead one is downed", pips.pips[1]["downed"], true)
	for pip in pips.pips:
		for rect in Pips.keep_out(VP):
			_check("pip at %s stays out from under %s" % [pip["pos"], rect],
				rect.has_point(pip["pos"]), false)
	var players: Array = radar.blips().filter(func(b): return b["kind"] == Pips.Kind.PLAYER)
	_check("the radar shows all three", players.size(), 3)
	_check("the local one last, so on top", players[-1]["local"], true)
	_check("and only that one is local", players.filter(func(b): return b["local"]).size(), 1)
	_check("one is marked downed", players.filter(func(b): return b["downed"]).size(), 1)

	r.slot_state[1] = r.SlotState.ABSENT
	await _settle(r, hud)
	_check("an absent slot is not pointed at", pips.pips.size(), 1)

	r.slot_state[1] = r.SlotState.LIVE
	r.slot_state[0] = r.SlotState.DEAD
	await _settle(r, hud)
	_check("spectating a teammate, that teammate is not pointed at",
		pips.pips.filter(func(p): return not p["downed"]).size(), 0)
	r.free()
	finished["coop_teammates"] = true

func _boss(r: Node2D) -> void:
	r.director.elapsed = SpawnDirector.SUBNET_SECONDS
	r._step1_spawn(0)
	r._arriving.fill(0)

func sentinel_spires() -> void:
	var r := await _run()
	var hud := await _mount(r)
	var pips: Control = hud[0]
	var radar: Control = hud[1]
	_boss(r)
	_put(r, 0, r.terrain.arena().position + Vector2(300, 300))
	await _settle(r, hud)
	_check("the sentinel gets one pip", _count(pips.pips, Pips.Kind.BOSS), 1)
	_check("each uncaptured spire gets one", _count(pips.pips, Pips.Kind.SPIRE), 4)
	_check("the radar shows the boss", _count(radar.blips(), Pips.Kind.BOSS), 1)
	_check("and four spires", _count(radar.blips(), Pips.Kind.SPIRE), 4)
	r._spire_captured[0] = 1
	await _settle(r, hud)
	_check("a captured spire loses its pip", _count(pips.pips, Pips.Kind.SPIRE), 3)
	_check("but stays on the radar, marked",
		radar.blips().filter(func(b): return b["captured"]).size(), 1)
	r.free()
	finished["sentinel_spires"] = true

func the_worm_is_one_pip() -> void:
	var r := await _run()
	var hud := await _mount(r)
	r._advance_subnet()
	_boss(r)
	_check("the worm has several segments", r.enemies.count > 1, true)
	_put(r, 0, r.terrain.arena().position + Vector2(100, 100))
	for i in r.enemies.count:
		r.enemies.pos[i] = Vector2(2000, 1000)
	await _settle(r, hud)
	_check("and exactly one boss pip", _count(hud[0].pips, Pips.Kind.BOSS), 1)
	r.free()
	finished["the_worm_is_one_pip"] = true

func the_cap_keeps_priority() -> void:
	var r := await _run(2)
	var hud := await _mount(r)
	var pips: Control = hud[0]
	_boss(r)
	var home: Vector2 = r.terrain.arena().position + Vector2(300, 300)
	_put(r, 0, home)
	_put(r, 1, home + Vector2(3000, 0))
	for i in ArenaCaches.MAX_CHESTS:
		r.caches.spawn_chest(home + Vector2(4000 - i * 200, 2000), 1)
	await _settle(r, hud)
	_check("never more than eight", pips.pips.size(), Pips.MAX_PIPS)
	var kinds := _kinds(pips.pips)
	var sorted := kinds.duplicate()
	sorted.sort()
	_check("in priority order", kinds, sorted)
	_check("boss and spires survive the cap", kinds.slice(0, 5),
		[Pips.Kind.BOSS, Pips.Kind.SPIRE, Pips.Kind.SPIRE, Pips.Kind.SPIRE, Pips.Kind.SPIRE])
	var chests: Array = pips.pips.filter(func(p): return p["kind"] == Pips.Kind.CHEST)
	_check("the nearest chests win", chests[0]["dist_m"] <= chests[-1]["dist_m"], true)
	r.free()
	finished["the_cap_keeps_priority"] = true

func collapse_lights_the_teleporter() -> void:
	var r := await _run()
	var hud := await _mount(r)
	var pips: Control = hud[0]
	var radar: Control = hud[1]
	var pad: Vector2 = r.terrain.teleporter_pos()
	_put(r, 0, pad + (r.terrain.arena().get_center() - pad).normalized() * 2200.0)
	await _settle(r, hud)
	_check("a dead pad is not pointed at", _count(pips.pips, Pips.Kind.TELEPORTER), 0)
	_check("but is on the radar", _count(radar.blips(), Pips.Kind.TELEPORTER), 1)
	_check("nothing is voided yet", radar.void_segments.size(), 0)

	r.phase = r.Phase.CLEARED
	r.terrain.open_gate()
	r.terrain.build_distance_field()
	r.collapse_left = r._collapse_seconds()
	r._step2d_collapse(r._collapse_seconds() * 0.5)
	await _settle(r, hud)
	_check("the open pad leads the pips", pips.pips[0]["kind"], Pips.Kind.TELEPORTER)
	_check("the radar shows the collapse front", radar.void_segments.size() >= 2, true)
	var widget := Rect2(Vector2.ZERO, Radar.SIZE).grow(0.01)
	var inside := true
	for p in radar.void_segments:
		inside = inside and widget.has_point(p)
	_check("inside the widget", inside, true)
	r.free()
	finished["collapse_lights_the_teleporter"] = true

func the_radar_caches_walls() -> void:
	var r := await _run()
	var hud := await _mount(r)
	var radar: Control = hud[1]
	await _settle(r, hud)
	_check("walls are cached", radar.wall_segments.size() >= 2, true)
	_check("as segment pairs", radar.wall_segments.size() % 2, 0)
	var widget := Rect2(Vector2.ZERO, Radar.SIZE).grow(0.01)
	var inside := true
	for p in radar.wall_segments:
		inside = inside and widget.has_point(p)
	for line in radar.outlines:
		for p in line:
			inside = inside and widget.has_point(p)
	_check("walls and outline fit the widget", inside, true)
	var built: int = radar.rebuilds
	await _settle(r, hud)
	_check("an unchanged terrain is not rebuilt", radar.rebuilds, built)

	r.terrain.unlock_room()
	await _settle(r, hud)
	_check("opening the side room rebuilds", radar.rebuilds, built + 1)
	_check("and outlines it too", radar.outlines.size(), 2)

	var old: PackedVector2Array = radar.wall_segments.duplicate()
	r._advance_subnet()
	await _settle(r, hud)
	_check("a new subnet rebuilds", radar.rebuilds, built + 2)
	_check("with different walls", radar.wall_segments != old, true)
	r.free()
	finished["the_radar_caches_walls"] = true

func the_radar_toggles() -> void:
	var r := await _run()
	var hud := await _mount(r)
	var radar: Control = hud[1]
	_check("on by default", radar.visible, true)
	radar.set_enabled(false)
	_check("off hides it", radar.visible, false)
	radar.set_enabled(true)
	_check("and back", radar.visible, true)
	# Written straight into the loaded save: the key is only added to
	# SaveGame's defaults by the preferences work.
	SaveGame.prefs()["show_radar"] = 0.0
	radar.bind(r)
	_check("a saved 0 binds it off", radar.visible, false)
	SaveGame.prefs()["show_radar"] = "nonsense"
	radar.bind(r)
	_check("junk reads as the default", radar.visible, true)
	r.free()
	finished["the_radar_toggles"] = true
