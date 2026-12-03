extends SceneTree

## The run HUD, which had NO test coverage at all before this suite.
##
## `grep -rn '_hud|get_node("Top")' tests/` returned nothing, so ui.gd's
## get_node("Status") / ("Centre") / ("Tally") / ("Build") — direct indexes with
## no .get — could be renamed or removed with no suite noticing. This is the
## only guard on those names.

var failures := 0
var finished := {}

const CASES := ["the_blocks_exist_and_populate", "integrity_warns_proportionally",
	"the_summary_reports_a_finished_run", "the_summary_survives_a_short_build",
	"the_teammate_strip_names_everyone_else", "the_net_panel_is_session_only",
	"the_stall_is_attributed", "settings_from_pause_cover_the_viewport",
	"abandon_from_the_pause_menu_ends_a_solo_run",
	"the_version_tag_lights_up_when_an_update_is_pending",
	"full_build_and_recovery_fit_the_viewport",
	"fusion_compiled_shows_brief_alert_banner",
	"chest_and_theatre_alerts_display_and_restore_permanent_banner",
	"objective_shows_mode_tags_and_live_courier_direction",
	"end_screen_renders_exploit_dps_breakdown_and_fits_viewport"]

func _initialize() -> void:
	print("ROOTKIT — hud\n")
	SaveGame.use_test_paths()
	SaveGame.use_fresh_state()
	await the_blocks_exist_and_populate()
	await integrity_warns_proportionally()
	await the_summary_reports_a_finished_run()
	await the_summary_survives_a_short_build()
	await the_teammate_strip_names_everyone_else()
	await the_net_panel_is_session_only()
	await the_stall_is_attributed()
	await settings_from_pause_cover_the_viewport()
	await abandon_from_the_pause_menu_ends_a_solo_run()
	await the_version_tag_lights_up_when_an_update_is_pending()
	await full_build_and_recovery_fit_the_viewport()
	await fusion_compiled_shows_brief_alert_banner()
	await chest_and_theatre_alerts_display_and_restore_permanent_banner()
	await objective_shows_mode_tags_and_live_courier_direction()
	await end_screen_renders_exploit_dps_breakdown_and_fits_viewport()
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

func _ui(r: Node2D) -> CanvasLayer:
	for c in r.get_children():
		if c is CanvasLayer and c.has_method("bind"):
			return c
	return null

func _fresh_run() -> Node2D:
	SaveGame.use_fresh_state()
	var r: Node2D = load("res://scenes/run.tscn").instantiate()
	root.add_child(r)
	await process_frame
	r.input_override = Vector2.ZERO
	return r

## The node names ui.gd indexes without a fallback. A rename here is a crash in
## _refresh, which the runner sees only as a SCRIPT ERROR with no explanation.
func the_blocks_exist_and_populate() -> void:
	var r := await _fresh_run()
	var ui := _ui(r)
	ui._refresh()
	for n in ["Status", "Skill", "Centre", "Tally", "Build", "Version", "Fps"]:
		var node = ui._hud.get_node_or_null(n)
		_check("the %s block exists" % n, node != null, true)
		if node != null:
			_check("  and it has text", String(node.text).length() > 0, true)

	var status: String = ui._hud.get_node("Status").text
	_check("status carries integrity", status.contains("integrity"), true)
	_check("status carries the level", status.contains("lvl"), true)
	var skill: String = ui._hud.get_node("Skill").text
	_check("skill readout starts ready", skill.contains("READY"), true)
	_check("integrity has a large dedicated readout",
		String(ui._hud.get_node("HealthValue").text).contains("/"), true)
	_check("health and XP gauges have a backing canvas", ui._chrome != null, true)
	var centre: String = ui._hud.get_node("Centre").text
	_check("centre carries the subnet", centre.contains("subnet"), true)
	var tally: String = ui._hud.get_node("Tally").text
	_check("tally carries kills", tally.contains("kills"), true)
	_check("tally carries salvage", tally.contains("salvage"), true)
	# Each value lives in exactly one block now — that is the whole point.
	_check("salvage is not also in status", status.contains("salvage"), false)
	r.free()
	await process_frame
	finished["the_blocks_exist_and_populate"] = true

