extends SceneTree

## Deterministic live-gameplay clip & screenshot recorder for ROOTKIT's .site/
## manifest, README GIFs, and 120 BPM darksynth trailer.
##
## Run windowed on Screen 1 (built-in display) with Godot Movie Maker for exact
## 60 FPS lock + frame-synced 48 kHz SFX audio:
##
##   godot --screen 1 --windowed --disable-vsync --fixed-fps 60 \
##     --write-movie .tmp/trailer-work/<clip>/audio.avi \
##     -s res://tools/rec_trailer_clips.gd -- --clip=<name>
##
## Clips: cover | combat | compile | bench | boss_s2 | boss_s3 | collapse | coop

const WORK := "res://.tmp/trailer-work"
const SITE := "res://.site"
const SEED := 20260830
const FPS := 60

const NAMES := ["alpha", "bravo", "cipher", "delta"]

## Visually rich 5-row loadouts tuned so multiple vectors (packet splits,
## chain lightning, sweeping beams, broadcast rings, spikes) light up the screen.
const HERO_BUILD := [
	[[&"packet", 4], [&"interval", 4], [&"fork_bomb", 3]],
	[[&"chain", 4], [&"on_hit", 3], [&"corrupt", 3]],
	[[&"beam", 4], [&"interval", 3], [&"buffer_overflow", 3]],
	[[&"broadcast", 4], [&"on_kill", 3], [&"tarpit", 3]],
	[[&"spike", 3], [&"on_hit", 2], [&"bitmask", 2]],
]

const COMPILE_BUILD := [
	[[&"packet", 3], [&"interval", 3], [&"fork_bomb", 2]],
	[[&"bounce", 3], [&"on_hit", 3]],
	[[&"chain", 3], [&"on_kill", 2], [&"corrupt", 2]],
	[[&"beam", 3], [&"interval", 2]],
	[[&"broadcast", 2]],
]

const MATE_BUILDS := [
	[[[&"chain", 4], [&"on_kill", 3], [&"corrupt", 3]], [[&"packet", 3], [&"interval", 2]], [[&"broadcast", 3]]],
	[[[&"beam", 3], [&"interval", 3], [&"tarpit", 2]], [[&"spike", 3], [&"on_hit", 2]], [[&"bounce", 3]]],
	[[[&"packet", 4], [&"interval", 3], [&"fork_bomb", 2]], [[&"broadcast", 3], [&"on_kill", 2]], [[&"chain", 3]]],
]

var clip_name := "combat"
var target_w := 1920
var target_h := 1080
var warmup_frames := 40
var record_frames := 300
var frame_idx := 0
var rec_idx := 0
var recording := false
var ready_done := false
var run: Node2D
var ui: CanvasLayer
var driver: Node
var nav := CampaignNavigation.new()
var shot_saved := {}
var frames_dir := ""
var out_meta := {}
var pause_tail := -1

