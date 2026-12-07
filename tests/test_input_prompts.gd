extends SceneTree

## Device prompts, micro-tips, the comfort prefs and the menu's gamepad reach.
##
## The menu half drives real focus: a button that exists but no D-pad press can
## land on is, for a controller player, a button that does not exist.

var failures := 0
var finished := {}

const CASES := ["joy_names_classify", "events_classify", "the_tracker_reports_changes",
	"labels_are_complete_and_ascii", "labels_match_the_input_map",
	"micro_tips_registry", "seen_tips_persist_and_sanitise",
	"new_prefs_clamp_hostile_input", "crt_intensity_scales_the_overlay",
	"settings_rows_fit_and_write_prefs", "settings_focus_is_a_closed_loop",
	"every_menu_control_is_reachable", "modals_trap_and_return_focus",
	"the_shop_scrolls_to_focus", "the_codex_scrolls_from_a_pad",
	"prompts_follow_the_device", "test_bench_launches_a_sandbox"]

const NEW_PREFS := {
	"aim_mode": [0.0, 0.0, 1.0],
	"crt_intensity": [1.0, 0.0, 1.0],
	"flash_intensity": [1.0, 0.0, 1.0],
	"ally_fx_opacity": [0.65, 0.25, 1.0],
	"show_radar": [1.0, 0.0, 1.0],
}

const SIDES := [SIDE_LEFT, SIDE_TOP, SIDE_RIGHT, SIDE_BOTTOM]

func _initialize() -> void:
	print("ROOTKIT — input prompts / tips / menu gamepad\n")
	SaveGame.use_test_paths()
	await process_frame
	joy_names_classify()
	events_classify()
	the_tracker_reports_changes()
	labels_are_complete_and_ascii()
	labels_match_the_input_map()
	micro_tips_registry()
	seen_tips_persist_and_sanitise()
	new_prefs_clamp_hostile_input()
	await crt_intensity_scales_the_overlay()
	await settings_rows_fit_and_write_prefs()
	await settings_focus_is_a_closed_loop()
	await every_menu_control_is_reachable()
	await modals_trap_and_return_focus()
	await the_shop_scrolls_to_focus()
	await the_codex_scrolls_from_a_pad()
	await prompts_follow_the_device()
	await test_bench_launches_a_sandbox()
	print("")
	for c in CASES:
		if not finished.has(c):
			print("  FAIL  case '%s' never finished — it aborted part way" % c)
			failures += 1
	if failures == 0: print("  PASS — all cases")
	else: print("  FAIL — %d assertion(s)" % failures)
	quit(1 if failures > 0 else 0)

func _check(label: String, got, want) -> void:
	if got == want or (got is float and want is float and abs(got - want) < 1e-5):
		print("  ok    %s" % label)
	else:
		print("  FAIL  %s — got %s, want %s" % [label, got, want])
		failures += 1

func _frames(n: int) -> void:
	for i in n:
		await process_frame

func _menu() -> Control:
	SaveGame.use_fresh_state()
	InputPrompts.reset()
	var main: Control = load("res://scenes/main.tscn").instantiate()
	root.add_child(main)
	await _frames(8)
	return main

func _close(node: Node) -> void:
	node.queue_free()
	await process_frame

func _focus() -> Control:
	return root.gui_get_focus_owner()

func _tap(button: JoyButton) -> void:
	for down in [true, false]:
		var e := InputEventJoypadButton.new()
		e.button_index = button
		e.pressed = down
		Input.parse_input_event(e)
		await process_frame

func _joy(button: JoyButton, pressed: bool = true) -> InputEventJoypadButton:
	var e := InputEventJoypadButton.new()
	e.button_index = button
	e.pressed = pressed
	return e

func _axis(value: float) -> InputEventJoypadMotion:
	var e := InputEventJoypadMotion.new()
	e.axis = JOY_AXIS_LEFT_X
	e.axis_value = value
	return e

func _key(code: Key, pressed: bool = true) -> InputEventKey:
	var e := InputEventKey.new()
	e.physical_keycode = code
	e.pressed = pressed
	return e

# ------------------------------------------------------------------ prompts --

