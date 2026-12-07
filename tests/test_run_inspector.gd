extends SceneTree

## The fusion radar (RecipeTable.radar_entries) and the RunInspector panel.
##
## EXPECTED_CHECKS and CASES both guard the same GDScript trap: a runtime error
## aborts only the function it happens in, so an aborted case would otherwise
## print PASS.

const EXPECTED_CHECKS := 118

var failures := 0
var checks := 0
var finished := {}
var T := ModuleTable.by_id()

const CASES := ["radar_started_and_empty", "radar_ready", "radar_two_of_three",
	"radar_all_held_but_not_ready", "radar_masks_the_undiscovered",
	"radar_drops_the_already_fused", "radar_is_sorted_and_pure",
	"hints_name_what_is_left", "solo_pause_panel", "solo_effects_and_route",
	"coop_party_column", "peek_is_input_transparent", "refresh_follows_visibility",
	"unbound_and_freed_runs_are_safe", "worst_case_fits_the_viewport",
	"the_mount_fits_the_real_pause_screen"]

func _initialize() -> void:
	print("ROOTKIT — run inspector\n")
	SaveGame.use_test_paths()
	SaveGame.use_fresh_state()
	await process_frame
	radar_started_and_empty()
	radar_ready()
	radar_two_of_three()
	radar_all_held_but_not_ready()
	radar_masks_the_undiscovered()
	radar_drops_the_already_fused()
	radar_is_sorted_and_pure()
	hints_name_what_is_left()
	await solo_pause_panel()
	await solo_effects_and_route()
	await coop_party_column()
	await peek_is_input_transparent()
	await refresh_follows_visibility()
	await unbound_and_freed_runs_are_safe()
	await worst_case_fits_the_viewport()
	await the_mount_fits_the_real_pause_screen()
	print("")
	for c in CASES:
		if not finished.has(c):
			print("  FAIL  case '%s' never finished — it aborted part way" % c)
			failures += 1
	if checks != EXPECTED_CHECKS:
		print("  FAIL — ran %d checks, expected %d" % [checks, EXPECTED_CHECKS])
		failures += 1
	if failures == 0: print("  PASS — all cases")
	else: print("  FAIL — %d assertion(s)" % failures)
	quit(1 if failures > 0 else 0)

func _check(label: String, got, want) -> void:
	checks += 1
	if got == want:
		print("  ok    %s" % label)
	else:
		print("  FAIL  %s — got %s, want %s" % [label, got, want])
		failures += 1

# ------------------------------------------------------------------ fixtures ---

## Rows as [vector, trigger, payload] ids, &"" for an empty slot, every filled
## slot at `rank`.
func _board(rows: Array, rank: int = 1) -> Loadout:
	var lo := Loadout.new()
	for i in rows.size():
		for sl in Exploit.SLOT_COUNT:
			if rows[i][sl] != &"":
				lo.place_at(T[rows[i][sl]], i, sl, rank)
	return lo

func _entry(entries: Array, fused_id: StringName) -> Dictionary:
	for e in entries:
		if e["recipe"].fused.id == fused_id:
			return e
	return {}

func _ids(lo: Loadout) -> Array:
	var out := []
	for ex in lo.exploits:
		for em in ex.equipped():
			out.append([em.module.id, em.rank])
	return out

func _profile(slot: int, name: String, program: String) -> Dictionary:
	return {"slot": slot, "name": name, "program": program,
		"counters": SaveGame.session_counters()}

## external_drive: the engine must not tick between awaits, or the state hash
## and the texts would move under the assertions.
func _run_of(rows: Array) -> Node2D:
	var raw := {"protocol": SessionRules.PROTOCOL, "session_id": 1,
		"seed": 20260830, "delay": 0, "choice_timeout": 0, "roster": rows}
	var desc := NetworkSession.validate_descriptor(raw)
	var r: Node2D = load("res://scenes/run.tscn").instantiate()
	var role := NetworkSession.Role.SOLO if rows.size() == 1 else NetworkSession.Role.HOST
	r.configure_session(NetworkSession.create(desc, 0, role))
	r.external_drive = true
	root.add_child(r)
	await process_frame
	return r