func _initialize() -> void:
	if DisplayServer.get_name() == "headless":
		printerr("rec_trailer_clips requires a window — run without --headless")
		quit(1)
		return
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--clip="):
			clip_name = arg.substr(7)
	# Keep recording window on the built-in display (screen 1) when dual-monitor.
	if DisplayServer.get_screen_count() > 1:
		DisplayServer.window_set_current_screen(1)

	SaveGame.use_test_paths()
	SaveGame.use_fresh_state()
	var st := SaveGame.load_state()
	(st["discovered_fusions"] as Array).append("frag_packet")
	(st["discovered_fusions"] as Array).append("bulkhead")
	# Unlock all modules/programs for rich trailer showcase.
	SaveGame.set_pref("volume_master", 1.0)
	SaveGame.set_pref("volume_sfx", 1.0)
	SaveGame.set_pref("volume_music", 0.0)
	SaveGame.set_pref("aim_mode", 1.0)
	SaveGame.set_pref("show_radar", 1.0)
	SaveGame.set_pref("crt_intensity", 0.25)
	SaveGame.set_pref("shake", 1.0)
	SaveGame.set_pref("damage_numbers", 1.0)
	SaveGame.set_pref("ally_fx_opacity", 0.58)

	DirAccess.make_dir_recursive_absolute(SITE + "/shots")
	DirAccess.make_dir_recursive_absolute(WORK + "/" + clip_name)
	frames_dir = WORK + "/" + clip_name + "/frames"
	DirAccess.make_dir_recursive_absolute(frames_dir)

	match clip_name:
		"cover":
			target_w = 1600
			target_h = 1200
			warmup_frames = 115
			record_frames = 35
			_start_solo_run(SEED, false)
		"combat":
			warmup_frames = 90
			record_frames = 600 # 10.0s
			_start_solo_run(SEED, false)
		"compile":
			warmup_frames = 70
			record_frames = 540 # 9.0s
			_start_solo_run(SEED + 3, false)
		"bench":
			warmup_frames = 240 # 4.0s warmup so rolling 5s DPS is already climbing smoothly
			record_frames = 300 # 5.0s
			_start_solo_run(SEED, true)
		"boss_s2":
			warmup_frames = 55
			record_frames = 480 # 8.0s
			_start_solo_run(SEED + 11, false)
		"boss_s3":
			warmup_frames = 55
			record_frames = 480 # 8.0s
			_start_solo_run(SEED + 23, false)
		"collapse":
			warmup_frames = 25
			record_frames = 420 # 7.0s
			_start_solo_run(SEED + 7, false)
		"coop":
			warmup_frames = 75
			record_frames = 360 # 6.0s
			_start_coop_run(SEED + 19)
		_:
			printerr("rec_trailer_clips: unknown clip '%s'" % clip_name)
			quit(1)
			return

func _start_solo_run(seed_val: int, sandbox: bool) -> void:
	var desc := NetworkSession.validate_descriptor(NetworkSession.solo_descriptor(
		{"slot": 0, "name": "", "program": "operator",
			"counters": SaveGame.session_counters()}, seed_val))
	if sandbox:
		desc["sandbox"] = true
	run = load("res://scenes/run.tscn").instantiate()
	run.configure_session(NetworkSession.create(desc, 0, NetworkSession.Role.SOLO))
	root.add_child(run)

func _start_coop_run(seed_val: int) -> void:
	var rows := []
	for s in SessionRules.MAX_PLAYERS:
		rows.append({"slot": s, "name": NAMES[s],
			"program": ProgramTable.IDS[s % ProgramTable.IDS.size()],
			"counters": SaveGame.session_counters()})
	var desc := NetworkSession.validate_descriptor({
		"protocol": SessionRules.PROTOCOL, "session_id": 1, "seed": seed_val,
		"delay": 0, "choice_timeout": 0, "roster": rows})
	run = load("res://scenes/run.tscn").instantiate()
	run.configure_session(NetworkSession.create(desc, 0, NetworkSession.Role.HOST))
	root.add_child(run)

func _find_ui() -> bool:
	if run == null or run.terrain == null:
		return false
	if ui == null:
		for child in run.get_children():
			if child is CanvasLayer and child.has_method("bind"):
				ui = child
				break
	return ui != null