## Proportional, not a fixed threshold: a fixed 30 fires at 16.7% on a 180 bar.
func integrity_warns_proportionally() -> void:
	var r := await _fresh_run()
	var ui := _ui(r)
	ui._refresh()
	var status: Label = ui._hud.get_node("Status")
	_check("a healthy player reads normal",
		status.get_theme_color("font_color"), ui.FG)
	r.player_health[r.local_slot] = r._eff_integrity(r.local_slot) * 0.2
	ui._refresh()
	_check("a hurt player reads as warning",
		status.get_theme_color("font_color"), ui.WARN)
	r.free()
	await process_frame
	finished["integrity_warns_proportionally"] = true

func the_summary_reports_a_finished_run() -> void:
	var r := await _fresh_run()
	var ui := _ui(r)
	r.kills[r.local_slot] = 42
	r.flips[r.local_slot] = 7
	ui._on_end(false, 0)
	var t: String = ui._end.get_node("Text").text
	_check("the end screen is up", ui._end.visible, true)
	_check("the summary reports kills", t.contains("42"), true)
	_check("the summary reports flips", t.contains("7"), true)
	_check("the summary names the outcome",
		t.contains("PROCESS TERMINATED"), true)
	_check("the summary lists the build", t.contains("final build"), true)
	_check("and names an exploit", t.contains("exploit_01"), true)
	r.free()
	await process_frame
	finished["the_summary_reports_a_finished_run"] = true

## A run can end holding fewer than three exploits. Indexing three
## unconditionally is how a summary crashes the screen it summarises.
func the_summary_survives_a_short_build() -> void:
	var r := await _fresh_run()
	var ui := _ui(r)
	r.loadouts[r.local_slot].exploits.clear()
	r._recompile()
	ui._on_end(true, 500)
	var t: String = ui._end.get_node("Text").text
	_check("an empty build still renders", t.contains("final build"), true)
	_check("and says so", t.contains("(none)"), true)
	_check("a win still banks its salvage", t.contains("500"), true)
	r.free()
	await process_frame
	finished["the_summary_survives_a_short_build"] = true

func the_teammate_strip_names_everyone_else() -> void:
	var h := MultiplayerHarness.new()
	await h.setup(self, 3, 0, 20260830)
	var r: Node2D = h.runs[0]
	var ui := _ui(r)
	ui._refresh()
	var tally: String = ui._hud.get_node("Tally").text
	_check("teammates are named", tally.contains("p1") and tally.contains("p2"), true)
	_check("the local slot is not in its own strip", tally.contains("p0"), false)
	r._die(1)
	r._park(2)
	ui._refresh()
	tally = ui._hud.get_node("Tally").text
	_check("a dead teammate reads down, a parked one away",
		tally.contains("down") and tally.contains("away"), true)
	r._return(2, r.lockstep.executed - 1)
	r._die(0)
	r._refresh_view()
	ui._refresh()
	tally = ui._hud.get_node("Tally").text
	_check("a dead local slot reads whom it spectates", tally.contains("spectating p2"), true)
	h.teardown()
	await process_frame
	finished["the_teammate_strip_names_everyone_else"] = true

## The network diagnostics panel exists, is hidden for solo, shows by default
## in a session (no transport in the harness: the panel says so), and F1
## toggles it through the same method the key path calls.
func the_net_panel_is_session_only() -> void:
	var r := await _fresh_run()
	var ui := _ui(r)
	ui._refresh()
	_check("solo keeps the net panel hidden", ui._net_panel.visible, false)
	ui._toggle_netinfo()
	_check("the toggle flips hidden to shown", ui._net_panel.visible, true)
	ui._toggle_netinfo()
	r.free()
	await process_frame
	var h := MultiplayerHarness.new()
	await h.setup(self, 2, 0, 20260830)
	var r2: Node2D = h.runs[0]
	var ui2 := _ui(r2)
	ui2._refresh()
	# The harness carries no transport, so the panel stays hidden — the real
	# lobby always attaches one before the run enters the tree.
	_check("a session with no transport keeps the panel hidden",
		ui2._net_panel.visible, false)
	ui2._toggle_netinfo()
	_check("the toggle still reveals it", ui2._net_panel.visible, true)
	ui2._refresh()
	_check("and the body names the wire", ui2._net_text.text.contains("NET"), true)
	ui2._toggle_netinfo()
	_check("F1 hides it again", ui2._net_panel.visible, false)
	h.teardown()
	await process_frame
	finished["the_net_panel_is_session_only"] = true

