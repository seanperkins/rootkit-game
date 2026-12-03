extends SceneTree

## Choosing a level-up card from the keyboard.
##
## The overlay is a grid: each CARD is a module, each row inside it is the
## exploit that module would go into. So the two axes mean different things —
## left/right picks WHAT, up/down picks WHERE — and the tests below assert that
## separation rather than just "a key moved something".

var failures := 0
var finished := {}

const CASES := [
	"the_overlay_opens_on_a_legal_target",
	"up_and_down_walk_the_exploit_rows",
	"left_and_right_walk_the_modules",
	"enter_places_the_highlighted_target",
	"the_highlight_never_lands_on_a_dead_row",
	"down_past_the_last_row_reaches_decline",
	"escape_declines_outright",
	"decline_sits_clear_of_the_cards",
	"the_fusion_screen_takes_the_keyboard",
	"escape_declines_a_fusion",
	"a_stick_sweep_moves_one_card",
	"rarity_borders_and_overflow_preview",
	"inline_recipe_badges_and_row_tags",
	"reroll_and_banish_navigation_and_paused_refresh",
	"fusion_decline_label_survives_highlight_and_resets",
	"recipe_panel_rank3_and_single_row_ready",
]

func _initialize() -> void:
	SaveGame.use_test_paths()
	print("ROOTKIT — level-up by keyboard\n")
	await the_overlay_opens_on_a_legal_target()
	await up_and_down_walk_the_exploit_rows()
	await left_and_right_walk_the_modules()
	await enter_places_the_highlighted_target()
	await the_highlight_never_lands_on_a_dead_row()
	await down_past_the_last_row_reaches_decline()
	await escape_declines_outright()
	await decline_sits_clear_of_the_cards()
	await the_fusion_screen_takes_the_keyboard()
	await escape_declines_a_fusion()
	await a_stick_sweep_moves_one_card()
	await rarity_borders_and_overflow_preview()
	await inline_recipe_badges_and_row_tags()
	await reroll_and_banish_navigation_and_paused_refresh()
	await fusion_decline_label_survives_highlight_and_resets()
	await recipe_panel_rank3_and_single_row_ready()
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

func _fresh_run() -> Node2D:
	SaveGame.use_fresh_state()
	var r: Node2D = load("res://scenes/run.tscn").instantiate()
	root.add_child(r)
	await process_frame
	return r

## The HUD layer, found by duck-typing rather than by name: the run builds it
## anonymously, and adding a name for the test's benefit would be test-only code
## living in production.
func _ui(r: Node2D) -> CanvasLayer:
	for c in r.get_children():
		if c is CanvasLayer and c.has_method("bind"):
			return c
	return null

## Open the level-up overlay the way a level-up does.
func _offer(r: Node2D) -> CanvasLayer:
	r._offer_cards(r.local_slot)
	return _ui(r)

## physical_keycode, not keycode: ui.gd matches ACTIONS now, and the InputMap
## binds physical keys. A keycode-only event resolves to no action at all, so
## the highlight never moved and the assertions below indexed a list that had
## not changed.
func _key(ui: CanvasLayer, code: int) -> void:
	var e := InputEventKey.new()
	e.physical_keycode = code
	e.pressed = true
	ui._input(e)
	# A key STAGES a choice; the tick applies it as an input record. Tick until
	# the staged record has been submitted — the engine's own physics callback
	# may already hold this tick's neutral record, in which case the choice
	# rides the next one — exactly as it does for the player.
	for k in 4:
		if ui.run._local_choice.x == -1:
			break
		ui.run._physics_process(1.0 / 60.0)

## What the player can see: the text of the highlighted button.
func _label(ui: CanvasLayer) -> String:
	var b = ui.highlighted()
	return "" if b == null else b.text

## The modules on offer, card by card, in the order they are laid out.
func _offered(ui: CanvasLayer) -> Array:
	var out := []
	for entry in ui._cards_data:
		out.append(entry[0])
	return out

## Every exploit's contents WITH RANKS, so a rank-up is as visible as a fresh
## placement. Ranks matter: the offered cards routinely include a module the
## starting loadout already carries, and "does the loadout hold this id" is
## then true before a key is ever pressed.
func _snapshot(r: Node2D) -> Array:
	var out := []
	for ex in r.loadouts[r.local_slot].exploits:
		var ids := []
		for em in ex.equipped():
			ids.append("%s:%d" % [em.module.id, em.rank])
		ids.sort()
		out.append("+".join(ids))
	return out