func _process(_dt: float) -> bool:
	if not _find_ui():
		return false
	if not ready_done:
		ready_done = true
		_setup_clip()
		return false

	# Drive AI/scripted choreography every 60 Hz frame.
	_drive_tick()

	frame_idx += 1
	if frame_idx == warmup_frames:
		recording = true
		out_meta["rec_start_frame"] = frame_idx

	if recording:
		if pause_tail >= 0:
			pause_tail += 1
			if pause_tail == 6:
				var pimg := _grab_resized()
				if pimg != null:
					pimg.save_png(SITE + "/shots/pause-inspector.png")
					print("Saved ", SITE + "/shots/pause-inspector.png")
				_write_meta()
				print("rec_trailer_clips: finished '%s' (%d frames, start=%d)" % [clip_name, rec_idx, warmup_frames])
				run.queue_free()
				quit(0)
				return true
			return false
		if clip_name != "cover":
			_capture_frame(rec_idx)
		_maybe_save_static(rec_idx)
		rec_idx += 1
		if rec_idx >= record_frames:
			if clip_name == "compile":
				Input.action_release("peek")
				if not ui._pause_panel.visible:
					ui._toggle_pause()
				ui._refresh()
				pause_tail = 0
				return false
			_write_meta()
			if not run.alive:
				printerr("rec_trailer_clips: FAIL player died during '%s'" % clip_name)
				run.queue_free()
				quit(1)
				return true
			print("rec_trailer_clips: finished '%s' (%d frames, start=%d)" % [clip_name, rec_idx, warmup_frames])
			run.queue_free()
			quit(0)
			return true
	return false

func _write_meta() -> void:
	out_meta["clip"] = clip_name
	out_meta["fps"] = FPS
	out_meta["frames"] = rec_idx
	out_meta["warmup_frames"] = warmup_frames
	out_meta["width"] = target_w
	out_meta["height"] = target_h
	var f := FileAccess.open(WORK + "/" + clip_name + "/meta.json", FileAccess.WRITE)
	if f != null:
		f.store_string(JSON.stringify(out_meta, "  "))
		f.close()

# ------------------------------------------------------------------ setup ---

func _equip(slot: int, build: Array) -> void:
	var table := ModuleTable.by_id()
	var lo: Loadout = run.loadouts[slot]
	lo.exploits.clear()
	for row in build.size():
		for pair in build[row]:
			var m: Module = table[pair[0]]
			lo.place_at(m, row, Exploit.slot_index_of(m.slot), pair[1])
	run._recompile(slot)

func _open(at: Vector2) -> Vector2:
	return run.terrain.nearest_open(at.clamp(
		run.terrain.arena().position + Vector2(96, 96),
		run.terrain.arena().end - Vector2(96, 96)))

func _place(slot: int, at: Vector2) -> void:
	run.player_pos[slot] = at
	run.player_prev_pos[slot] = at
	run.player_render_pos[slot] = at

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
	return _open(best + Vector2(-120.0, 40.0))

func _type_with(behaviour: int) -> int:
	for t in run.enemy_types.size():
		if run.enemy_types[t].behaviour == behaviour and not run._is_miniboss(t) \
				and not run.enemy_types[t].id in EnemyTable.BOSS_IDS:
			return t
	return 0

func _spawn_swarm_ring(center: Vector2, count: int, r_min: float, r_max: float) -> void:
	var chaser := _type_with(EnemyTable.Behaviour.CHASE)
	var ranged := _type_with(EnemyTable.Behaviour.RANGED)
	var charger := _type_with(EnemyTable.Behaviour.CHARGER)
	var hp_mult: float = run._hp_mult()
	for k in count:
		var ang := float(k) * 2.3999632 + float(run.subnet) * 0.7
		var frac := float(k) / maxf(float(count - 1), 1.0)
		var rad := lerpf(r_min, r_max, frac)
		var at := _open(center + DetMath.unit(ang) * rad)
		if at.distance_to(center) < 130.0:
			continue
		var etype := chaser
		if k % 9 == 0:
			etype = ranged
		elif k % 13 == 0:
			etype = charger
		var hp: float = run.enemy_types[etype].integrity * hp_mult * 1.35
		var idx: int = run.enemies.spawn(at, Vector2.ZERO, hp, run.ENEMY_RADIUS, etype)
		if idx >= 0:
			run._spawn_enemy_state(idx, hp)
			run._enemy_target[idx] = 0