## The fault the net panel exists to explain: a peer's records withheld (the
## harness's wire after its controller drops), and the diagnostics must name
## that slot — the persistent one-or-two-frame stall never reaches
## STALL_NOTICE, so the cumulative per-slot attribution is the only signal.
func the_stall_is_attributed() -> void:
	var h := MultiplayerHarness.new()
	await h.setup(self, 2, 2, 20260830)
	h.withheld[1] = [0, 1000000]
	var r: Node2D = h.runs[0]
	for i in 90:
		h.step(func(_t): return [Vector2.ZERO, Vector2.ZERO])
	_check("the host stalled", r._stalled_total > 0, true)
	_check("and attributed it to the withheld slot",
		int(r._stall_slots.get(1, 0)) > 0, true)
	var miss: PackedInt32Array = r.missing_slots()
	_check("the stall names slot one", miss.has(1), true)
	_check("and never the local slot", miss.has(0), false)
	h.teardown()
	await process_frame
	finished["the_stall_is_attributed"] = true

## The settings panel anchored itself from _ready with set_anchors_preset,
## which under a CanvasLayer leaves the Control 0x0 for good: its scrim covered
## nothing and the pause menu drew straight through the settings screen.
func settings_from_pause_cover_the_viewport() -> void:
	var r := await _fresh_run()
	var ui := _ui(r)
	ui._toggle_pause()
	ui._settings.open()
	for i in 4:
		await process_frame
	var vw: float = ProjectSettings.get_setting("display/window/size/viewport_width")
	var vh: float = ProjectSettings.get_setting("display/window/size/viewport_height")
	_check("settings opens over the pause menu", ui._settings.visible, true)
	_check("and its rect spans the viewport",
		ui._settings.get_global_rect().size, Vector2(vw, vh))
	var scrim: Control = ui._settings.get_child(0)
	_check("and so does its scrim", scrim.get_global_rect().size, Vector2(vw, vh))
	ui._settings.close()
	_check("closing it leaves the pause menu up", ui._pause_panel.visible, true)
	r.free()
	await process_frame
	finished["settings_from_pause_cover_the_viewport"] = true

## The pause menu's abandon button called run._die() with no slot after the
## slots refactor gave _die one — a runtime error the button swallowed, so
## pressing it did nothing at all.
func abandon_from_the_pause_menu_ends_a_solo_run() -> void:
	var r := await _fresh_run()
	var ui := _ui(r)
	ui._toggle_pause()
	_check("the run is paused", r.user_paused, true)
	ui._abandon()
	await process_frame
	_check("abandon unpauses", r.user_paused, false)
	_check("and hides the pause menu", ui._pause_panel.visible, false)
	_check("and the local slot is dead", r.slot_state[r.local_slot], r.SlotState.DEAD)
	_check("and the solo session has ended", r._session.ended, true)
	_check("and the summary is up", ui._end.visible, true)
	r.free()
	await process_frame
	finished["abandon_from_the_pause_menu_ends_a_solo_run"] = true

## The in-game version label: always visible (unlike the menu, no modal can
## ever show mid-run), with the same [update available] tag the menu's
## dismissed modal leaves behind. pending_update is polled from the Updater
## autoload each _refresh when one exists; this SceneTree-based suite has
## none, so the driver sets it directly — the same idiom as input_override.
func the_version_tag_lights_up_when_an_update_is_pending() -> void:
	var r := await _fresh_run()
	var ui := _ui(r)
	ui._refresh()
	var version: String = ui._hud.get_node("Version").text
	_check("the version label names the running build",
		version.begins_with("v"), true)
	_check("and carries no tag while up to date",
		version.contains("[update available]"), false)
	ui.pending_update = true
	ui._refresh()
	version = ui._hud.get_node("Version").text
	_check("a pending update lights the tag",
		version.contains("[update available]"), true)
	r.free()
	await process_frame
	finished["the_version_tag_lights_up_when_an_update_is_pending"] = true