## Which exploit rows differ between two snapshots.
func _changed_rows(before: Array, after: Array) -> Array:
	var out := []
	for i in maxi(before.size(), after.size()):
		var b: String = before[i] if i < before.size() else ""
		var a: String = after[i] if i < after.size() else ""
		if a != b:
			out.append(i)
	return out

## The exploit a row button names: " >^  exploit_02   rank 1 -> 2" is row 1.
func _exploit_of(label: String) -> int:
	var k := label.find("exploit_")
	return int(label.substr(k + 8, 2)) - 1

func the_overlay_opens_on_a_legal_target() -> void:
	var r := await _fresh_run()
	var ui := _offer(r)
	_check("the overlay is up", ui._overlay.visible, true)
	_check("something is highlighted", ui.highlighted() != null, true)
	_check("and it is not a dead row", ui.highlighted().disabled, false)
	_check("the first exploit row is where it starts",
		"exploit_01" in _label(ui), true)
	r.free()
	finished["the_overlay_opens_on_a_legal_target"] = true

func up_and_down_walk_the_exploit_rows() -> void:
	var r := await _fresh_run()
	var ui := _offer(r)
	# Onto a card that offers more than one row first. A module id occupies one
	# slot in the whole loadout, so a card for something the starting build
	# already holds has a single row and DOWN from it reaches decline, not
	# exploit_02 — which is the axis this case is about, not a rule about it.
	var mods := _offered(ui)
	var col := 0
	while col < mods.size() and (mods[col] == null
			or r.loadouts[r.local_slot].legal_targets(mods[col]).size() < 2):
		_key(ui, KEY_RIGHT)
		col += 1
	_check("some card offers a second row", col < mods.size(), true)
	var first := _label(ui)
	_key(ui, KEY_DOWN)
	var second := _label(ui)
	_check("down moves off the first row", second == first, false)
	_check("and onto the second", "exploit_02" in second, true)
	_key(ui, KEY_UP)
	_check("up comes back", _label(ui), first)
	r.free()
	finished["up_and_down_walk_the_exploit_rows"] = true

## The decisive one for the two axes being different: right must change WHICH
## MODULE is on offer, not which row of the same module.
##
## Asserted as an exact delta rather than "the loadout now holds this id". An
## offered card is often a rank-up of something already equipped, so the weaker
## form was true before Enter and passed whether or not RIGHT did anything.
func left_and_right_walk_the_modules() -> void:
	var r := await _fresh_run()
	var ui := _offer(r)
	var mods := _offered(ui)
	_check("three cards are on offer", mods.size(), 3)

	var before := _snapshot(r)
	_key(ui, KEY_RIGHT)
	var e1 := _exploit_of(_label(ui))
	_key(ui, KEY_ENTER)
	var after := _snapshot(r)
	_check("right then enter changes exactly the row it pointed at",
		_changed_rows(before, after), [e1])
	_check("and what landed there is the SECOND card's module",
		String(mods[1].id) in after[e1], true)
	r.free()

	# And it wraps, rather than stopping at the third card.
	var r2 := await _fresh_run()
	var ui2 := _offer(r2)
	var mods2 := _offered(ui2)
	var before2 := _snapshot(r2)
	for k in 3:
		_key(ui2, KEY_RIGHT)
	var e2 := _exploit_of(_label(ui2))
	_key(ui2, KEY_ENTER)
	var after2 := _snapshot(r2)
	_check("three rights wrap back and change one row",
		_changed_rows(before2, after2), [e2])
	_check("and it took the FIRST card's module",
		String(mods2[0].id) in after2[e2], true)
	r2.free()
	finished["left_and_right_walk_the_modules"] = true