func _setup_clip() -> void:
	ui.tips_enabled = false
	# Hide the wall-clock FPS counter during Movie Maker slow-motion capture
	# (otherwise --fixed-fps 60 shows "8 fps" in red even though playback is 60 fps).
	if ui.get("_lbl_fps") != null:
		ui._lbl_fps.visible = false
	run.level = 16
	run.salvage = 1480
	run.xp = 64
	run.xp_needed = 120
	run.kills[0] = 418
	run.flips[0] = 28

	match clip_name:
		"cover", "combat":
			_equip(0, HERO_BUILD)
			run.director.elapsed = 145.0
			var p := _viewpoint()
			_place(0, p)
			run.ops_state = 1
			run.ops_pos = _open(p + Vector2(850.0, -720.0))
			run.ops_start = run.ops_pos
			run.ops_end = run.ops_pos
			run.ops_progress = 6.0
			run.caches.chest_pos[0] = _open(p + Vector2(220.0, -240.0))
			run.caches.chest_subnet[0] = 1
			run.caches.chest_alive[0] = 1
			run.caches.chest_count = 1
			_spawn_swarm_ring(p, 85, 190.0, 560.0)
			run.player_shield[0] = 28.0
			if clip_name == "cover":
				run.level = 14
				run.director.elapsed = 128.0

		"compile":
			_equip(0, COMPILE_BUILD)
			run.director.elapsed = 132.0
			var p := _viewpoint()
			_place(0, p)
			_spawn_swarm_ring(p, 72, 200.0, 540.0)
			# Seed realistic DPS counters so Quick-Peek & Pause Inspector look live.
			run.kills[0] = 612
			run.flips[0] = 34
			for e in run.loadouts[0].exploits.size():
				var gid: int = run._gid(0, e)
				run._exploit_dmg[gid] = float(52000 / (e + 1))
				run._exploit_kills[gid] = 220 / (e + 1)
				run._exploit_flips[gid] = 14 / (e + 1)

		"bench":
			var rows := [
				[0, &"packet", 4], [0, &"interval", 4], [0, &"fork_bomb", 3],
				[1, &"chain", 4], [1, &"on_hit", 3], [1, &"corrupt", 3],
				[2, &"beam", 4], [2, &"interval", 3],
				[3, &"broadcast", 3], [3, &"tarpit", 2],
				[4, &"mirror", 3],
			]
			for r in rows:
				run._sandbox.set_slot_module(run, 0, r[0], r[1], r[2])
			ui._drawer._spawn_dummies(true)
			run.input_override = Vector2.ZERO
			ui._refresh()

		"boss_s2":
			run._advance_subnet() # -> Subnet 2 (indigo/violet, Worm.exe)
			_equip(0, HERO_BUILD)
			run.level = 22
			run.salvage = 2840
			run.director.elapsed = SpawnDirector.SUBNET_SECONDS
			run._step1_spawn(0.0)
			run._arriving.fill(0)
			run._refresh_live_cache()
			var p := _viewpoint()
			_place(0, p)
			# Position Worm.exe head near player so it slithers dramatically across screen.
			if run.enemies.count > 0:
				var boss_at := _open(p + Vector2(280.0, -140.0))
				for i in run.enemies.count:
					if run._worm_seg[i] >= 0:
						run.enemies.pos[i] = _open(boss_at + Vector2(float(run._worm_seg[i]) * 26.0, float(run._worm_seg[i]) * -10.0))
						run.enemies.integrity[i] = maxf(run.enemies.integrity[i], 4000.0)
			_spawn_swarm_ring(p, 55, 220.0, 560.0)

		"boss_s3":
			run._advance_subnet() # -> Subnet 2
			run._advance_subnet() # -> Subnet 3 (obsidian/crimson, Root Cause)
			_equip(0, HERO_BUILD)
			run.level = 29
			run.salvage = 4620
			run.director.elapsed = SpawnDirector.SUBNET_SECONDS
			run._step1_spawn(0.0)
			run._arriving.fill(0)
			run._refresh_live_cache()
			var p := _viewpoint()
			_place(0, p)
			if run.enemies.count > 0:
				var boss_at := _open(p + Vector2(260.0, -90.0))
				run.enemies.pos[0] = boss_at
				# Set HP to ~45% so Root Cause enters its telegraphed barrage + directional charge phase!
				run.enemies.integrity[0] = run._spawn_hp[0] * 0.45
			_spawn_swarm_ring(p, 60, 220.0, 560.0)

		"collapse":
			run._advance_subnet() # Subnet 2 indigo arena makes the red collapse glow POP!
			_equip(0, HERO_BUILD)
			run.level = 24
			run.salvage = 3190
			var ground: Terrain = run.terrain
			ground.open_gate()
			ground.build_distance_field()
			run.phase = run.Phase.CLEARED
			run.collapse_left = run._collapse_seconds() * 0.72
			ground.collapse_to(int(ground.max_dist * 0.76))
			ground.collapse_to(int(ground.max_dist * 0.72))
			# Pick a safe open start on a real path to the teleporter, ~450 units ahead
			# of the void frontier so crumbling tiles chase the player without catching them.
			var tele: Vector2 = ground.teleporter_pos()
			var start: Vector2 = ground.arena().get_center()
			var best_score := -INF
			for c in ground.just_voided:
				var wp := ground.origin + Vector2(float(c % ground.w), float(c / ground.w)) * Terrain.CELL
				var to_t := (tele - wp).normalized()
				var cand := _open(wp + to_t * 420.0)
				if ground.is_void(cand) or ground.is_solid(cand):
					continue
				# Check clearance around candidate so void doesn't swallow it on tick 1
				var near_void := false
				for off in [Vector2(128, 0), Vector2(-128, 0), Vector2(0, 128), Vector2(0, -128)]:
					if ground.is_void(cand + off):
						near_void = true
						break
				if near_void:
					continue
				var dist := cand.distance_to(tele)
				if dist > 1100.0 and dist < 2800.0:
					var path := CampaignNavigation.path(ground, cand, tele)
					if not path.is_empty() and dist > best_score:
						best_score = dist
						start = cand
			_place(0, start)
			# Give player a modest speed bump so they outrun the collapse dramatically
			run._sheet[0][&"clock_speed"] = float(run._sheet[0].get(&"clock_speed", 220.0)) + 85.0
			_spawn_swarm_ring(start, 45, 220.0, 560.0)
			# Pre-populate falling void tiles along the frontier for immediate visual drama
			for k in ground.just_voided.size():
				if run._falling.size() >= run.MAX_FALLING:
					break
				var c: int = ground.just_voided[k]
				var wp := ground.origin + Vector2(float(c % ground.w), float(c / ground.w)) * Terrain.CELL
				if wp.distance_to(start) < 950.0:
					run._falling.append([wp, 0.06 + fmod(float(k) * 0.071, 0.55)])
			run._camera.zoom = Vector2(run.ZOOM_WIDE, run.ZOOM_WIDE)

		"coop":
			_equip(0, HERO_BUILD)
			for s in range(1, SessionRules.MAX_PLAYERS):
				_equip(s, MATE_BUILDS[s - 1])
			run.director.elapsed = 160.0
			var p := _viewpoint()
			_place(0, p)
			_place(1, _open(p + Vector2(-170.0, 75.0)))
			_place(2, _open(p + Vector2(180.0, 95.0)))
			_place(3, _open(p + Vector2(-40.0, -165.0)))
			for s in SessionRules.MAX_PLAYERS:
				run.player_shield[s] = 24.0
			_spawn_swarm_ring(p, 110, 200.0, 620.0)

	ui._refresh()

