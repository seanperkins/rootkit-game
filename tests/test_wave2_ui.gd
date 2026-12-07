extends SceneTree

## The Wave-2 wiring: the HUD modules, the inspectors, the micro-tips, device
## prompts and the Test Bench drawer, all mounted in a real run's ui.gd.
##
## Each module has its own suite. This one covers only what mounting can break.

var failures := 0
var finished := {}
const DT := 1.0 / 60.0

const CASES := ["the_new_actions_are_bound", "the_tactical_hud_is_mounted",
	"prompts_follow_the_device", "a_trigger_pull_is_one_press",
	"inspector_in_pause_and_quick_peek", "closing_settings_reaches_the_run",
	"confirm_over_a_menu_does_not_spectate", "each_tip_fires_once",
	"headless_and_bench_spend_no_tips", "the_bench_drawer",
	"chunks_wear_the_subnet"]

func _initialize() -> void:
	SaveGame.use_test_paths()
	print("ROOTKIT — wave 2 ui\n")
	the_new_actions_are_bound()
	await the_tactical_hud_is_mounted()
	await prompts_follow_the_device()
	await a_trigger_pull_is_one_press()
	await inspector_in_pause_and_quick_peek()
	await closing_settings_reaches_the_run()
	await confirm_over_a_menu_does_not_spectate()
	await each_tip_fires_once()
	await headless_and_bench_spend_no_tips()
	await the_bench_drawer()
	await chunks_wear_the_subnet()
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

func _run(sandbox: bool = false, players: int = 1) -> Node2D:
	SaveGame.use_fresh_state()
	InputPrompts.reset()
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
	r.configure_session(NetworkSession.create(desc, 0, NetworkSession.Role.SOLO))
	root.add_child(r)
	await process_frame
	r.input_override = Vector2.ZERO
	return r

func _done(r: Node2D, name: String) -> void:
	r.free()
	InputPrompts.reset()
	await process_frame
	finished[name] = true

func _ui(r: Node2D) -> CanvasLayer:
	for c in r.get_children():
		if c is CanvasLayer and c.has_method("bind"):
			return c
	return null

func _frames(n: int = 3) -> void:
	for i in n:
		await process_frame

func _key(ui: CanvasLayer, code: int) -> void:
	var e := InputEventKey.new()
	e.physical_keycode = code
	e.pressed = true
	ui._input(e)

func _pad(ui: CanvasLayer, button: int) -> void:
	var e := InputEventJoypadButton.new()
	e.button_index = button
	e.pressed = true
	ui._input(e)

func _axis(ui: CanvasLayer, axis: int, value: float) -> void:
	var e := InputEventJoypadMotion.new()
	e.axis = axis
	e.axis_value = value
	ui._input(e)

## Run the tick until a staged choice has been consumed.
func _settle(r: Node2D) -> void:
	for k in 4:
		r._physics_process(DT)
		if r._local_choice.x == -1:
			break

func the_new_actions_are_bound() -> void:
	for row in [["reroll", KEY_F, -1, JOY_AXIS_TRIGGER_LEFT],
			["banish", KEY_X, -1, JOY_AXIS_TRIGGER_RIGHT],
			["peek", KEY_TAB, JOY_BUTTON_BACK, -1],
			["radar", KEY_M, JOY_BUTTON_RIGHT_STICK, -1]]:
		var got_key := false
		var got_pad := false
		for e in InputMap.action_get_events(row[0]):
			if e is InputEventKey:
				got_key = got_key or e.physical_keycode == row[1]
			elif e is InputEventJoypadButton:
				got_pad = got_pad or e.button_index == row[2]
			elif e is InputEventJoypadMotion:
				got_pad = got_pad or (e.axis == row[3] and e.axis_value > 0.0)
		_check("'%s' has its key and its pad control" % row[0], [got_key, got_pad], [true, true])
	finished["the_new_actions_are_bound"] = true

func the_tactical_hud_is_mounted() -> void:
	var r: Node2D = await _run()
	var ui := _ui(r)
	_check("edge pips sit in the HUD, on this run",
		[ui._pips.get_parent() == ui._hud, ui._pips.run == r], [true, true])
	_check("so does the radar",
		[ui._radar.get_parent() == ui._hud, ui._radar.run == r], [true, true])
	_check("the radar starts on", ui._radar.enabled, true)
	_key(ui, KEY_M)
	_check("M turns it off", ui._radar.enabled, false)
	_check("and the pref follows", SaveGame.prefs()["show_radar"], 0.0)
	_pad(ui, JOY_BUTTON_RIGHT_STICK)
	_check("R3 turns it back on", ui._radar.enabled, true)
	_check("and the pref follows again", SaveGame.prefs()["show_radar"], 1.0)
	await _done(r, "the_tactical_hud_is_mounted")