func joy_names_classify() -> void:
	var K := InputPrompts.DeviceKind
	for row in [["Xbox Series X Controller", K.XBOX], ["XInput Gamepad", K.XBOX],
			["Xbox Wireless Controller", K.XBOX], ["PS5 Controller", K.PLAYSTATION],
			["DualSense Wireless Controller", K.PLAYSTATION],
			["Sony Interactive Entertainment Wireless Controller", K.PLAYSTATION],
			["Wireless Controller", K.PLAYSTATION],
			["Nintendo Switch Pro Controller", K.GENERIC],
			["8BitDo Ultimate Wireless Controller", K.GENERIC], ["", K.GENERIC]]:
		_check("'%s' classifies" % row[0], InputPrompts.classify_joy_name(row[0]), row[1])
	finished["joy_names_classify"] = true

func events_classify() -> void:
	var K := InputPrompts.DeviceKind
	_check("a key press is keyboard", InputPrompts.classify_event(_key(KEY_W)), K.KB_MOUSE)
	_check("a key release says nothing", InputPrompts.classify_event(_key(KEY_W, false)), -1)
	var click := InputEventMouseButton.new()
	click.pressed = true
	_check("a click is mouse", InputPrompts.classify_event(click), K.KB_MOUSE)
	var move := InputEventMouseMotion.new()
	move.relative = Vector2(1, 0)
	_check("mouse jitter says nothing", InputPrompts.classify_event(move), -1)
	move.relative = Vector2(12, 4)
	_check("a real mouse move is mouse", InputPrompts.classify_event(move), K.KB_MOUSE)
	_check("a pad button takes the pad's kind",
		InputPrompts.classify_event(_joy(JOY_BUTTON_A), "PS5 Controller"), K.PLAYSTATION)
	_check("a pad release says nothing",
		InputPrompts.classify_event(_joy(JOY_BUTTON_A, false), "PS5 Controller"), -1)
	_check("stick drift says nothing",
		InputPrompts.classify_event(_axis(0.2), "XInput Gamepad"), -1)
	_check("a pushed stick takes the pad's kind",
		InputPrompts.classify_event(_axis(-0.9), "XInput Gamepad"), K.XBOX)
	_check("a synthetic action says nothing",
		InputPrompts.classify_event(InputEventAction.new()), -1)
	finished["events_classify"] = true

func the_tracker_reports_changes() -> void:
	var K := InputPrompts.DeviceKind
	InputPrompts.reset()
	_check("the tracker starts on keyboard", InputPrompts.device(), K.KB_MOUSE)
	_check("a first pad press is a change",
		InputPrompts.observe(_joy(JOY_BUTTON_A), "Xbox Series X Controller"), true)
	_check("a second is not",
		InputPrompts.observe(_joy(JOY_BUTTON_B), "Xbox Series X Controller"), false)
	_check("drift does not move it", InputPrompts.observe(_axis(0.1), ""), false)
	_check("it is still the pad", InputPrompts.is_gamepad(), true)
	_check("a key takes it back", InputPrompts.observe(_key(KEY_A)), true)
	_check("and it is keyboard again", InputPrompts.device(), K.KB_MOUSE)
	InputPrompts.reset()
	finished["the_tracker_reports_changes"] = true

func labels_are_complete_and_ascii() -> void:
	for action in [&"skill", &"accept", &"cancel", &"reroll", &"banish", &"peek",
			&"radar", &"pause", &"move", &"aim"]:
		var good := true
		for kind in InputPrompts.DeviceKind.size():
			var text := InputPrompts.label(action, kind)
			good = good and text != "" and text.to_ascii_buffer().get_string_from_ascii() == text
			for ch in text:
				good = good and ch.unicode_at(0) < 128
		_check("'%s' has an ASCII label on all four devices" % action, good, true)
	_check("an unknown action is empty", InputPrompts.label(&"nope"), "")
	_check("and so is its hint", InputPrompts.hint(&"nope", "x"), "")
	_check("a hint is bracketed",
		InputPrompts.hint(&"cancel", "back", InputPrompts.DeviceKind.PLAYSTATION),
		"[CIRCLE] back")
	_check("a footer joins hints and drops unknown ones",
		InputPrompts.footer([[&"accept", "select"], [&"nope", "x"], [&"cancel", "back"]],
			InputPrompts.DeviceKind.XBOX),
		"[A] select   [B] back")
	finished["labels_are_complete_and_ascii"] = true