func enter_places_the_highlighted_target() -> void:
	var r := await _fresh_run()
	var ui := _offer(r)
	var mods := _offered(ui)

	# Walk RIGHT to a card that actually offers more than one row. A module id
	# occupies one slot in the whole loadout now, so a card for something the
	# starting build already holds offers exactly its own slot — pressing DOWN
	# on that one moves nothing, and the test would assert against row 0.
	var col := 0
	while col < mods.size() and (mods[col] == null
			or r.loadouts[r.local_slot].legal_targets(mods[col]).size() < 2):
		_key(ui, KEY_RIGHT)
		col += 1
	if col >= mods.size():
		_check("some card offers a second row", false, true)
		r.free()
		finished["enter_places_the_highlighted_target"] = true
		return
	var picked: Module = mods[col]

	# Down one row, so this cannot pass by placing into row 1 by default: the
	# module has to land in the exploit the highlight was actually on.
	_key(ui, KEY_DOWN)
	_check("the highlight really is on the second row",
		"exploit_02" in _label(ui), true)
	_key(ui, KEY_ENTER)

	_check("the run is running again", r.paused, false)
	_check("the highlighted card's module went in",
		r.loadouts[r.local_slot].holds(picked.id) >= 0, true)
	# holds() reports the FIRST exploit carrying the id, which is the starting
	# row whenever the card was a rank-up. Ask the row the highlight named.
	_check("the second exploit row now exists",
		r.loadouts[r.local_slot].exploits.size() >= 2, true)
	_check("and it is the one that received the module",
		r.loadouts[r.local_slot].exploits[1].holds(picked.id) != null, true)
	r.free()
	finished["enter_places_the_highlighted_target"] = true

## A row with no legal home is rendered disabled. Landing on one and pressing
## enter would do nothing at all, which reads as the key being broken.
func the_highlight_never_lands_on_a_dead_row() -> void:
	var r := await _fresh_run()
	var ui := _offer(r)
	var dead := 0
	# Walk the whole cycle several times over, both axes.
	for k in 24:
		_key(ui, KEY_DOWN)
		var b = ui.highlighted()
		if b == null or b.disabled:
			dead += 1
	for k in 12:
		_key(ui, KEY_RIGHT)
		var b2 = ui.highlighted()
		if b2 == null or b2.disabled:
			dead += 1
	_check("no step of the cycle highlights a dead row", dead, 0)
	r.free()
	finished["the_highlight_never_lands_on_a_dead_row"] = true

## Decline sits at the bottom of the vertical cycle, so every option is
## reachable without knowing a shortcut exists.
func down_past_the_last_row_reaches_decline() -> void:
	var r := await _fresh_run()
	var ui := _offer(r)
	var salvage_before: int = r.salvage
	var before := _snapshot(r)

	var guard := 0
	while not ("decline" in _label(ui).to_lower()) and guard < 12:
		_key(ui, KEY_DOWN)
		guard += 1
	_check("decline is reachable by pressing down", "decline" in _label(ui).to_lower(), true)

	_key(ui, KEY_ENTER)
	_check("and entering it pays the decline salvage",
		r.salvage, salvage_before + 25)
	_check("without placing or ranking anything", _snapshot(r), before)
	r.free()
	finished["down_past_the_last_row_reaches_decline"] = true

func escape_declines_outright() -> void:
	var r := await _fresh_run()
	var ui := _offer(r)
	var salvage_before: int = r.salvage
	var before := _snapshot(r)
	_key(ui, KEY_ESCAPE)
	_check("escape pays the decline salvage", r.salvage, salvage_before + 25)
	_check("places or ranks nothing", _snapshot(r), before)
	_check("and lets the run resume", r.paused, false)
	r.free()
	finished["escape_declines_outright"] = true

func wasd_moves_the_same_as_the_arrows() -> void:
	var r := await _fresh_run()
	var ui := _offer(r)
	_key(ui, KEY_DOWN)
	_key(ui, KEY_RIGHT)
	var by_arrows := _label(ui)
	r.free()

	var r2 := await _fresh_run()
	var ui2 := _offer(r2)
	_key(ui2, KEY_S)
	_key(ui2, KEY_D)
	_check("S and D land where DOWN and RIGHT do", _label(ui2), by_arrows)
	_key(ui2, KEY_W)
	_key(ui2, KEY_A)
	var back := _label(ui2)
	r2.free()

	var r3 := await _fresh_run()
	var ui3 := _offer(r3)
	_check("W and A come back to the start", back, _label(ui3))
	r3.free()
	finished["wasd_moves_the_same_as_the_arrows"] = true

## Decline is the bottom of the vertical cycle, so the highlight lands on it —
## and a highlight you cannot see is not a highlight. It sat at a hardcoded y
## that the card row had already grown past, leaving it drawn underneath the
## first card.
func decline_sits_clear_of_the_cards() -> void:
	var r := await _fresh_run()
	var ui := _offer(r)
	# Containers size on the next frame, so ask after one.
	await process_frame
	var cards: Control = ui.card_row()
	var decline: Button = ui.decline_button()
	_check("the cards have been laid out", cards.size.y > 0.0, true)
	_check("decline starts below the tallest card",
		decline.global_position.y >= cards.global_position.y + cards.size.y, true)
	_check("and is inside the viewport",
		decline.global_position.y + decline.size.y
			<= float(ProjectSettings.get_setting("display/window/size/viewport_height")),
		true)
	r.free()
	finished["decline_sits_clear_of_the_cards"] = true