func _solo() -> Node2D:
	return await _run_of([_profile(0, "", "operator")])

func _party() -> Node2D:
	return await _run_of([_profile(0, "neo", "operator"), _profile(1, "trinity", "ghost"),
		_profile(2, "[b]tank", "bulwark"), _profile(3, "cipher", "virus")])

func _inspector(r: Node2D) -> RunInspector:
	var layer := CanvasLayer.new()
	root.add_child(layer)
	var panel := RunInspector.new()
	layer.add_child(panel)
	panel.bind(r)
	return panel

func _text(panel: RunInspector, column: String) -> String:
	return (panel.find_child(column, true, false) as RichTextLabel).get_parsed_text()

func _done(r: Node2D, panel: RunInspector, name: String) -> void:
	if panel != null:
		panel.get_parent().free()
	if r != null:
		r.free()
	await process_frame
	finished[name] = true

# --------------------------------------------------------------------- radar ---

func radar_started_and_empty() -> void:
	_check("an empty board has no entries", RecipeTable.radar_entries(Loadout.new(), []), [])
	_check("a null loadout has no entries", RecipeTable.radar_entries(null, []), [])
	var lo := _board([[&"packet", &"", &""]])
	var entries := RecipeTable.radar_entries(lo, [])
	var uses_packet := 0
	for r in RecipeTable.all():
		if r.vector_id == &"packet":
			uses_packet += 1
	_check("one entry per recipe using the held module", entries.size(), uses_packet)
	var e := _entry(entries, &"hollow_point")
	_check("1/3 is STARTED", e["status"], "STARTED")
	_check("owned_count", e["owned_count"], 1)
	_check("total_count", e["total_count"], 3)
	_check("no ready row", e["ready_row"], -1)
	_check("the missing pair is named", e["missing_names"],
		[T[&"on_kill"].display_name, T[&"race_condition"].display_name])
	finished["radar_started_and_empty"] = true

func radar_ready() -> void:
	var lo := _board([[&"packet", &"", &""], [&"broadcast", &"interval", &"overclock"]], 3)
	var entries := RecipeTable.radar_entries(lo, [])
	var e: Dictionary = entries[0]
	_check("READY sorts first", e["recipe"].fused.id, &"pulse_train")
	_check("status", e["status"], "READY")
	_check("ready_row is the matched row", e["ready_row"], 1)
	_check("3/3", e["owned_count"], 3)
	_check("nothing missing", e["missing_names"], [])
	# READY follows can_fuse, not just the ranks: a lone event row would strand
	# auto-fire, so the game would refuse it.
	var stranded := _board([[&"packet", &"on_kill", &"race_condition"]], 3)
	var s := _entry(RecipeTable.radar_entries(stranded, []), &"hollow_point")
	_check("a fusion the game refuses is not READY", s["status"], "CLOSE")
	_check("and has no ready row", s["ready_row"], -1)
	finished["radar_ready"] = true

func radar_two_of_three() -> void:
	var lo := _board([[&"broadcast", &"interval", &""]], 3)
	var e := _entry(RecipeTable.radar_entries(lo, []), &"pulse_train")
	_check("2/3 is CLOSE", e["status"], "CLOSE")
	_check("owned 2", e["owned_count"], 2)
	_check("the one missing module", e["missing_names"], [T[&"overclock"].display_name])
	finished["radar_two_of_three"] = true

func radar_all_held_but_not_ready() -> void:
	var low := _board([[&"broadcast", &"interval", &"overclock"]], 2)
	var e := _entry(RecipeTable.radar_entries(low, []), &"pulse_train")
	_check("under rank 3 is CLOSE", e["status"], "CLOSE")
	_check("under rank 3 is 3/3", e["owned_count"], 3)
	var split := _board([[&"broadcast", &"interval", &""], [&"packet", &"", &"overclock"]], 3)
	var s := _entry(RecipeTable.radar_entries(split, []), &"pulse_train")
	_check("split across rows is CLOSE", s["status"], "CLOSE")
	_check("split across rows is 3/3", s["owned_count"], 3)
	_check("split across rows has no ready row", s["ready_row"], -1)
	finished["radar_all_held_but_not_ready"] = true