func prompts_follow_the_device() -> void:
	var r: Node2D = await _run()
	var ui := _ui(r)
	var skill: Label = ui._hud.get_node("Skill")
	_check("keyboard skill hint", skill.text.begins_with("[SPACE/SHIFT] "), true)
	r._offer_cards(r.local_slot)
	var title: Label = ui._overlay.get_node("Title")
	_check("keyboard draft legend", ["[ENTER] place" in title.text,
		"[F] reroll" in title.text, "[R] recipes" in title.text], [true, true, true])
	_pad(ui, JOY_BUTTON_Y)
	_check("a pad rewrites the skill hint", skill.text.begins_with("[L1/R1] "), true)
	_check("and the open draft's legend",
		["[SOUTH] place" in title.text, "[L2] reroll" in title.text], [true, true])
	_check("and the pause button", ui._presume.text, " resume   [START]")
	var font := title.get_theme_font("font")
	var widest := 0.0
	for kind in InputPrompts.DeviceKind.size():
		InputPrompts.reset(kind)
		for screen in ["cards", "fusion", "route"]:
			ui._set_title(screen)
			widest = maxf(widest, title.position.x + font.get_string_size(title.text,
				HORIZONTAL_ALIGNMENT_LEFT, -1, title.get_theme_font_size("font_size")).x)
	_check("every legend fits the screen on every device", widest <= 1280.0, true)
	await _done(r, "prompts_follow_the_device")

func a_trigger_pull_is_one_press() -> void:
	var r: Node2D = await _run()
	var ui := _ui(r)
	r._offer_cards(r.local_slot)
	var before: int = r.offers.rerolls_left[0]
	for v in [0.55, 0.8, 1.0]:
		_axis(ui, JOY_AXIS_TRIGGER_LEFT, v)
		_settle(r)
	_check("one pull spends one reroll", r.offers.rerolls_left[0], before - 1)
	_axis(ui, JOY_AXIS_TRIGGER_LEFT, 0.0)
	_axis(ui, JOY_AXIS_TRIGGER_LEFT, 1.0)
	_settle(r)
	_check("released and pulled again spends another", r.offers.rerolls_left[0], before - 2)
	var banishes: int = r.offers.banishes_left[0]
	_check("the highlighted card can be banished", ui._banish_buttons[ui._col] != null, true)
	_key(ui, KEY_X)
	_settle(r)
	_check("X banishes it", r.offers.banishes_left[0], banishes - 1)
	await _done(r, "a_trigger_pull_is_one_press")

func inspector_in_pause_and_quick_peek() -> void:
	var r: Node2D = await _run()
	var ui := _ui(r)
	_check("the inspector lives in the pause panel",
		ui._inspector.get_parent() == ui._pause_panel, true)
	_check("the peek starts hidden", ui._peek.visible, false)
	Input.action_press("peek")
	ui._process(DT)
	_check("holding peek shows it", ui._peek.visible, true)
	_check("without pausing anything", [r.paused, r.user_paused], [false, false])
	Input.action_release("peek")
	ui._process(DT)
	_check("releasing hides it", ui._peek.visible, false)

	ui._toggle_pause()
	await _frames()
	_check("pause shows the inspector", ui._inspector.is_visible_in_tree(), true)
	_check("resume takes focus", root.gui_get_focus_owner() == ui._presume, true)
	var focusable := 0
	for c in ui._presume.get_parent().get_children():
		if c is Button and c.focus_mode == Control.FOCUS_ALL:
			focusable += 1
	_check("all three pause buttons take focus", focusable, 3)
	var stop: Rect2 = ui._presume.get_parent().get_global_rect()
	_check("the inspector clears the buttons",
		ui._inspector.get_global_rect().intersects(stop), false)
	_check("and stays on screen", Rect2(0, 0, 1280, 720).encloses(
		ui._inspector.get_global_rect()), true)
	Input.action_press("peek")
	ui._process(DT)
	_check("no peek over the pause screen", ui._peek.visible, false)
	Input.action_release("peek")
	await _done(r, "inspector_in_pause_and_quick_peek")

func closing_settings_reaches_the_run() -> void:
	var r: Node2D = await _run()
	var ui := _ui(r)
	ui._toggle_pause()
	ui._settings.open()
	SaveGame.set_pref("flash_intensity", 0.25)
	SaveGame.set_pref("show_radar", 0.0)
	ui._settings.close()
	_check("the comfort prefs reach the live run", is_equal_approx(r._flash_pref, 0.25), true)
	_check("and the radar", ui._radar.enabled, false)
	_check("focus returns to the settings button",
		root.gui_get_focus_owner() == ui._psettings, true)
	await _done(r, "closing_settings_reaches_the_run")