## The fusion screen reuses the level-up overlay, so it has to reuse its
## keyboard rules too — arrows move, enter commits, esc declines.
func the_fusion_screen_takes_the_keyboard() -> void:
	var r := await _fresh_run()
	var ui := _ui(r)
	# TWO rows, both maxed. can_fuse refuses zero_day (ON_KILL) unless an
	# INTERVAL trigger survives elsewhere, and refuses any row not at max rank —
	# either way this would assert against an empty screen.
	r.loadouts[r.local_slot].exploits = [_maxed(_row(r, &"packet", &"on_kill", &"bitmask")),
		_row(r, &"broadcast", &"interval", &"")]
	r._recompile()
	r._block_payout(r.local_slot)
	await process_frame

	var buttons: Array = ui.fusion_buttons()
	_check("one button per matching row, plus decline", buttons.size(), 2)
	_check("the first is highlighted", ui.highlighted(), buttons[0])

	buttons[0].emit_signal("pressed")
	# The press STAGED a choice record; tick until it is submitted and applied.
	for k in 4:
		if r._local_choice.x == -1:
			break
		r._physics_process(1.0 / 60.0)
	_check("pressing it fuses", r.loadouts[r.local_slot].exploits[0].head_is_fused(), true)
	_check("and unpauses", r.paused, false)
	r.free()
	finished["the_fusion_screen_takes_the_keyboard"] = true

## The other half of the screen's contract. A decline that leaves
## _pending_fusions populated means a later choose_fusion still fuses a row the
## player refused — and the decline BUTTON is wired once in _build, so routing
## only the escape key would leave every mouse click calling decline_card().
func escape_declines_a_fusion() -> void:
	var r := await _fresh_run()
	var ui := _ui(r)
	r.loadouts[r.local_slot].exploits = [_maxed(_row(r, &"packet", &"on_kill", &"bitmask")),
		_row(r, &"broadcast", &"interval", &"")]
	r._recompile()
	var before: int = r.salvage
	r._block_payout(r.local_slot)
	await process_frame

	_key(ui, KEY_ESCAPE)
	_check("escape unpauses", r.paused, false)
	_check("and pays the decline salvage", r.salvage, before + 25)
	_check("and fuses nothing", r.loadouts[r.local_slot].exploits[0].head_is_fused(), false)
	# A stale index from the screen just dismissed must consume nothing.
	r.choose_fusion(0)
	_check("a stale choose_fusion after a decline does nothing",
		r.loadouts[r.local_slot].exploits[0].head_is_fused(), false)
	r.free()
	finished["escape_declines_a_fusion"] = true

func _row(run: Node2D, v: StringName, t: StringName, p: StringName) -> Exploit:
	var mods := ModuleTable.by_id()
	var ex := Exploit.new()
	ex.place(mods[v]); ex.place(mods[t])
	if p != &"": ex.place(mods[p])
	return ex

## Fusion needs all three at max rank.
func _maxed(ex: Exploit) -> Exploit:
	for em in ex.equipped():
		em.rank = em.module.max_rank
	return ex

func _stick(ui: CanvasLayer, value: float) -> void:
	var e := InputEventJoypadMotion.new()
	e.axis = JOY_AXIS_LEFT_X
	e.axis_value = value
	ui._input(e)

## An analog stick sweeping past the deadzone is several InputEventJoypadMotion
## events, each of which reads as "pressed": one push used to skip three
## cards. Held is held; a release re-arms; a hold auto-repeats slowly.
func a_stick_sweep_moves_one_card() -> void:
	var r := await _fresh_run()
	var ui := _offer(r)
	await process_frame
	var n: int = ui._nav.size()
	var col0: int = ui._col
	for v in [0.3, 0.6, 0.9]:
		_stick(ui, v)
	_check("a stick sweep past the deadzone moves one card", ui._col, posmod(col0 + 1, n))
	_stick(ui, 0.0)
	_stick(ui, 0.9)
	_check("after a release the next push moves again", ui._col, posmod(col0 + 2, n))
	Input.action_press("move_right")
	ui._process(ui.NAV_REPEAT_DELAY + 0.01)
	_check("a held stick repeats after the delay", ui._col, posmod(col0 + 3, n))
	ui._process(ui.NAV_REPEAT_EVERY + 0.01)
	_check("and again at the repeat rate", ui._col, posmod(col0 + 4, n))
	Input.action_release("move_right")
	_stick(ui, 0.0)
	r.free()
	await process_frame
	finished["a_stick_sweep_moves_one_card"] = true