func _has_button(action: String, button: JoyButton) -> bool:
	for e in InputMap.action_get_events(action):
		if e is InputEventJoypadButton and e.button_index == button:
			return true
	return false

func _has_trigger(action: String, axis: JoyAxis) -> bool:
	for e in InputMap.action_get_events(action):
		if e is InputEventJoypadMotion and e.axis == axis and e.axis_value > 0.0:
			return true
	return false

func _has_key(action: String, code: Key) -> bool:
	for e in InputMap.action_get_events(action):
		if e is InputEventKey and e.physical_keycode == code:
			return true
	return false

## A prompt that names the wrong button is worse than no prompt.
func labels_match_the_input_map() -> void:
	var x := InputPrompts.DeviceKind.XBOX
	var k := InputPrompts.DeviceKind.KB_MOUSE
	_check("accept A is bound", InputPrompts.label(&"accept", x) == "A"
		and _has_button("confirm", JOY_BUTTON_A) and _has_button("ui_accept", JOY_BUTTON_A), true)
	_check("accept ENTER is bound", InputPrompts.label(&"accept", k) == "ENTER"
		and _has_key("confirm", KEY_ENTER), true)
	_check("cancel B is bound", InputPrompts.label(&"cancel", x) == "B"
		and _has_button("cancel", JOY_BUTTON_B), true)
	_check("cancel ESC is bound", InputPrompts.label(&"cancel", k) == "ESC"
		and _has_key("cancel", KEY_ESCAPE), true)
	_check("skill LB/RB is bound", InputPrompts.label(&"skill", x) == "LB/RB"
		and _has_button("skill", JOY_BUTTON_LEFT_SHOULDER)
		and _has_button("skill", JOY_BUTTON_RIGHT_SHOULDER), true)
	_check("skill SPACE/SHIFT is bound", InputPrompts.label(&"skill", k) == "SPACE/SHIFT"
		and _has_key("skill", KEY_SPACE) and _has_key("skill", KEY_SHIFT), true)
	_check("pause MENU is bound", InputPrompts.label(&"pause", x) == "MENU"
		and _has_button("pause", JOY_BUTTON_START), true)
	_check("move WASD is bound", _has_key("move_up", KEY_W) and _has_key("move_left", KEY_A)
		and _has_key("move_down", KEY_S) and _has_key("move_right", KEY_D), true)
	for action in ["reroll", "banish", "peek", "radar"]:
		_check("%s is an InputMap action" % action, InputMap.has_action(action), true)
	_check("reroll F / LT is bound", InputPrompts.label(&"reroll", k) == "F"
		and InputPrompts.label(&"reroll", x) == "LT" and _has_key("reroll", KEY_F)
		and _has_trigger("reroll", JOY_AXIS_TRIGGER_LEFT), true)
	_check("banish X / RT is bound", InputPrompts.label(&"banish", k) == "X"
		and InputPrompts.label(&"banish", x) == "RT" and _has_key("banish", KEY_X)
		and _has_trigger("banish", JOY_AXIS_TRIGGER_RIGHT), true)
	_check("peek TAB / VIEW is bound", InputPrompts.label(&"peek", k) == "TAB"
		and InputPrompts.label(&"peek", x) == "VIEW" and _has_key("peek", KEY_TAB)
		and _has_button("peek", JOY_BUTTON_BACK), true)
	_check("radar M / R3 is bound", InputPrompts.label(&"radar", k) == "M"
		and InputPrompts.label(&"radar", x) == "R3" and _has_key("radar", KEY_M)
		and _has_button("radar", JOY_BUTTON_RIGHT_STICK), true)
	finished["labels_match_the_input_map"] = true

# ------------------------------------------------------------- tips / prefs --