func confirm_over_a_menu_does_not_spectate() -> void:
	var r: Node2D = await _run(false, 3)
	var ui := _ui(r)
	r.slot_state[0] = r.SlotState.DEAD
	ui._toggle_pause()
	var view: int = r.view_slot
	_key(ui, KEY_ENTER)
	_check("confirm on the pause screen leaves the view", r.view_slot, view)
	ui._settings.open()
	_key(ui, KEY_ENTER)
	_check("and so does confirm in settings", r.view_slot, view)
	ui._settings.close()
	ui._toggle_pause()
	_key(ui, KEY_ENTER)
	_check("with no menu up it cycles", r.view_slot != view, true)
	await _done(r, "confirm_over_a_menu_does_not_spectate")

## Long enough to expire the strip and show whatever is queued behind it.
func _drain(ui: CanvasLayer) -> void:
	for i in 8:
		ui._process(ui.TIP_SECONDS + 1.0)

func each_tip_fires_once() -> void:
	var r: Node2D = await _run()
	var ui := _ui(r)
	ui.tips_enabled = true
	var tip: PanelContainer = ui._tip_panel
	ui._process(ui.TIP_POLL_SECONDS + DT)
	_check("the bare weapon tip opens the run",
		[tip.visible, SaveGame.tip_seen(&"bare_weapon")], [true, true])
	_check("and it is the bare weapon one", ui._tip_title.text, "TIP :: BARE WEAPON")
	await _frames()
	var box := tip.get_global_rect()
	_check("the strip keeps its size", box.size, ui.TIP_RECT.size)
	_check("clear of the alert line",
		box.intersects(ui._hud.get_node("Alert").get_global_rect()), false)
	var covered := 0
	for hud in load("res://scripts/ui/edge_pips.gd").keep_out(Vector2(1280, 720)):
		if box.intersects(hud):
			covered += 1
	_check("and of every HUD block", covered, 0)
	_check("it takes no mouse", tip.mouse_filter, Control.MOUSE_FILTER_IGNORE)

	r._offer_cards(r.local_slot)
	ui._process(DT)
	_check("a draft interrupts with its own tip", ui._tip_title.text, "TIP :: DRAFT")
	await _frames()
	box = tip.get_global_rect()
	_check("clear of the cards and both action buttons",
		[box.intersects(ui.card_row().get_global_rect()),
		box.intersects(ui._reroll.get_global_rect()),
		box.intersects(ui._decline.get_global_rect())], [false, false, false])
	_check("and on screen", Rect2(0, 0, 1280, 720).encloses(box), true)
	r.decline_card()
	_settle(r)
	ui._process(DT)

	r.flips[0] = 1
	# An interval recipe: an event one cannot take the only auto-firing row.
	var rec: RecipeTable.Recipe = null
	for candidate in RecipeTable.all():
		if candidate.fused.trigger_kind == Module.TriggerKind.INTERVAL:
			rec = candidate
			break
	var table := ModuleTable.by_id()
	var ex: Exploit = r.loadouts[0].exploits[0]
	var parts := [rec.vector_id, rec.trigger_id, rec.payload_id]
	for col in 3:
		ex.set_at(col, EquippedModule.new(table[parts[col]], Exploit.FUSION_MIN_RANK))
	r._recompile(0)
	r.director.boss_spawned = true
	_drain(ui)
	var seen := []
	for id in MicroTips.IDS:
		seen.append(SaveGame.tip_seen(id))
	_check("all five have been shown", seen, [true, true, true, true, true])
	_check("then the strip goes away", tip.visible, false)
	_drain(ui)
	_check("and none comes back", [tip.visible, ui._tip_queue.size()], [false, 0])
	SaveGame.reset_tips()
	ui._process(ui.TIP_POLL_SECONDS + DT)
	_check("resetting tips re-arms them",
		[tip.visible, SaveGame.tip_seen(&"corruption_flip")], [true, true])
	await _done(r, "each_tip_fires_once")

func headless_and_bench_spend_no_tips() -> void:
	var r: Node2D = await _run()
	var ui := _ui(r)
	ui._process(1.0)
	_check("headless is off by default",
		[ui.tips_enabled, SaveGame.tip_seen(&"bare_weapon")], [false, false])
	r.free()
	r = await _run(true)
	ui = _ui(r)
	ui.tips_enabled = true
	ui._process(1.0)
	_check("the bench teaches nothing",
		[ui._tip_panel.visible, SaveGame.tip_seen(&"bare_weapon")], [false, false])
	await _done(r, "headless_and_bench_spend_no_tips")