func _card_texts(card: Node) -> String:
	var parts: Array[String] = []
	for c in card.get_children():
		if c is Label:
			parts.append((c as Label).text)
		elif c is RichTextLabel:
			parts.append((c as RichTextLabel).text)
		elif c is Button:
			parts.append((c as Button).text)
		parts.append(_card_texts(c))
	return "\n".join(parts)

func _card_border(ui: CanvasLayer, ci: int) -> StyleBoxFlat:
	return (ui._cards[ci] as PanelContainer).get_theme_stylebox("panel") as StyleBoxFlat

func rarity_borders_and_overflow_preview() -> void:
	var r := await _fresh_run()
	var ui := _ui(r)
	var mods := ModuleTable.by_id()
	var lo: Loadout = r.loadouts[r.local_slot]
	lo.exploits[0].vector.rank = 4
	r._recompile()

	var m0: Module = mods[&"interval"]
	var m1: Module = mods[&"broadcast"]
	var m2: Module = mods[&"packet"]
	r.paused = true
	# Card 0 uses 2-element compatibility entry (defaults rarity = STANDARD).
	ui._on_cards([
		[m0, lo.legal_targets(m0)],
		[m1, lo.legal_targets(m1), OfferManager.Rarity.RARE],
		[m2, lo.legal_targets(m2), OfferManager.Rarity.EPIC],
	])
	await process_frame

	_check("RARE card carries OVERCLOCKED badge",
		"[OVERCLOCKED +2]" in _card_texts(ui._cards[1]), true)
	_check("EPIC card carries ZERO-DAY badge",
		"[ZERO-DAY +3]" in _card_texts(ui._cards[2]), true)

	# Initial highlight is on card 0 (STANDARD): cards 1 & 2 keep cyan & gold hues unlit.
	var sb0 := _card_border(ui, 0)
	var sb1 := _card_border(ui, 1)
	var sb2 := _card_border(ui, 2)
	_check("lit STANDARD card uses FG border width 2",
		sb0.border_color == ui.FG and sb0.border_width_left == 2, true)
	_check("unlit RARE card retains cyan hue (not DIM)",
		sb1.border_color != ui.DIM and sb1.border_color.b > sb1.border_color.r and sb1.border_width_left == 1, true)
	_check("unlit EPIC card retains gold hue (not DIM)",
		sb2.border_color != ui.DIM and sb2.border_color.r > sb2.border_color.b and sb2.border_width_left == 1, true)

	# Move to card 1 (RARE) -> bright cyan width 2; card 2 stays gold.
	_key(ui, KEY_RIGHT)
	sb1 = _card_border(ui, 1)
	sb2 = _card_border(ui, 2)
	_check("lit RARE card brightens to cyan width 2",
		sb1.border_color.is_equal_approx(Color(0.35, 1.45, 1.8)) and sb1.border_width_left == 2, true)
	_check("unlit EPIC card keeps gold hue after highlight move",
		sb2.border_color.r > sb2.border_color.b and sb2.border_width_left == 1, true)

	# Move to card 2 (EPIC) -> bright gold width 2; preview reports +40 overflow salvage (rank 4 + 3 -> 5, overflow 2).
	_key(ui, KEY_RIGHT)
	sb1 = _card_border(ui, 1)
	sb2 = _card_border(ui, 2)
	_check("lit EPIC card brightens to gold width 2",
		sb2.border_color.is_equal_approx(Color(1.8, 1.45, 0.35)) and sb2.border_width_left == 2, true)
	_check("unlit RARE card keeps cyan hue after highlight leaves",
		sb1.border_color.b > sb1.border_color.r and sb1.border_width_left == 1, true)
	var p2: RichTextLabel = ui._preview_labels[2]
	_check("EPIC rank-4 overflow preview names +40 salvage",
		"Overflow: +40 salvage" in p2.text, true)

	# Moving onto the bottom strip preserves rarity borders too.
	var guard := 0
	while ui.highlighted() != ui.decline_button() and guard < 12:
		_key(ui, KEY_DOWN)
		guard += 1
	_check("RARE card stays cyan when bottom strip is highlighted",
		_card_border(ui, 1).border_color.b > _card_border(ui, 1).border_color.r, true)
	_check("EPIC card stays gold when bottom strip is highlighted",
		_card_border(ui, 2).border_color.r > _card_border(ui, 2).border_color.b, true)
	r.free()
	await process_frame
	finished["rarity_borders_and_overflow_preview"] = true