func micro_tips_registry() -> void:
	var want: Array[StringName] = [&"bare_weapon", &"draft_basics", &"corruption_flip",
		&"fusion_ready", &"boss_objective"]
	_check("the five tips, in order", MicroTips.IDS, want)
	for id in MicroTips.IDS:
		var body := MicroTips.body(id)
		_check("'%s' has a title and a one-line body" % id,
			MicroTips.title(id) != "" and body != "" and not body.contains("\n")
			and body.length() <= 80, true)
	_check("all are unseen on an empty list", MicroTips.unseen([]), want)
	_check("a seen String drops out",
		MicroTips.unseen(["bare_weapon"]).has(&"bare_weapon"), false)
	_check("a seen StringName drops out",
		MicroTips.is_unseen(&"fusion_ready", [&"fusion_ready"]), false)
	_check("an unknown id is never unseen", MicroTips.is_unseen(&"nope", []), false)
	_check("and has no text", MicroTips.title(&"nope") + MicroTips.body(&"nope"), "")
	finished["micro_tips_registry"] = true

func _load_raw(text: String) -> Dictionary:
	var f := FileAccess.open(SaveGame.PATH, FileAccess.WRITE)
	f.store_string(text)
	f.close()
	SaveGame._cache = {}
	return SaveGame.load_state()

func seen_tips_persist_and_sanitise() -> void:
	SaveGame.use_test_paths()
	_check("no tip is seen on a fresh save", SaveGame.tip_seen(&"bare_weapon"), false)
	_check("marking a tip the first time is true", SaveGame.mark_tip_seen(&"bare_weapon"), true)
	_check("a second mark is false", SaveGame.mark_tip_seen(&"bare_weapon"), false)
	_check("an unknown tip is refused", SaveGame.mark_tip_seen(&"nope"), false)
	SaveGame._cache = {}
	_check("it survives a reload", SaveGame.tip_seen(&"bare_weapon"), true)
	SaveGame.reset_tips()
	SaveGame._cache = {}
	_check("reset survives a reload too", SaveGame.tip_seen(&"bare_weapon"), false)

	var d := _load_raw('{"version":3,"seen_tips":["fusion_ready","fusion_ready",' +
		'"bogus",7,null,{"a":1},"draft_basics","../etc"]}')
	_check("only unique known String ids are kept",
		d["seen_tips"], ["fusion_ready", "draft_basics"])
	for hostile in ['"all"', '42', '{"a":1}', 'null']:
		var e := _load_raw('{"version":3,"salvage":9,"seen_tips":%s}' % hostile)
		_check("seen_tips=%s loads as empty" % hostile, e["seen_tips"], [])
		_check("  and the rest of the save survived", e["salvage"], 9)
	finished["seen_tips_persist_and_sanitise"] = true

func new_prefs_clamp_hostile_input() -> void:
	SaveGame.use_test_paths()
	for key in NEW_PREFS:
		var fallback: float = NEW_PREFS[key][0]
		var lo: float = NEW_PREFS[key][1]
		var hi: float = NEW_PREFS[key][2]
		SaveGame.use_fresh_state()
		_check("%s default" % key, SaveGame.prefs()[key], fallback)
		_check("%s clamps high on read" % key,
			_load_raw('{"version":3,"prefs":{"%s":99}}' % key)["prefs"][key], hi)
		_check("%s clamps low on read" % key,
			_load_raw('{"version":3,"prefs":{"%s":-99}}' % key)["prefs"][key], lo)
		for hostile in ['null', '"x"', '[1]', '{"a":1}', '1e999']:
			_check("%s=%s falls back" % [key, hostile],
				_load_raw('{"version":3,"prefs":{"%s":%s}}' % [key, hostile])["prefs"][key],
				fallback)
		SaveGame.use_fresh_state()
		SaveGame.set_pref(key, 99.0)
		_check("%s clamps high on write" % key, SaveGame.prefs()[key], hi)
		SaveGame.set_pref(key, -99.0)
		_check("%s clamps low on write" % key, SaveGame.prefs()[key], lo)
		for bad in [NAN, INF, -INF]:
			SaveGame.set_pref(key, bad)
			_check("%s rejects %s on write" % [key, bad], SaveGame.prefs()[key], fallback)
	finished["new_prefs_clamp_hostile_input"] = true

# ------------------------------------------------------------ crt / settings --