# ------------------------------------------------------------- live drive ---

func _kite_dir(slot: int, anchor: Vector2, orbit_bias: float = 0.35) -> Vector2:
	var pos: Vector2 = run.player_pos[slot]
	var flee := Vector2.ZERO
	var n := 0
	for i in run.enemies.count:
		if run.enemies.state[i] != Population.ALIVE:
			continue
		var d: Vector2 = pos - (run.enemies.pos[i] as Vector2)
		var dl: float = d.length()
		if dl < 210.0 and dl > 0.01:
			flee += (d / dl) * (210.0 - dl)
			n += 1
	var dir := flee.normalized() if n > 0 else Vector2.ZERO
	# Gentle circular orbit around anchor so the camera glides smoothly across the arena.
	var rel := pos - anchor
	var tangent := Vector2(-rel.y, rel.x).normalized() if rel.length() > 20.0 else Vector2.RIGHT
	dir = (dir * 1.15 + tangent * orbit_bias).normalized()
	if rel.length() > 620.0:
		dir = (dir + (-rel.normalized()) * 1.4).normalized()
	return _around_walls(pos, dir)

func _around_walls(pos: Vector2, dir: Vector2) -> Vector2:
	if dir.length_squared() < 0.0001:
		return dir
	var ahead := Terrain.CELL * 2.2
	if not run.terrain.is_solid(pos + dir * ahead) and not run.terrain.is_void(pos + dir * ahead):
		return dir
	var left := Vector2(-dir.y, dir.x)
	if not run.terrain.is_solid(pos + left * ahead) and not run.terrain.is_void(pos + left * ahead):
		return left
	var right := -left
	if not run.terrain.is_solid(pos + right * ahead) and not run.terrain.is_void(pos + right * ahead):
		return right
	return -dir

