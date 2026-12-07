class_name SandboxDrawer extends PanelContainer

## The Test Bench drawer: live DPS, spawners, the program switcher and an
## instant five-row loadout editor, down the right edge between tally and radar.
##
## Every action goes through run._sandbox (SandboxController), which is solo-only
## and never reaches SaveGame. Mounted by ui.gd only when run.sandbox_mode.
##
## FOCUS. Space is both `skill` and `ui_accept`, and the arrows both move and
## walk focus, so a button that kept focus after a click would fire again on the
## next skill press. Nothing here is focusable until the drawer is ENGAGED
## (ui.gd: the recipes button; cancel releases). The mouse works either way.

const WIDTH := 332.0
const TOP := 128.0
## Ends above the radar (720 - 215); anything longer scrolls and follows focus.
const BODY_HEIGHT := 332.0
const FONT_SIZE := 11
const ROW_HEIGHT := 22.0
## [label, enemy id, count]
const WAVES := [
	["Daemon", &"daemon", 20],
	["Charger", &"sentinel", 8],
	["Ranged", &"probe", 8],
	["Miniboss", &"fork_bomb", 1],
]

var engaged := false
var expanded := true
var toggle_button: Button
var dps_label: Label
var reset_button: Button
var single_button: Button
var cluster_button: Button
var clear_button: Button
var wave_buttons: Array[Button] = []
var program_select: OptionButton
var row_buttons: Array[Button] = []
var module_select: OptionButton
var rank_select: OptionButton
var apply_button: Button
var fusion_select: OptionButton
var fuse_button: Button
var status_label: Label
## The exploit row the editor writes to.
var edit_row := 0

var _run: Node2D
var _scroll: ScrollContainer
var _focusables: Array[Control] = []
var _hint := "R"

func _init() -> void:
	theme = TerminalStyle.build_theme()
	var style := TerminalStyle.panel_style(TerminalStyle.DIM, Color(TerminalStyle.BG, 0.94))
	style.set_content_margin_all(6)
	add_theme_stylebox_override("panel", style)
	set_anchors_preset(Control.PRESET_TOP_RIGHT)
	grow_horizontal = Control.GROW_DIRECTION_BEGIN
	offset_left = -16.0 - WIDTH
	offset_right = -16.0
	offset_top = TOP
	offset_bottom = TOP

	var column := VBoxContainer.new()
	column.add_theme_constant_override("separation", 4)
	add_child(column)
	toggle_button = _button(column, "")
	toggle_button.pressed.connect(func(): set_expanded(not expanded))

	_scroll = ScrollContainer.new()
	_scroll.custom_minimum_size = Vector2(WIDTH - 12.0, BODY_HEIGHT)
	_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_scroll.follow_focus = true
	column.add_child(_scroll)
	var body := VBoxContainer.new()
	body.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	body.add_theme_constant_override("separation", 4)
	_scroll.add_child(body)

	var meter := _line(body)
	dps_label = _label(meter)
	dps_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	reset_button = _button(meter, "reset DPS")
	reset_button.size_flags_horizontal = Control.SIZE_SHRINK_END
	reset_button.pressed.connect(_reset_dps)

	var spawns := _line(body)
	single_button = _button(spawns, "dummy")
	single_button.pressed.connect(_spawn_dummies.bind(false))
	cluster_button = _button(spawns, "cluster 12")
	cluster_button.pressed.connect(_spawn_dummies.bind(true))
	clear_button = _button(spawns, "clear arena")
	clear_button.pressed.connect(_clear)

	var waves := _line(body)
	for wave in WAVES:
		var b := _button(waves, wave[0])
		b.tooltip_text = "spawn %d x %s" % [wave[2], wave[1]]
		b.pressed.connect(_spawn_wave.bind(wave[1], wave[2]))
		wave_buttons.append(b)

	program_select = _options(body)
	for i in ProgramTable.IDS.size():
		program_select.add_item("program: %s" % ProgramTable.NAMES[i])
	program_select.item_selected.connect(_switch_program)

	for i in Loadout.MAX_EXPLOITS:
		var b := _button(body, "")
		b.alignment = HORIZONTAL_ALIGNMENT_LEFT
		b.clip_text = true
		b.pressed.connect(_pick_row.bind(i))
		row_buttons.append(b)

	var editor := _line(body)
	module_select = _options(editor)
	for m in ModuleTable.all():
		module_select.add_item(m.display_name)
		module_select.set_item_metadata(module_select.item_count - 1, m.id)
	module_select.item_selected.connect(_pick_module)
	rank_select = _options(editor)
	rank_select.size_flags_horizontal = Control.SIZE_SHRINK_END
	rank_select.custom_minimum_size.x = 72.0
	apply_button = _button(editor, "set")
	apply_button.size_flags_horizontal = Control.SIZE_SHRINK_END
	apply_button.pressed.connect(_apply_module)
	_pick_module(0)

	var fusions := _line(body)
	fusion_select = _options(fusions)
	for recipe in RecipeTable.all():
		fusion_select.add_item(recipe.fused.display_name)
		fusion_select.set_item_metadata(fusion_select.item_count - 1, recipe.fused.id)
	fuse_button = _button(fusions, "fuse")
	fuse_button.size_flags_horizontal = Control.SIZE_SHRINK_END
	fuse_button.pressed.connect(_apply_fusion)

	status_label = _label(body)
	status_label.clip_text = true
	set_hint(_hint)

func bind(run: Node2D) -> void:
	_run = run
	_refresh()

## `key` is what ui.gd calls the engage button on the current device.
func set_hint(key: String) -> void:
	_hint = key
	toggle_button.text = "%s TEST BENCH   [%s] %s" % [
		"v" if expanded else ">", _hint, "release" if engaged else "focus"]