func crt_intensity_scales_the_overlay() -> void:
	var crt := root.get_node_or_null("CRTOverlay")
	_check("the CRT autoload exists", crt != null, true)
	var mat: ShaderMaterial = crt.get_child(0).material
	for k in [0.5, 0.5]:
		crt.apply_intensity(k)
	_check("two applies at half stay at half",
		mat.get_shader_parameter("scanline_strength"), crt.SCANLINE_STRENGTH * 0.5)
	_check("and the vignette with them",
		mat.get_shader_parameter("vignette_strength"), crt.VIGNETTE_STRENGTH * 0.5)
	crt.apply_intensity(0.0)
	_check("zero hides the layer", crt.visible, false)
	crt.apply_intensity(NAN)
	_check("a non-finite value is full strength",
		mat.get_shader_parameter("scanline_strength"), crt.SCANLINE_STRENGTH)
	_check("and visible", crt.visible, true)
	await process_frame
	finished["crt_intensity_scales_the_overlay"] = true

func _buttons(node: Node) -> Array:
	var out := []
	if node is BaseButton or node is LineEdit:
		var c := node as Control
		if c.is_visible_in_tree() and c.get_focus_mode_with_override() != Control.FOCUS_NONE:
			out.append(c)
	for child in node.get_children():
		out.append_array(_buttons(child))
	return out

## Every control the four directions can walk to from `start`.
func _reachable(start: Control) -> Array:
	var seen := [start]
	var queue := [start]
	while not queue.is_empty():
		var at: Control = queue.pop_front()
		for side in SIDES:
			var next := at.find_valid_focus_neighbor(side)
			if next != null and not (next in seen):
				seen.append(next)
				queue.append(next)
	return seen

func _unreached(layer: Node, start: Control) -> Array:
	var seen := _reachable(start)
	var out := []
	for c in _buttons(layer):
		if not (c in seen):
			out.append(c.text if "text" in c else c.name)
	return out

func _escapes(layer: Node, start: Control) -> Array:
	var out := []
	for c in _reachable(start):
		if c != layer and not layer.is_ancestor_of(c):
			out.append(c.text if "text" in c else c.name)
	return out

func settings_rows_fit_and_write_prefs() -> void:
	var main := await _menu()
	var s: Control = main._settings
	s.open()
	await _frames(4)
	var vp := Vector2(1280, 720)
	var inside := true
	for b in _buttons(s):
		var r: Rect2 = b.get_global_rect()
		inside = inside and r.position.x >= 0 and r.position.y >= 0 \
			and r.end.x <= vp.x and r.end.y <= vp.y
	_check("every settings button is inside 1280x720", inside, true)
	_check("the footer is inside it too", s._footer.get_global_rect().end.y <= vp.y, true)
	for key in NEW_PREFS:
		_check("there is a row for %s" % key, s._value_labels.has(key), true)

	_check("aim starts manual", s._value_labels["aim_mode"].text, "manual")
	s._nudge("aim_mode", 1.0)
	_check("and steps to auto-nearest", s._value_labels["aim_mode"].text, "auto-nearest")
	s._nudge("show_radar", -1.0)
	_check("radar toggles off", s._value_labels["show_radar"].text, "off")
	for i in 10:
		s._nudge("crt_intensity", -0.1)
	_check("ten steps down is exactly zero", SaveGame.prefs()["crt_intensity"] == 0.0, true)
	_check("which hides the live CRT", root.get_node("CRTOverlay").visible, false)
	for i in 10:
		s._nudge("crt_intensity", 0.1)
	_check("and ten up restores it", root.get_node("CRTOverlay").visible, true)
	for i in 8:
		s._nudge("ally_fx_opacity", -0.1)
	_check("ally FX stops at its floor", s._value_labels["ally_fx_opacity"].text, "25%")
	SaveGame._cache = {}
	_check("a nudge is saved to disk", SaveGame.prefs()["aim_mode"], 1.0)

	SaveGame.mark_tip_seen(&"draft_basics")
	s._reset_tips_btn.pressed.emit()
	_check("reset tips clears the seen list", SaveGame.tip_seen(&"draft_basics"), false)
	_check("and says so", s._reset_tips_btn.text.contains("tips reset"), true)
	await _close(main)
	finished["settings_rows_fit_and_write_prefs"] = true