func radar_masks_the_undiscovered() -> void:
	SaveGame.use_fresh_state()
	var lo := _board([[&"broadcast", &"interval", &""]])
	var locked := _entry(RecipeTable.radar_entries(lo, SaveGame.discovered_fusions()), &"pulse_train")
	_check("locked is flagged", locked["discovered"], false)
	_check("locked name is masked", locked["display_name"], "???")
	_check("record_fusion takes", SaveGame.record_fusion(&"pulse_train"), true)
	var known := _entry(RecipeTable.radar_entries(lo, SaveGame.discovered_fusions()), &"pulse_train")
	_check("discovered is flagged", known["discovered"], true)
	_check("discovered shows the name", known["display_name"], "pulse_train()")
	SaveGame.use_fresh_state()
	finished["radar_masks_the_undiscovered"] = true

func radar_drops_the_already_fused() -> void:
	var lo := _board([[&"packet", &"", &""], [&"broadcast", &"interval", &"overclock"]], 3)
	var recipe: RecipeTable.Recipe = RecipeTable.by_fused_id()[&"pulse_train"]
	lo.fuse(1, recipe.fused)
	_check("the fixture fused", lo.holds(&"pulse_train"), 1)
	var entries := RecipeTable.radar_entries(lo, ["pulse_train"])
	_check("the held fusion is gone", _entry(entries, &"pulse_train"), {})
	_check("its consumed ids count for nothing", _entry(entries, &"dragnet"), {})
	finished["radar_drops_the_already_fused"] = true

func radar_is_sorted_and_pure() -> void:
	var lo := _board([[&"broadcast", &"interval", &"overclock"], [&"packet", &"on_kill", &""],
		[&"chain", &"", &""]], 3)
	var before := _ids(lo)
	var entries := RecipeTable.radar_entries(lo, [])
	var order := {"READY": 0, "CLOSE": 1, "STARTED": 2}
	var table := RecipeTable.all()
	var keys := []
	for e in entries:
		keys.append([order[e["status"]], -int(e["owned_count"]), table.find(e["recipe"])])
	var sorted := keys.duplicate()
	sorted.sort()
	_check("status, then owned desc, then table order", keys, sorted)
	_check("all three bands are present",
		[keys[0][0], keys.any(func(k): return k[0] == 1), keys[-1][0]], [0, true, 2])
	_check("the loadout is untouched", _ids(lo), before)
	var again := RecipeTable.radar_entries(lo, [])
	_check("the same board gives the same list",
		again.map(func(e): return e["recipe"].fused.id),
		entries.map(func(e): return e["recipe"].fused.id))
	finished["radar_is_sorted_and_pure"] = true

func hints_name_what_is_left() -> void:
	var hint := func(rows: Array, rank: int) -> String:
		var lo := _board(rows, rank)
		return RunInspector.radar_hint(lo, _entry(RecipeTable.radar_entries(lo, []), &"pulse_train"))
	var ready: String = hint.call([[&"broadcast", &"interval", &"overclock"]], 3)
	_check("ready names the row", ready.begins_with("row 1"), true)
	var missing: String = hint.call([[&"broadcast", &"interval", &""]], 1)
	_check("missing is named", missing.contains("need " + T[&"overclock"].display_name), true)
	_check("and low ranks are reminded", missing.contains("rank 3:"), true)
	var low: String = hint.call([[&"broadcast", &"interval", &"overclock"]], 2)
	_check("3/3 low reminds rank 3", low.begins_with("rank 3:"), true)
	var split: String = hint.call([[&"broadcast", &"interval", &""], [&"packet", &"", &"overclock"]], 3)
	_check("split rows are said so", split.contains("one row"), true)
	var apart: String = hint.call([[&"broadcast", &"", &""], [&"packet", &"interval", &""]], 3)
	_check("2/3 on two rows names the missing module and the split",
		apart.contains("need ") and apart.contains("one row"), true)
	finished["hints_name_what_is_left"] = true