func set_expanded(on: bool) -> void:
	expanded = on
	_scroll.visible = on
	if not on:
		set_engaged(false)
	set_hint(_hint)
	reset_size()

func set_engaged(on: bool) -> void:
	engaged = on
	if on and not expanded:
		set_expanded(true)
	# Dropping to FOCUS_NONE also releases whichever of these holds focus.
	for c in _focusables:
		c.focus_mode = Control.FOCUS_ALL if on else Control.FOCUS_NONE
	set_hint(_hint)
	if on and is_inside_tree():
		single_button.grab_focus()

# ----------------------------------------------------------------- building ---

func _line(parent: Control) -> HBoxContainer:
	var h := HBoxContainer.new()
	h.add_theme_constant_override("separation", 4)
	parent.add_child(h)
	return h

func _label(parent: Control) -> Label:
	var l := Label.new()
	l.add_theme_font_size_override("font_size", FONT_SIZE)
	l.add_theme_color_override("font_color", TerminalStyle.FG)
	parent.add_child(l)
	return l

## The shared theme's boxes with tighter margins, so the editor fits the column.
func _style(c: Button, parent: Control) -> void:
	c.focus_mode = Control.FOCUS_NONE
	c.custom_minimum_size.y = ROW_HEIGHT
	c.add_theme_font_size_override("font_size", FONT_SIZE)
	for state in ["normal", "hover", "pressed", "focus", "disabled"]:
		var box: StyleBoxFlat = TerminalStyle.build_theme().get_stylebox(state, "Button").duplicate()
		box.set_content_margin_all(2)
		box.content_margin_left = 5
		box.content_margin_right = 5
		c.add_theme_stylebox_override(state, box)
	parent.add_child(c)
	_focusables.append(c)

func _button(parent: Control, text: String) -> Button:
	var b := Button.new()
	b.text = text
	b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_style(b, parent)
	return b

func _options(parent: Control) -> OptionButton:
	var o := OptionButton.new()
	# Otherwise the longest module name sets the drawer's width.
	o.fit_to_longest_item = false
	o.clip_text = true
	o.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_style(o, parent)
	o.get_popup().add_theme_font_size_override("font_size", FONT_SIZE)
	return o

# ------------------------------------------------------------------ actions ---

func _reset_dps() -> void:
	_run._sandbox.reset_dps()

func _spawn_dummies(cluster: bool) -> void:
	var n: int = _run._sandbox.spawn_dummies(_run, cluster)
	status_label.text = "%d dummies standing" % n

func _spawn_wave(id: StringName, count: int) -> void:
	var n: int = _run._sandbox.spawn_test_wave(_run, EnemyTable.index_of(id), count)
	status_label.text = "spawned %d x %s" % [n, id]

func _clear() -> void:
	_run._sandbox.clear_arena(_run)
	status_label.text = "arena cleared"

func _switch_program(index: int) -> void:
	var id: String = ProgramTable.IDS[index]
	var ok: bool = _run._sandbox.switch_program(_run, _run.local_slot, id)
	status_label.text = ("running %s" % id) if ok else "program refused"
	_refresh()

func _pick_row(row: int) -> void:
	edit_row = row
	_refresh()

## Rank 0 removes the module.
func _pick_module(index: int) -> void:
	var m: Module = ModuleTable.by_id()[module_select.get_item_metadata(index)]
	var keep := rank_select.selected if rank_select.item_count > 0 else 1
	rank_select.clear()
	rank_select.add_item("remove")
	for rank in range(1, m.max_rank + 1):
		rank_select.add_item("r%d" % rank)
	rank_select.select(clampi(keep, 0, m.max_rank))

func _apply_module() -> void:
	var id: StringName = module_select.get_item_metadata(module_select.selected)
	var ok: bool = _run._sandbox.set_slot_module(_run, _run.local_slot, edit_row,
		id, rank_select.selected)
	status_label.text = ("row %d updated" % (edit_row + 1)) if ok \
		else "refused: fused head, or nothing would auto-fire"
	_refresh()

func _apply_fusion() -> void:
	var id: StringName = fusion_select.get_item_metadata(fusion_select.selected)
	var ok: bool = _run._sandbox.apply_fusion(_run, _run.local_slot, edit_row, id)
	status_label.text = ("fused into row %d" % (edit_row + 1)) if ok \
		else "refused: would leave nothing auto-firing"
	_refresh()

# ------------------------------------------------------------------ readout ---

func _process(_dt: float) -> void:
	if is_visible_in_tree():
		_refresh()

func _refresh() -> void:
	if not is_instance_valid(_run) or _run._sandbox == null or _run.loadouts.is_empty():
		return
	var dps := "DPS (5s) %.1f   dummies %d" % [_run._sandbox.rolling_dps(),
		_run._sandbox.dummy_count()]
	if dps_label.text != dps:
		dps_label.text = dps
	var s: int = _run.local_slot
	var program := ProgramTable.index(_run._program[s])
	if program_select.selected != program:
		program_select.select(program)
	var lo: Loadout = _run.loadouts[s]
	for i in Loadout.MAX_EXPLOITS:
		var mods := PackedStringArray()
		if i < lo.exploits.size():
			for em in lo.exploits[i].equipped():
				mods.append("%s·%d" % [em.module.display_name, em.rank])
		var text := "%s %d  %s" % [">" if i == edit_row else " ", i + 1,
			" + ".join(mods) if not mods.is_empty() else "—"]
		if row_buttons[i].text != text:
			row_buttons[i].text = text
			row_buttons[i].tooltip_text = text