## The in-run host leaves HUD controls around the panel, so the panel has to
## hold focus by itself, not only because the shell switches the rest off.
func settings_focus_is_a_closed_loop() -> void:
	SaveGame.use_fresh_state()
	var host := Control.new()
	root.add_child(host)
	var outside := Button.new()
	outside.text = "outside"
	outside.position = Vector2(500, 680)
	outside.size = Vector2(200, 30)
	host.add_child(outside)
	var s := SettingsPanel.new()
	host.add_child(s)
	s.open()
	await _frames(4)
	_check("open puts focus on back", _focus(), s._back_btn)
	_check("no direction leaves the panel", _escapes(s, s._back_btn), [])
	_check("every settings button is reachable", _unreached(s, s._back_btn), [])
	var at: Control = s._back_btn
	var tabbed := {}
	for i in 40:
		at = at.find_next_valid_focus()
		tabbed[at] = true
	_check("tab order stays inside and visits them all", tabbed.size(), _buttons(s).size())
	await _close(host)
	finished["settings_focus_is_a_closed_loop"] = true

# -------------------------------------------------------------- menu gamepad --

func every_menu_control_is_reachable() -> void:
	var main := await _menu()
	_check("hub: nothing unreachable", _unreached(main._hub, main._start_btn), [])
	_check("hub: includes the test bench",
		main._test_bench_btn in _reachable(main._start_btn), true)
	main._open_page("multiplayer")
	await _frames(4)
	var link: Control = main._pages["multiplayer"]
	_check("lobby: focus starts on back", _focus(), link.get_child(0))
	_check("lobby: nothing unreachable", _unreached(link, _focus()), [])
	var walked := [_focus()]
	for i in 3:
		await _tap(JOY_BUTTON_DPAD_DOWN)
		walked.append(_focus())
	_check("lobby: the pad walks past both text fields",
		walked.has(main._name_edit) and walked.has(main._addr_edit)
		and walked[3] != main._addr_edit, true)
	await _tap(JOY_BUTTON_B)
	_check("lobby: cancel returns to the hub", main._hub.visible, true)
	_check("lobby: and to the button that opened it",
		_focus(), main._page_buttons["multiplayer"])

	main._open_page("upgrades")
	await _frames(4)
	var shop: Control = main._pages["upgrades"]
	_check("shop: nothing unreachable", _unreached(shop, _focus()), [])
	await _tap(JOY_BUTTON_B)
	_check("shop: cancel returns to the upgrades button",
		_focus(), main._page_buttons["upgrades"])
	await _close(main)
	finished["every_menu_control_is_reachable"] = true

func modals_trap_and_return_focus() -> void:
	var main := await _menu()
	var opener: Control = main._page_buttons["upgrades"]

	opener.grab_focus()
	main._settings.open()
	await _frames(4)
	_check("settings: focus moves in", _focus(), main._settings._back_btn)
	_check("settings: no direction leaves it",
		_escapes(main._settings, main._settings._back_btn), [])
	await _tap(JOY_BUTTON_B)
	_check("settings: cancel closes it", main._settings.visible, false)
	_check("settings: focus returns to the opener", _focus(), opener)

	main._codex_btn.grab_focus()
	main._open_codex()
	await _frames(4)
	_check("codex: focus is on back", _focus(), main._codex_back_btn)
	for button in [JOY_BUTTON_DPAD_UP, JOY_BUTTON_DPAD_DOWN, JOY_BUTTON_DPAD_LEFT,
			JOY_BUTTON_DPAD_RIGHT]:
		await _tap(button)
	_check("codex: the pad cannot leave it", _focus(), main._codex_back_btn)
	await _tap(JOY_BUTTON_B)
	_check("codex: focus returns to its button", _focus(), main._codex_btn)

	main._start_btn.grab_focus()
	main._on_update_ready({"version": "9.9.9"})
	await _frames(4)
	_check("update: focus lands on not now, never install",
		_focus(), main._update_later_btn)
	_check("update: no direction leaves it",
		_escapes(main._update_modal, main._update_later_btn), [])
	_check("update: every button is reachable",
		_unreached(main._update_modal, main._update_later_btn), [])
	await _tap(JOY_BUTTON_A)
	_check("update: not now closes it", main._update_modal.visible, false)
	_check("update: focus returns to the hub", _focus(), main._start_btn)

	# Stacked: the update arrives while settings is open.
	opener.grab_focus()
	main._settings.open()
	main._settings._reset_tips_btn.grab_focus()
	main._on_update_ready({"version": "9.9.9"})
	await _frames(4)
	await _tap(JOY_BUTTON_B)
	_check("stacked: cancel peels the update first", main._settings.visible, true)
	_check("stacked: focus returns into settings", _focus(), main._settings._reset_tips_btn)
	await _tap(JOY_BUTTON_B)
	_check("stacked: then settings", main._settings.visible, false)
	_check("stacked: and the hub gets focus back", _focus(), opener)
	_check("and the hub is navigable again", _unreached(main._hub, opener), [])
	await _close(main)
	finished["modals_trap_and_return_focus"] = true