# --------------------------------------------------------------------- panel ---

func solo_pause_panel() -> void:
	SaveGame.use_fresh_state()
	var r := await _solo()
	r._exploit_dmg[r._gid(0, 0)] = 1234.0
	r._exploit_kills[r._gid(0, 0)] = 17
	r._exploit_flips[r._gid(0, 0)] = 3
	r.user_paused = true
	var hash_before: int = r._state_hash()
	var panel := _inspector(r)
	panel.set_peek_mode(false)
	panel.refresh()
	panel.refresh()
	await process_frame
	var build := _text(panel, "Build")
	_check("the exploit row is named", build.contains("packet() R1"), true)
	_check("with a share bar", build.contains("██████████ 100%"), true)
	_check("damage", build.contains("1234 dmg"), true)
	_check("kills and flips", build.contains("17 kills 3 flips"), true)
	for label in ["Integrity", "Armor", "Defense", "Move speed", "Pickup radius", "Crit", "XP mult", "Route"]:
		_check("stat %s is listed" % label, build.contains(label), true)
	_check("integrity is current / max", build.contains("%d / %d" % [
		int(r.player_health[0]), int(r._eff_integrity(0))]), true)
	_check("the entry route is named", build.contains("ENTRY NETWORK"), true)
	var radar := _text(panel, "Radar")
	_check("the radar lists started recipes", radar.contains("STARTED 1/3"), true)
	_check("undiscovered output is masked", radar.contains("??? (packet)"), true)
	_check("and never named", radar.contains("hollow_point"), false)
	_check("a long list is capped", radar.contains("more"), RecipeTable.radar_entries(
		r.loadouts[0], []).size() > RunInspector.MAX_RADAR_ROWS)
	var party := _text(panel, "Party")
	_check("solo shows the program", party.contains("OPERATOR"), true)
	_check("the skill", party.contains("OVERCLOCK") and party.contains("READY"), true)
	_check("the skill detail", party.contains(ProgramTable.SKILL_DETAILS[0]), true)
	_check("the passive detail", party.contains(ProgramTable.PASSIVE_DETAILS[0]), true)
	_check("and no party rows", party.contains("PARTY"), false)
	_check("user_paused is untouched", r.user_paused, true)
	_check("paused is untouched", r.paused, false)
	_check("the simulation state is untouched", r._state_hash(), hash_before)
	await _done(r, panel, "solo_pause_panel")

func solo_effects_and_route() -> void:
	var r := await _solo()
	r.security_level = 2
	r.turbo_mode = true
	r.route_active = 0
	r.player_shield[0] = 24.0
	r._skill_cd[0] = 3.0
	var panel := _inspector(r)
	panel.refresh()
	var build := _text(panel, "Build")
	_check("the active route is named", build.contains(RouteTable.NAMES[0]), true)
	_check("security and turbo tags", build.contains("SEC 2 / TURBO"), true)
	var party := _text(panel, "Party")
	_check("the cooldown is shown", party.contains("3.0s"), true)
	_check("the shield is an active effect", party.contains("shield 24"), true)
	_check("the route effect is listed", party.contains(RouteTable.NAMES[0]), true)
	_check("with its synergy count", party.contains("crowd-control"), true)
	# A fresh save has heap_spray, worm and on_flip locked: no card can bring
	# them, so recipes wanting them are not on the panel.
	r.loadouts[0] = _board([[&"chain", &"", &""]])
	r._recompile(0)
	panel.refresh()
	var radar := _text(panel, "Radar")
	_check("a reachable chain recipe is listed", radar.contains(T[&"botnet_expand"].display_name), true)
	_check("a locked constituent hides its recipe", radar.contains(T[&"heap_spray"].display_name), false)
	_check("while the helper still reports it",
		_entry(RecipeTable.radar_entries(r.loadouts[0], []), &"arp_storm").is_empty(), false)
	await _done(r, panel, "solo_effects_and_route")