func _module_index(select: OptionButton, id: StringName) -> int:
	for i in select.item_count:
		if select.get_item_metadata(i) == id:
			return i
	return -1

func the_bench_drawer() -> void:
	var plain: Node2D = await _run()
	_check("an ordinary run has no drawer", _ui(plain)._drawer == null, true)
	plain.free()

	var r: Node2D = await _run(true)
	var ui := _ui(r)
	var d: SandboxDrawer = ui._drawer
	_check("the bench mounts one", d != null, true)
	var save := JSON.stringify(SaveGame.load_state())
	await _frames()
	var box := d.get_global_rect()
	_check("on screen", Rect2(0, 0, 1280, 720).encloses(box), true)
	_check("clear of the radar", box.intersects(ui._radar.get_global_rect()), false)

	_check("nothing focusable until asked", d.single_button.focus_mode, Control.FOCUS_NONE)
	_key(ui, KEY_R)
	_check("R hands it focus",
		[d.engaged, root.gui_get_focus_owner() == d.single_button], [true, true])
	_key(ui, KEY_ESCAPE)
	_check("cancel gives focus back without pausing",
		[d.engaged, root.gui_get_focus_owner() == null, r.user_paused], [false, true, false])
	d.toggle_button.pressed.emit()
	await _frames()
	_check("it collapses out of the way", d.get_global_rect().size.y < 60.0, true)
	d.toggle_button.pressed.emit()

	d.single_button.pressed.emit()
	_check("a single dummy", r._sandbox.dummy_count(), 1)
	d.cluster_button.pressed.emit()
	_check("a cluster of twelve", r._sandbox.dummy_count(), 12)
	for i in d.wave_buttons.size():
		var count: int = r.enemies.count
		d.wave_buttons[i].pressed.emit()
		_check("wave '%s' spawns" % d.WAVES[i][0], r.enemies.count - count, d.WAVES[i][2])
	d.reset_button.pressed.emit()
	_check("reset empties the meter", r._sandbox.rolling_dps(), 0.0)

	d.row_buttons[1].pressed.emit()
	var at := _module_index(d.module_select, &"broadcast")
	d.module_select.select(at)
	d.module_select.item_selected.emit(at)
	d.rank_select.select(2)
	d.apply_button.pressed.emit()
	var vector: EquippedModule = r.loadouts[0].exploits[1].vector
	_check("the editor writes the chosen row",
		[String(vector.module.id), vector.rank], ["broadcast", 2])
	_check("and shows it", "broadcast" in d.row_buttons[1].text, true)
	var interval := -1
	for i in RecipeTable.all().size():
		if RecipeTable.all()[i].fused.trigger_kind == Module.TriggerKind.INTERVAL:
			interval = i
			break
	d.fusion_select.select(interval)
	d.fuse_button.pressed.emit()
	_check("and fuses into it", r.loadouts[0].exploits[1].head_is_fused(), true)
	d.program_select.select(3)
	d.program_select.item_selected.emit(3)
	_check("the program switches", r._program[0], "virus")
	d.clear_button.pressed.emit()
	_check("the arena clears", [r.enemies.count, r._sandbox.dummy_count()], [0, 0])
	_check("and the save never moved", JSON.stringify(SaveGame.load_state()), save)

	d.set_engaged(true)
	ui._toggle_pause()
	_check("pausing takes focus from the drawer",
		[d.engaged, root.gui_get_focus_owner() == ui._presume], [false, true])
	await _done(r, "the_bench_drawer")

func chunks_wear_the_subnet() -> void:
	var r: Node2D = await _run()
	var drawn := [0]
	r.draw.connect(func(): drawn[0] += 1)
	for number in [0, 1, 2, 3]:
		r.subnet = number
		r._falling = [[r.player_pos[0], 0.1]]
		r.queue_redraw()
		await _frames()
	_check("falling chunks drew on every subnet", drawn[0] >= 4, true)
	var first := SubnetPalette.for_subnet(1)
	_check("subnet one keeps the original reds",
		[first["chunk_top"], first["chunk_near"], first["chunk_side"], first["chunk_edge"]],
		[Color(0.20, 0.09, 0.10), Color(0.13, 0.05, 0.06), Color(0.08, 0.03, 0.04),
			Color(1.1, 0.30, 0.28)])
	await _done(r, "chunks_wear_the_subnet")