func the_shop_scrolls_to_focus() -> void:
	var main := await _menu()
	main._open_page("upgrades")
	await _frames(4)
	var scroll := main._rows[0]["buy"].get_parent().get_parent().get_parent() as ScrollContainer
	_check("the rows live in a follow-focus scroll", scroll.follow_focus, true)
	for i in main._rows.size():
		await _tap(JOY_BUTTON_DPAD_DOWN)
	var last: Button = main._rows.back()["buy"]
	await _frames(2)
	_check("the pad reaches the last row, unaffordable or not", _focus(), last)
	_check("and the list scrolled to show it",
		scroll.get_global_rect().encloses(last.get_global_rect()), true)
	await _close(main)
	finished["the_shop_scrolls_to_focus"] = true

func the_codex_scrolls_from_a_pad() -> void:
	var main := await _menu()
	main._codex_scroll.custom_minimum_size = Vector2(960, 120)
	main._open_codex()
	await _frames(4)
	Input.action_press("ui_down")
	await _frames(6)
	Input.action_release("ui_down")
	var down: int = main._codex_scroll.scroll_vertical
	_check("holding down scrolls the codex", down > 0, true)
	Input.action_press("ui_up")
	await _frames(3)
	Input.action_release("ui_up")
	_check("and up scrolls back", main._codex_scroll.scroll_vertical < down, true)
	await _close(main)
	finished["the_codex_scrolls_from_a_pad"] = true

func prompts_follow_the_device() -> void:
	var main := await _menu()
	_check("keyboard hint on the hub", main._hint_label.text, "[ENTER] select")
	await _tap(JOY_BUTTON_DPAD_DOWN)
	_check("a pad press rewrites it", main._hint_label.text, "[SOUTH] select")
	main._settings.open()
	_check("settings opens in the pad's words",
		main._settings._back_btn.text.contains("[EAST]"), true)
	Input.parse_input_event(_key(KEY_SHIFT))
	await _frames(2)
	_check("a key press rewrites the open panel",
		main._settings._back_btn.text.contains("[ESC]"), true)
	main._settings.close()
	main._open_page("upgrades")
	_check("a page adds the back hint",
		main._hint_label.text, "[ENTER] select   [ESC] back")
	InputPrompts.reset()
	await _close(main)
	finished["prompts_follow_the_device"] = true

func test_bench_launches_a_sandbox() -> void:
	var main := await _menu()
	_check("an ordinary solo run is not a sandbox",
		main._solo_descriptor().has("sandbox"), false)
	main._set_link_buttons(false)
	_check("the bench is open with no link", main._test_bench_btn.disabled, false)
	var run: Node2D = main._start_test_bench()
	await _frames(2)
	_check("the bench launches a run", run != null and run.is_inside_tree(), true)
	_check("whose descriptor says sandbox",
		bool(run._session.descriptor.get("sandbox", false)), true)
	_check("and is solo", run._session.role, NetworkSession.Role.SOLO)
	run.free()
	await process_frame
	SaveGame.use_fresh_state()
	finished["test_bench_launches_a_sandbox"] = true