func coop_party_column() -> void:
	var r := await _party()
	r.slot_state[1] = r.SlotState.DEAD
	r.slot_state[3] = r.SlotState.ABSENT
	r._exploit_dmg[r._gid(1, 0)] = 500.0
	r._exploit_kills[r._gid(1, 0)] = 41
	var hash_before: int = r._state_hash()
	var panel := _inspector(r)
	panel.refresh()
	var party := _text(panel, "Party")
	_check("the column is the party", party.contains("PARTY"), true)
	_check("the local slot is marked", party.contains("neo (you) / OPERATOR / LIVE"), true)
	_check("a dead teammate says so", party.contains("trinity / GHOST / DEAD"), true)
	_check("markup in a name stays literal", party.contains("[b]tank / BULWARK / LIVE"), true)
	_check("an absent slot is left out", party.contains("cipher"), false)
	_check("five rows per listed slot", party.count("\n 5 "), 3)
	_check("totals come from exploit_report", party.contains("41 kills"), true)
	var report: Array = r.exploit_report(1)
	_check("with live DPS", party.contains("%.1f dps" % float(report[0]["dps"])), true)
	panel.set_peek_mode(true)
	panel.refresh()
	_check("peek leaves paused alone", r.paused, false)
	_check("peek leaves user_paused alone", r.user_paused, false)
	_check("co-op refresh leaves state alone", r._state_hash(), hash_before)
	await _done(r, panel, "coop_party_column")

func _all_controls(node: Node, out: Array) -> Array:
	if node is Control:
		out.append(node)
	for c in node.get_children(true):
		_all_controls(c, out)
	return out

func peek_is_input_transparent() -> void:
	var r := await _solo()
	var panel := _inspector(r)
	panel.set_peek_mode(true)
	var grabs := []
	var focusable := []
	for c in _all_controls(panel, []):
		if c.is_visible_in_tree() and c.mouse_filter != Control.MOUSE_FILTER_IGNORE:
			grabs.append(c.get_class())
		# Hidden controls (RichTextLabel's unused scrollbar) cannot be focused.
		if c.is_visible_in_tree() and c.focus_mode != Control.FOCUS_NONE:
			focusable.append(c.get_class())
	_check("nothing visible takes the mouse in peek", grabs, [])
	_check("nothing takes focus", focusable, [])
	var peek_box: StyleBoxFlat = panel.get_theme_stylebox("panel")
	_check("peek is translucent", peek_box.bg_color.a < 0.9, true)
	panel.set_peek_mode(false)
	var pause_box: StyleBoxFlat = panel.get_theme_stylebox("panel")
	_check("pause is opaque", pause_box.bg_color.a, 1.0)
	_check("pause stops the mouse at the panel", panel.mouse_filter, Control.MOUSE_FILTER_STOP)
	await _done(r, panel, "peek_is_input_transparent")

func refresh_follows_visibility() -> void:
	var r := await _solo()
	var panel := _inspector(r)
	panel.visible = false
	panel.refresh()
	r.security_level = 3
	panel._process(1.0)
	_check("a hidden panel does not refresh itself", _text(panel, "Build").contains("SEC 3"), false)
	panel.visible = true
	_check("showing it refreshes at once", _text(panel, "Build").contains("SEC 3"), true)
	r.security_level = 4
	panel._process(0.01)
	_check("refresh is throttled", _text(panel, "Build").contains("SEC 4"), false)
	panel._process(RunInspector.REFRESH_SECONDS)
	_check("and then catches up", _text(panel, "Build").contains("SEC 4"), true)
	await _done(r, panel, "refresh_follows_visibility")

func unbound_and_freed_runs_are_safe() -> void:
	var panel := RunInspector.new()
	root.add_child(panel)
	panel.set_peek_mode(true)
	panel.refresh()
	_check("unbound renders nothing", _text(panel, "Build"), "")
	var r := await _solo()
	panel.bind(r)
	r.free()
	await process_frame
	panel.refresh()
	panel._process(1.0)
	_check("a freed run is survived", is_instance_valid(panel), true)
	panel.free()
	finished["unbound_and_freed_runs_are_safe"] = true