func inline_recipe_badges_and_row_tags() -> void:
	var r := await _fresh_run()
	var ui := _ui(r)
	var mods := ModuleTable.by_id()
	var lo: Loadout = r.loadouts[r.local_slot]

	# Single-target badge (targets.size() == 1 -> no [ROW N] tag).
	var row0 := _row(r, &"packet", &"interval", &"fork_bomb")
	row0.vector.rank = 2
	row0.trigger.rank = 3
	row0.payloads[0].rank = 3
	lo.exploits = [row0]
	r._recompile()
	ui._on_cards([
		[mods[&"packet"], lo.legal_targets(mods[&"packet"]), OfferManager.Rarity.STANDARD],
	])
	var t_single := _card_texts(ui._cards[0])
	_check("single-target ready badge names fused weapon without [ROW N]",
		"FUSION READY: frag_packet()" in t_single and not ("[ROW" in t_single), true)

	# Multi-target badges (targets.size() > 1 -> includes 1-based [ROW N]).
	var ex0 := Exploit.new()
	ex0.place(mods[&"broadcast"])
	var ex1 := Exploit.new()
	ex1.vector = EquippedModule.new(mods[&"packet"], 3)
	ex1.trigger = EquippedModule.new(mods[&"interval"], 3)
	var ex2 := Exploit.new()
	ex2.place(mods[&"chain"])
	lo.exploits = [ex0, ex1, ex2]
	r._recompile()
	ui._on_cards([
		[mods[&"fork_bomb"], lo.legal_targets(mods[&"fork_bomb"]), OfferManager.Rarity.EPIC],
		[mods[&"fork_bomb"], lo.legal_targets(mods[&"fork_bomb"]), OfferManager.Rarity.STANDARD],
		[mods[&"on_hit"], lo.legal_targets(mods[&"on_hit"]), OfferManager.Rarity.STANDARD],
	])
	_check("multi-target EPIC ready badge includes [ROW 2]",
		"FUSION READY [ROW 2]: frag_packet()" in _card_texts(ui._cards[0]), true)
	_check("multi-target completes badge includes [ROW 2]",
		"COMPLETES [ROW 2]: frag_packet()" in _card_texts(ui._cards[1]), true)
	_check("multi-target progress badge includes [ROW 3]",
		"RECIPE 2/3 [ROW 3] -> arp_storm()" in _card_texts(ui._cards[2]), true)
	r.free()
	await process_frame
	finished["inline_recipe_badges_and_row_tags"] = true