func _keep_alive() -> void:
	for s in SessionRules.MAX_PLAYERS:
		if run.slot_state[s] == run.SlotState.LIVE:
			var cap: float = run._eff_integrity(s)
			if run.player_health[s] < cap * 0.42:
				run.player_health[s] = cap * 0.65
	# Keep XP bar looking natural without triggering random level-up offers mid-take.
	if run.xp >= run.xp_needed - 8:
		run.xp = int(run.xp_needed * 0.72)

func _keep_swarm_topped(min_count: int) -> void:
	if run.enemies.count < min_count:
		_spawn_swarm_ring(run.player_pos[0], min_count - run.enemies.count + 12, 340.0, 620.0)

func _drive_tick() -> void:
	_keep_alive()
	var centre: Vector2 = run.terrain.arena().get_center()

	match clip_name:
		"cover", "combat":
			run.input_override = _kite_dir(0, centre, 0.45)
			run.skill_override = (frame_idx == warmup_frames + 150 or frame_idx == warmup_frames + 420)
			if frame_idx % 45 == 0:
				_keep_swarm_topped(78)

		"compile":
			var rel := frame_idx - warmup_frames
			if rel < 105:
				# 0.0s - 1.75s: live combat
				run.input_override = _kite_dir(0, centre, 0.4)
				if frame_idx % 40 == 0:
					_keep_swarm_topped(65)
			elif rel == 105:
				# Open Draft with 3 rarity cards + fusion completion badge + MicroTip
				ui.tips_enabled = true
				run._offer_cards(0)
				var table := ModuleTable.by_id()
				var open: Dictionary = run.offers.open[0]
				if not open.is_empty():
					open["contents"] = PackedInt32Array([
						run._encode_card(table[&"harden"]),
						run._encode_card(table[&"keylog"]),
						run._encode_card(table[&"overclock"]),
					])
					open["rarities"] = PackedInt32Array([
						OfferManager.Rarity.RARE,
						OfferManager.Rarity.STANDARD,
						OfferManager.Rarity.EPIC,
					])
					run._emit_local_offer()
			elif rel == 235:
				# Pick card 0 (harden -> row 1, completes bulkhead recipe) and resume combat!
				var harden: Module = ModuleTable.by_id()[&"harden"]
				var targets: Array = (run.loadouts[0] as Loadout).legal_targets(harden)
				var chosen = targets[0] if not targets.is_empty() else null
				for t in targets:
					if t.exploit == 1:
						chosen = t
						break
				if chosen != null:
					run.choose_card(harden, chosen)
				ui.tips_enabled = false
			elif rel > 235 and rel < 345:
				# Live combat post-upgrade
				run.input_override = _kite_dir(0, centre, 0.45)
				run.skill_override = (rel == 260)
				if frame_idx % 40 == 0:
					_keep_swarm_topped(72)
			elif rel == 345:
				# Activate Quick-Peek translucent HUD overlay while combat keeps running!
				Input.action_press("peek")
			elif rel > 345 and rel < 525:
				run.input_override = _kite_dir(0, centre, 0.4)
				if frame_idx % 40 == 0:
					_keep_swarm_topped(72)
			elif rel == 525:
				Input.action_release("peek")
				# Also capture a clean Pause Inspector static shot after recording finishes
				# by switching to pause on the final frame (not saved into video clip? Wait:
				# we'll keep video clean by NOT pausing during rec_idx < 540, and instead
				# save pause-inspector via a dedicated 5-frame tail? Even cleaner: save it
				# on rel == 539? No, pause on frame 539 would put 1 paused frame in clip!
				# We'll save pause-inspector right after record_frames cleanly via extra tail!).
				pass

		"bench":
			# Orbit gently around the dummies while weapons shred them
			var t := float(frame_idx) * 0.025
			run.input_override = Vector2(cos(t), sin(t)) * 0.35
			if frame_idx == warmup_frames + 140:
				run.skill_override = true
			else:
				run.skill_override = false

		"boss_s2", "boss_s3":
			var anchor: Vector2 = (run.enemies.pos[0] as Vector2) if run.enemies.count > 0 else centre
			run.input_override = _kite_dir(0, anchor, 0.55)
			run.skill_override = (frame_idx == warmup_frames + 180)
			# Keep boss alive through the whole take so it stays dramatic on screen!
			if run.enemies.count > 0 and run.enemies.integrity[0] < run._spawn_hp[0] * 0.25:
				run.enemies.integrity[0] = run._spawn_hp[0] * 0.45
			if frame_idx % 50 == 0:
				_keep_swarm_topped(50)

		"collapse":
			var tele: Vector2 = run.terrain.teleporter_pos()
			var p0: Vector2 = run.player_pos[0]
			var dir: Vector2 = nav.toward(run.terrain, p0, tele)
			if dir.length_squared() < 0.01:
				dir = (tele - p0).normalized()
			# Stop right outside the teleporter pad so we don't trigger a route vote mid-clip.
			if p0.distance_to(tele) < 180.0:
				dir = Vector2(-dir.y, dir.x)
			run.input_override = _around_walls(p0, dir)
			run.skill_override = (frame_idx == warmup_frames + 90 or frame_idx == warmup_frames + 270)
			if frame_idx % 45 == 0:
				_keep_swarm_topped(35)

		"coop":
			var leader: Vector2 = run.player_pos[0]
			var lead_dir := _kite_dir(0, centre, 0.42)
			run.input_override = lead_dir
			run.skill_override = (frame_idx == warmup_frames + 140)
			# Feed live movement + aim for AI teammates (slots 1..3) into Lockstep!
			var t_cur: int = run.lockstep.executed
			var offsets := [Vector2(-150.0, 70.0), Vector2(160.0, 80.0), Vector2(-30.0, -145.0)]
			for s in range(1, SessionRules.MAX_PLAYERS):
				var goal: Vector2 = leader + offsets[s - 1]
				var to_goal: Vector2 = goal - run.player_pos[s]
				var move_s := _kite_dir(s, goal, 0.25)
				if to_goal.length() > 240.0:
					move_s = _around_walls(run.player_pos[s], to_goal.normalized())
				var aim_s := _nearest_enemy_dir(run.player_pos[s])
				var flags_s := Lockstep.FLAG_SKILL if (frame_idx == warmup_frames + 80 + s * 60) else 0
				run.lockstep.submit(s, t_cur, move_s, -1, -1, -1, aim_s, flags_s)
				run.lockstep.submit(s, t_cur + 1, move_s, -1, -1, -1, aim_s, flags_s)
			if frame_idx % 40 == 0:
				_keep_swarm_topped(95)