## Full builds used to draw their last rows below the screen. Check actual
## Control rectangles at two sizes, including a wrapped recovery notice.
func full_build_and_recovery_fit_the_viewport() -> void:
	var r := await _fresh_run()
	r.set_physics_process(false)
	var ui := _ui(r)
	var table := ModuleTable.by_id()
	var lo: Loadout = r.loadouts[r.local_slot]
	lo.exploits.clear()
	for id in [&"packet", &"chain", &"beam", &"spike", &"broadcast"]:
		var ex := Exploit.new()
		ex.place(table[id])
		ex.place(table[&"interval"])
		lo.exploits.append(ex)
	r._recompile()
	r._session.reconnecting = true
	r.phase = r.Phase.CLEARED
	r.collapse_left = 18.2
	ui._refresh()
	_check("collapse promotes the escape countdown to the main clock",
		ui._hud.get_node("Clock").text, "00:19")
	var original_size := root.size
	for dimensions in [Vector2i(1280, 720), Vector2i(1920, 1080)]:
		root.size = dimensions
		for frame in 4:
			await process_frame
		ui._refresh()
		var viewport: Rect2 = ui._hud.get_global_rect()
		var right := -1.0
		for panel in ui._build_dock.get_children():
			var rect: Rect2 = panel.get_global_rect()
			_check("a full weapon slot remains inside the viewport", viewport.encloses(rect), true)
			_check("neighboring slots do not overlap", rect.position.x > right, true)
			_check("slots retain readable width", rect.size.x >= 200.0, true)
			right = rect.end.x
		var tally: Label = ui._hud.get_node("Tally")
		_check("reconnect notice survives wrapping", tally.text.contains("reconnecting"), true)
		_check("resource panel contains all notice lines",
			ui._chrome.tally_height >= tally.get_minimum_size().y + 20.0, true)
		_check("net diagnostics start below the resource panel",
			ui._net_panel.offset_top > 16.0 + ui._chrome.tally_height, true)
		_check("damage tint stays behind the HUD backing",
			ui._vignette.get_index() < ui._chrome.get_index(), true)
	root.size = original_size
	r.free()
	await process_frame
	finished["full_build_and_recovery_fit_the_viewport"] = true

func fusion_compiled_shows_brief_alert_banner() -> void:
	var r := await _fresh_run()
	r.set_physics_process(false)
	var ui := _ui(r)
	r.emit_signal("fusion_compiled", "frag_packet()")
	var alert: Label = ui._hud.get_node("Alert")
	_check("fusion_compiled sets Alert banner text",
		alert.text, "FUSION COMPILED: frag_packet()")
	_check("fusion_compiled lights HUD chrome alert", ui._chrome.alert, true)
	ui._process(ui.FUSION_ALERT_SECONDS + 0.1)
	_check("fusion alert clears after its display window", alert.text, "")
	r.free()
	await process_frame
	finished["fusion_compiled_shows_brief_alert_banner"] = true

func chest_and_theatre_alerts_display_and_restore_permanent_banner() -> void:
	var r := await _fresh_run()
	r.set_physics_process(false)
	var ui := _ui(r)
	var alert: Label = ui._hud.get_node("Alert")

	r.emit_signal("chest_opened", "LOOT CHEST // packet() R2 (+100 SALVAGE)")
	_check("chest_opened sets Alert banner text",
		alert.text, "LOOT CHEST // packet() R2 (+100 SALVAGE)")
	_check("chest_opened lights HUD chrome alert", ui._chrome.alert, true)
	ui._process(ui.FUSION_ALERT_SECONDS + 0.1)
	_check("chest alert clears after its display window", alert.text, "")

	r.phase = r.Phase.CLEARED
	ui._refresh()
	_check("collapse banner is active before theatre alert",
		alert.text.contains("COLLAPSE"), true)
	r.emit_signal("theatre_alert", "DATA COURIER DETECTED")
	_check("theatre_alert shows wave set-piece text",
		alert.text, "DATA COURIER DETECTED")
	ui._process(ui.FUSION_ALERT_SECONDS + 0.1)
	_check("permanent collapse banner returns after theatre alert expires",
		alert.text.contains("COLLAPSE"), true)

	r.emit_signal("theatre_alert", "CLOSING RING DETECTED")
	_check("theatre_alert displays closing ring notice",
		alert.text, "CLOSING RING DETECTED")
	r.free()
	await process_frame
	finished["chest_and_theatre_alerts_display_and_restore_permanent_banner"] = true