func reroll_and_banish_navigation_and_paused_refresh() -> void:
	var r := await _fresh_run()
	var ui := _offer(r)
	await process_frame
	var ls: int = r.local_slot

	# Initial free reroll & banish labels (Operator passive grants +1 free reroll).
	var rr: Button = ui.reroll_button()
	var start_rerolls: int = int(r.offers.rerolls_left[ls])
	_check("reroll starts showing free charges",
		("Reroll (%d free)" % start_rerolls) in rr.text, true)
	_check("reroll starts enabled", rr.disabled, false)
	var bbtns: Array = ui.banish_buttons()
	_check("every regular card gets a Banish button",
		bbtns.size() == 3 and bbtns[0] != null and bbtns[1] != null and bbtns[2] != null, true)
	_check("Banish button shows remaining charges", "Banish (2)" in (bbtns[0] as Button).text, true)

	# Walk DOWN to card 0's Banish button and activate it via keyboard.
	var before_code: int = int(r.offers.open[ls]["contents"][0])
	var guard := 0
	while not ("Banish" in _label(ui)) and guard < 12:
		_key(ui, KEY_DOWN)
		guard += 1
	_check("down reaches card Banish button", "Banish" in _label(ui), true)
	_key(ui, KEY_ENTER)
	_check("banishing decrements banishes_left", r.offers.banishes_left[ls], 1)
	_check("banished code recorded", r.offers.is_banished(ls, before_code), true)
	_check("offer remains open with updated Banish (1) label",
		r.paused and "Banish (1)" in (ui.banish_buttons()[0] as Button).text, true)

	# Walk DOWN onto bottom strip -> Reroll -> RIGHT -> Decline -> LEFT -> Reroll.
	guard = 0
	while ui.highlighted() != ui.reroll_button() and guard < 12:
		_key(ui, KEY_DOWN)
		guard += 1
	_check("down past Banish lands on Reroll", ui.highlighted(), ui.reroll_button())
	_key(ui, KEY_RIGHT)
	_check("right on bottom strip moves to Decline", ui.highlighted(), ui.decline_button())
	_key(ui, KEY_LEFT)
	_check("left on bottom strip returns to Reroll", ui.highlighted(), ui.reroll_button())

	# Mouse hover parity on bottom strip and Banish.
	ui.decline_button().mouse_entered.emit()
	_check("mouse hover moves highlight to Decline", ui.highlighted(), ui.decline_button())
	(ui.banish_buttons()[1] as Button).mouse_entered.emit()
	_check("mouse hover moves highlight to card Banish", ui.highlighted(), ui.banish_buttons()[1])
	ui.reroll_button().mouse_entered.emit()
	_check("mouse hover moves highlight to Reroll", ui.highlighted(), ui.reroll_button())

	# Spend all free rerolls -> switches to paid salvage label.
	_key(ui, KEY_ENTER)
	_check("first free reroll decrements free charges",
		("Reroll (%d free)" % (start_rerolls - 1)) in ui.reroll_button().text, true)
	for _spent in range(1, start_rerolls):
		ui.reroll_button().mouse_entered.emit()
		_key(ui, KEY_ENTER)
	_check("exhausted free rerolls show 15 salvage cost",
		"Reroll (15 salvage)" in ui.reroll_button().text, true)

	# Live paused affordability refresh against spendable_salvage() (total minus banked watermark).
	_check("run is still paused while overlay is visible", r.paused and ui._overlay.visible, true)
	r.salvage = 20
	r._banked[ls][&"salvage"] = 10
	ui._process(1.0 / 60.0)
	_check("reroll disabled while spendable_salvage (10) < cost (15)",
		ui.reroll_button().disabled, true)
	r.salvage = 25
	ui._process(1.0 / 60.0)
	_check("reroll re-enables while paused when spendable_salvage reaches 15",
		ui.reroll_button().disabled, false)

	# Held fused card gets Banish; salvage card (-1) does not.
	var rec = RecipeTable.all()[0]
	var ex_f := Exploit.new()
	ex_f.vector = EquippedModule.new(rec.fused, 1)
	r.loadouts[ls].exploits = [ex_f]
	r._recompile()
	var fused_code: int = OfferManager.FUSED_BASE
	r.offers.open[ls] = OfferManager.make_row(
		OfferManager.OfferKind.LEVEL,
		PackedInt32Array([fused_code, OfferManager.SALVAGE_CODE, OfferManager.SALVAGE_CODE]),
		PackedInt32Array([0, 0, 0]),
		false)
	r.offers.open[ls]["seq"] = r.offers.allocate_seq(ls)
	r._emit_local_offer()
	_check("held fused card gets Banish button", ui.banish_buttons()[0] != null, true)
	_check("salvage card (-1) has no Banish button", ui.banish_buttons()[1] == null, true)

	# Zero banishes disables Banish button and keeps it out of highlight cycle.
	r.offers.banishes_left[ls] = 0
	ui._process(1.0 / 60.0)
	_check("Banish button disables at 0 charges", (ui.banish_buttons()[0] as Button).disabled, true)
	for k in 12:
		_key(ui, KEY_DOWN)
		if ui.highlighted() == ui.banish_buttons()[0]:
			_check("disabled Banish is never highlighted", false, true)
			break
	r.free()
	await process_frame
	finished["reroll_and_banish_navigation_and_paused_refresh"] = true