func _nearest_enemy_dir(from: Vector2) -> Vector2:
	var best := 600.0 * 600.0
	var out := Vector2.RIGHT
	for i in run.enemies.count:
		if run.enemies.state[i] != Population.ALIVE:
			continue
		var d: Vector2 = (run.enemies.pos[i] as Vector2) - from
		var d2: float = d.length_squared()
		if d2 < best and d2 > 1.0:
			best = d2
			out = d.normalized()
	return out

# ---------------------------------------------------------- image capture ---

func _grab_resized(exact_resize: bool = true) -> Image:
	var tex := root.get_texture()
	if tex == null:
		return null
	var img := tex.get_image()
	if img == null:
		return null
	if exact_resize and (img.get_width() != target_w or img.get_height() != target_h):
		img.resize(target_w, target_h, Image.INTERPOLATE_LANCZOS)
	return img

func _capture_frame(idx: int) -> void:
	# Skip CPU resize when already 1920x1080 (from --resolution 960x540 on 2x Retina);
	# fast high-quality JPG (0.96) is ~30x faster than CPU Lanczos + PNG zlib.
	var img := _grab_resized(false)
	if img == null:
		return
	img.save_jpg("%s/f_%04d.jpg" % [frames_dir, idx], 0.96)

func _maybe_save_static(idx: int) -> void:
	match clip_name:
		"cover":
			# Save when impacts + projectiles are actively lighting up the screen.
			if not shot_saved.has("cover") and (idx >= 24 or (idx >= 6 and run.projectiles.count >= 8 and run.feel.impacts.size() >= 6)):
				var img := _grab_resized()
				if img != null:
					img.save_png(SITE + "/cover.png")
					print("Saved ", SITE + "/cover.png (idx=%d, proj=%d, impacts=%d)" % [idx, run.projectiles.count, run.feel.impacts.size()])
					shot_saved["cover"] = true
		"combat":
			if idx == 180 and not shot_saved.has("s1"):
				var img := _grab_resized()
				if img != null:
					img.save_png(SITE + "/shots/subnet-1-combat.png")
					print("Saved ", SITE + "/shots/subnet-1-combat.png")
					shot_saved["s1"] = true
		"compile":
			if idx == 145 and not shot_saved.has("draft"):
				var img := _grab_resized()
				if img != null:
					img.save_png(SITE + "/shots/draft-and-fusion.png")
					print("Saved ", SITE + "/shots/draft-and-fusion.png")
					shot_saved["draft"] = true
		"bench":
			if idx == 150 and not shot_saved.has("bench"):
				var img := _grab_resized()
				if img != null:
					img.save_png(SITE + "/shots/test-bench.png")
					print("Saved ", SITE + "/shots/test-bench.png")
					shot_saved["bench"] = true
		"boss_s2":
			if idx == 160 and not shot_saved.has("s2"):
				var img := _grab_resized()
				if img != null:
					img.save_png(SITE + "/shots/subnet-2-boss.png")
					print("Saved ", SITE + "/shots/subnet-2-boss.png")
					shot_saved["s2"] = true
		"boss_s3":
			if idx == 180 and not shot_saved.has("s3"):
				var img := _grab_resized()
				if img != null:
					img.save_png(SITE + "/shots/subnet-3-combat.png")
					print("Saved ", SITE + "/shots/subnet-3-combat.png")
					shot_saved["s3"] = true