## Five full rows of the longest names for all four slots, every recipe known.
func worst_case_fits_the_viewport() -> void:
	for recipe in RecipeTable.all():
		SaveGame.record_fusion(recipe.fused.id)
	var rows := [[&"broadcast", &"on_low_integrity", &"race_condition"],
		[&"packet", &"on_damage_taken", &"buffer_overflow"],
		[&"landmine", &"on_level_up", &"botnet_expand"],
		[&"chain", &"interval", &"overclock"], [&"beam", &"on_kill", &"fork_bomb"]]
	var long := "wwwwwwwwwwwwwwwwwwwwwwww"
	var party := await _run_of([_profile(0, long, "bulwark"), _profile(1, long, "bulwark"),
		_profile(2, long, "bulwark"), _profile(3, long, "bulwark")])
	var solo := await _solo()
	solo.route_active = 6
	solo.security_level = 5
	solo.turbo_mode = true
	solo.player_shield[0] = 99.0
	solo._zone_slow_player[0] = 1
	for r in [party, solo]:
		for s in SessionRules.MAX_PLAYERS:
			if r.loadouts[s] == null:
				continue
			r.loadouts[s] = _board(rows, 2)
			r._recompile(s)
			for e in 5:
				r._exploit_dmg[r._gid(s, e)] = 9.9e8
				r._exploit_kills[r._gid(s, e)] = 999999
				r._exploit_flips[r._gid(s, e)] = 999999
	for r in [party, solo]:
		var label := "co-op" if r == party else "solo"
		var panel := _inspector(r)
		panel.size = RunInspector.PANEL_SIZE
		panel.refresh()
		await process_frame
		await process_frame
		var min_size := panel.get_combined_minimum_size()
		_check("%s minimum size fits 1280x720" % label,
			min_size.x <= 1280.0 and min_size.y <= 720.0, true)
		_check("%s panel stays at PANEL_SIZE" % label, panel.size, RunInspector.PANEL_SIZE)
		for column in ["Build", "Radar", "Party"]:
			var rt: RichTextLabel = panel.find_child(column, true, false)
			var fits: bool = rt.get_content_height() <= rt.size.y
			if not fits:
				print("        %s %s content %d > %d" % [label, column, rt.get_content_height(), rt.size.y])
			_check("%s %s column is not clipped" % [label, column], fits, true)
			# The radar's prose may wrap; the tables must keep one line a row.
			if column == "Build" or (column == "Party" and r == party):
				_check("%s %s rows do not wrap" % [label, column],
					rt.get_line_count(), rt.get_paragraph_count())
		panel.get_parent().free()
	party.free()
	solo.free()
	await process_frame
	SaveGame.use_fresh_state()
	finished["worst_case_fits_the_viewport"] = true

## The mounting ui.gd is meant to use, against the real pause screen: inside the
## viewport, clear of the pause buttons, filled on show with no refresh() call.
func the_mount_fits_the_real_pause_screen() -> void:
	var r := await _solo()
	var ui: CanvasLayer
	for c in r.get_children():
		if c is CanvasLayer and c.has_method("bind"):
			ui = c
	var panel := RunInspector.new()
	panel.position = Vector2(340, 40)
	panel.size = RunInspector.PANEL_SIZE
	ui._pause_panel.add_child(panel)
	panel.bind(r)
	_check("nothing is drawn before the pause", _text(panel, "Build"), "")
	ui._toggle_pause()
	await process_frame
	_check("pausing fills it", _text(panel, "Build").contains("YOUR BUILD"), true)
	var box := panel.get_global_rect()
	_check("inside 1280x720", Rect2(0, 0, 1280, 720).encloses(box), true)
	var buttons: Array = ui._pause_panel.find_children("*", "Button", true, false)
	_check("the pause screen has buttons to avoid", buttons.size() >= 3, true)
	_check("and none is covered",
		buttons.any(func(b): return box.intersects(b.get_global_rect())), false)
	ui._toggle_pause()
	_check("resuming hides it", panel.is_visible_in_tree(), false)
	_check("and the run is unpaused", r.user_paused, false)
	r.free()
	await process_frame
	finished["the_mount_fits_the_real_pause_screen"] = true