func fusion_decline_label_survives_highlight_and_resets() -> void:
	var r := await _fresh_run()
	var ui := _ui(r)
	var ls: int = r.local_slot
	var row0 := _row(r, &"packet", &"interval", &"fork_bomb")
	for em in row0.equipped():
		em.rank = Exploit.FUSION_MIN_RANK
	r.loadouts[ls].exploits = [row0]
	r._recompile()

	# Level-round fusion -> "Draft cards" base metadata survives highlight moves.
	r.pending_levels += 1
	r._open_round()
	await process_frame
	_check("level-round fusion is open", r.is_round_fusion_open(), true)
	_check("level-round fusion decline says Draft cards",
		"Draft cards" in ui.decline_button().text, true)
	_check("level-round fusion decline base metadata says Draft cards",
		"Draft cards" in String(ui.decline_button().get_meta("base", "")), true)
	_key(ui, KEY_DOWN)
	_check("highlighting decline keeps Draft cards label",
		ui.decline_button().text, ">Draft cards")
	_key(ui, KEY_UP)
	_check("unhighlighting decline keeps Draft cards label",
		ui.decline_button().text, " Draft cards")

	# Declining converts in-place into normal card draft -> resets base metadata.
	_key(ui, KEY_ESCAPE)
	await process_frame
	_check("normal card draft resets decline text",
		"Decline (+25 salvage)" in ui.decline_button().text, true)
	_check("normal card draft resets decline base metadata",
		"Decline (+25 salvage)" in String(ui.decline_button().get_meta("base", "")), true)
	ui.decline_button().mouse_entered.emit()
	_check("highlighting normal draft decline keeps Decline (+25 salvage)",
		ui.decline_button().text, ">Decline (+25 salvage)")

	# Close draft, then open a Blocks fusion (in_round == false) -> Decline (+25 salvage).
	_key(ui, KEY_ESCAPE)
	await process_frame
	r._block_payout(ls)
	await process_frame
	_check("block fusion is not a round fusion", r.is_round_fusion_open(), false)
	_check("block fusion decline says Decline (+25 salvage)",
		"Decline (+25 salvage)" in ui.decline_button().text, true)
	_key(ui, KEY_DOWN)
	_check("highlighting block fusion decline keeps Decline (+25 salvage)",
		ui.decline_button().text, ">Decline (+25 salvage)")
	r.free()
	await process_frame
	finished["fusion_decline_label_survives_highlight_and_resets"] = true

func recipe_panel_rank3_and_single_row_ready() -> void:
	var r := await _fresh_run()
	var ui := _ui(r)
	var ls: int = r.local_slot
	var mods := ModuleTable.by_id()
	var lo: Loadout = r.loadouts[ls]

	# Split-row rank-3 triple: marks [x][x][x] but MUST NOT show [READY].
	var e0 := Exploit.new(); e0.vector = EquippedModule.new(mods[&"packet"], Exploit.FUSION_MIN_RANK)
	var e1 := Exploit.new(); e1.trigger = EquippedModule.new(mods[&"interval"], Exploit.FUSION_MIN_RANK)
	var e2 := Exploit.new(); e2.payloads[0] = EquippedModule.new(mods[&"fork_bomb"], Exploit.FUSION_MIN_RANK)
	lo.exploits = [e0, e1, e2]
	r._recompile()
	var split_line := ""
	for line in ui.recipe_lines():
		if line.contains("frag_packet"):
			split_line = line
	_check("split-row rank-3 triple marks 3 constituents [x]", split_line.count("[x]"), 3)
	_check("split-row rank-3 triple never shows [READY]", "[READY]" in split_line, false)

	# Single-row rank-2 triple: marks [-][-][-] and no [READY].
	var assembled := _row(r, &"packet", &"interval", &"fork_bomb")
	for em in assembled.equipped():
		em.rank = Exploit.FUSION_MIN_RANK - 1
	lo.exploits = [assembled]
	r._recompile()
	var rank2_line := ""
	for line in ui.recipe_lines():
		if line.contains("frag_packet"):
			rank2_line = line
	_check("single-row rank-2 triple marks 0 [x] and 3 [-]",
		rank2_line.count("[x]") == 0 and rank2_line.count("[-]") == 3, true)
	_check("single-row rank-2 triple does not show [READY]", "[READY]" in rank2_line, false)

	# Single-row rank-3 triple: marks [x][x][x] AND shows [READY].
	for em in assembled.equipped():
		em.rank = Exploit.FUSION_MIN_RANK
	r._recompile()
	var ready_line := ""
	for line in ui.recipe_lines():
		if line.contains("frag_packet"):
			ready_line = line
	_check("single-row rank-3 triple marks 3 [x]", ready_line.count("[x]"), 3)
	_check("single-row rank-3 triple shows [READY]", "[READY]" in ready_line, true)
	r.free()
	await process_frame
	finished["recipe_panel_rank3_and_single_row_ready"] = true