func objective_shows_mode_tags_and_live_courier_direction() -> void:
	var r := await _fresh_run()
	r.set_physics_process(false)
	var ui := _ui(r)
	var obj: Label = ui._hud.get_node("ObjectivePanel/Objective")

	ui._refresh()
	_check("default objective omits SEC tag", obj.text.contains("SEC "), false)
	_check("default objective omits TURBO tag", obj.text.contains("TURBO"), false)
	_check("default objective omits COURIER line", obj.text.contains("COURIER"), false)

	r.security_level = 3
	r.turbo_mode = true
	ui._refresh()
	_check("objective displays SEC level tag", obj.text.contains("SEC 3"), true)
	_check("objective displays TURBO tag", obj.text.contains("TURBO"), true)

	var cpos: Vector2 = r.player_pos[r.local_slot] + Vector2(300.0, -300.0)
	var ct = r.enemy_types[r._courier_index]
	var ci: int = r.enemies.spawn(cpos, Vector2.ZERO, ct.integrity, 16.0, r._courier_index)
	r._spawn_enemy_state(ci, ct.integrity, ct.behaviour)
	ui._refresh()
	var want_dist: int = int(r.player_pos[r.local_slot].distance_to(cpos))
	_check("objective shows live courier bearing and distance",
		obj.text.contains("COURIER E %dm" % want_dist), true)

	r.enemies.state[ci] = Population.DEAD
	ui._refresh()
	_check("courier line clears once courier is gone",
		obj.text.contains("COURIER"), false)
	r.free()
	await process_frame
	finished["objective_shows_mode_tags_and_live_courier_direction"] = true

func end_screen_renders_exploit_dps_breakdown_and_fits_viewport() -> void:
	var r := await _fresh_run()
	r.set_physics_process(false)
	var ui := _ui(r)
	var table := ModuleTable.by_id()
	var ls: int = r.local_slot
	var lo: Loadout = r.loadouts[ls]
	lo.exploits.clear()
	var ids := [&"packet", &"chain", &"beam", &"spike", &"broadcast"]
	for i in ids.size():
		var ex := Exploit.new()
		ex.place(table[ids[i]])
		if i == 0:
			ex.vector.rank = 2
		ex.place(table[&"interval"])
		lo.exploits.append(ex)
	r._recompile()
	r.security_level = 4
	r.turbo_mode = true
	r.director.elapsed = 100.0
	var dmgs := [1000.0, 500.0, 250.0, 100.0, 0.0]
	var ks := [25, 10, 5, 2, 0]
	var fls := [0, 4, 2, 1, 0]
	for i in ids.size():
		var gid: int = r._gid(ls, i)
		r._exploit_dmg[gid] = dmgs[i]
		r._exploit_kills[gid] = ks[i]
		r._exploit_flips[gid] = fls[i]

	ui._on_end(true, 900)
	var etext: Label = ui._end.get_node("Text")
	var t: String = etext.text
	_check("end screen shows SEC badge", t.contains("SEC 4"), true)
	_check("end screen shows TURBO badge", t.contains("TURBO"), true)
	_check("end screen renders breakdown header", t.contains("exploit breakdown"), true)
	_check("breakdown lists top weapon name and rank", t.contains("packet() R2"), true)
	_check("breakdown scales full bar for top damage row", t.contains("██████████"), true)
	_check("breakdown scales half bar for 50% damage row", t.contains("█████░░░░░"), true)
	_check("breakdown renders empty bar for zero damage row", t.contains("░░░░░░░░░░"), true)
	_check("breakdown shows damage and DPS for top row",
		t.contains("1000") and t.contains("10.0/s"), true)
	_check("breakdown shows kills and flips columns",
		t.contains("25K") and t.contains("4F"), true)

	var original_size := root.size
	root.size = Vector2i(1280, 720)
	for frame in 4:
		await process_frame
	var viewport: Rect2 = ui._end.get_global_rect()
	var text_rect: Rect2 = etext.get_global_rect()
	_check("end summary with 5 rows fits inside 1280x720",
		viewport.encloses(text_rect), true)
	var btn_count := 0
	for child in ui._end.get_children():
		if child is Button:
			btn_count += 1
			var brect: Rect2 = child.get_global_rect()
			_check("end button fits inside 1280x720", viewport.encloses(brect), true)
			_check("end table stays clear above button", text_rect.end.y < brect.position.y, true)
	_check("end screen exposes action button", btn_count > 0, true)
	root.size = original_size
	r.free()
	await process_frame
	finished["end_screen_renders_exploit_dps_breakdown_and_fits_viewport"] = true
