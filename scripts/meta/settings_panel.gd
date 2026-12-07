class_name SettingsPanel extends Control

## The settings screen, shared by the shell and the in-run pause panel.
##
## An OVERLAY rather than rows in the shop column: that column already ran to
## roughly 505px in a 720px viewport before this pass, which is why
## test_meta_layout exists, and four more rows would have been exactly the
## overflow that suite was written to catch.
##
## Every write goes through SaveGame.set_pref, which clamps and rejects
## non-finite on the way in — the settings screen is the only thing that writes
## prefs, so a clamp here that disagreed with _sanitise would be the second copy
## of a table CLAUDE.md already warns about.
##
## The panel owns its own focus loop: every button names all four neighbours, so
## a D-pad cannot walk off it onto whatever the host left underneath. It does
## NOT handle cancel — both hosts already route that to close().

const FG := Color(0.55, 1.0, 0.72)
const DIM := Color(0.32, 0.58, 0.45)

## key, label, step. A toggle steps by its whole range, so it still goes through
## one numeric path. Two columns, because eleven rows in one run off a 720px
## viewport.
const ROWS := [
	["volume_master", "master volume", 0.1],
	["volume_sfx", "sfx volume", 0.1],
	["volume_music", "music volume", 0.1],
	["shake", "screen shake", 0.25],
	["damage_numbers", "damage numbers", 1.0],
	["fullscreen", "fullscreen", 1.0],
]

const COMFORT_ROWS := [
	["aim_mode", "aim mode", 1.0],
	["crt_intensity", "CRT intensity", 0.1],
	["flash_intensity", "hit-flash intensity", 0.1],
	["ally_fx_opacity", "co-op ally FX", 0.1],
	["show_radar", "show radar", 1.0],
]

const TOGGLES := ["damage_numbers", "fullscreen", "show_radar"]

signal closed

var _value_labels := {}
## Focus grid: [column][row] = [minus, plus]. A one-button row repeats itself.
var _grid: Array = [[], []]
var _back_btn: Button
var _reset_tips_btn: Button
var _footer: Label
var _prompt_device := -1

func _ready() -> void:
	# `set_anchors_and_offsets_preset`, not `set_anchors_preset`: called from
	# _ready, the latter leaves this Control 0x0 for good — the anchors read
	# 1,1 but the rect never resolves, re-anchoring later is a no-op, and the
	# scrim covers nothing, so the pause menu (or the shop) shows straight
	# through the settings screen. test_meta_layout and test_hud measure it.
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	theme = TerminalStyle.build_theme()
	visible = false

	# OPAQUE, and the shell's own background colour rather than black. This is
	# a modal over another menu — the pause panel and the shop column both stay
	# in the tree underneath it — so anything the scrim lets through is one
	# screen's text drawn across another's. The colour is the project's clear
	# colour, which is what the shell already paints; not a third literal.
	var scrim := ColorRect.new()
	scrim.set_anchors_preset(Control.PRESET_FULL_RECT)
	scrim.color = ProjectSettings.get_setting(
		"rendering/environment/defaults/default_clear_color")
	add_child(scrim)

	var col := VBoxContainer.new()
	col.position = Vector2(64, 96)
	col.add_theme_constant_override("separation", 12)
	add_child(col)

	col.add_child(_label("SETTINGS", 22, FG))
	col.add_child(_label("stored in save.json, applied immediately", 13, DIM))
	col.add_child(_spacer(10))

	var columns := HBoxContainer.new()
	columns.add_theme_constant_override("separation", 48)
	col.add_child(columns)
	var left := _column(columns, "AUDIO / DISPLAY")
	for r in ROWS:
		_add_row(left, 0, r)
	var right := _column(columns, "COMFORT / PLAY")
	for r in COMFORT_ROWS:
		_add_row(right, 1, r)
	_reset_tips_btn = _btn("")
	_reset_tips_btn.custom_minimum_size = Vector2(220, 30)
	_reset_tips_btn.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	_reset_tips_btn.pressed.connect(_reset_tips)
	right.add_child(_reset_tips_btn)
	_grid[1].append([_reset_tips_btn, _reset_tips_btn])

	col.add_child(_spacer(18))
	_back_btn = _btn("")
	_back_btn.custom_minimum_size = Vector2(220, 36)
	_back_btn.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	_back_btn.pressed.connect(close)
	col.add_child(_back_btn)
	_footer = _label("", 13, DIM)
	col.add_child(_footer)

	_wire_focus()
	_refresh()
	_refresh_prompts()
	apply()

func _column(parent: Control, heading: String) -> VBoxContainer:
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 12)
	v.add_child(_label(heading, 13, DIM))
	parent.add_child(v)
	return v

func _add_row(parent: Control, column: int, r: Array) -> void:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 10)
	var name_l := _label(r[1], 15, FG)
	name_l.custom_minimum_size = Vector2(200, 0)
	row.add_child(name_l)
	var down := _btn(" -  ")
	down.pressed.connect(_nudge.bind(r[0], -float(r[2])))
	row.add_child(down)
	var val := _label("", 15, FG)
	val.custom_minimum_size = Vector2(120, 0)
	val.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	row.add_child(val)
	_value_labels[r[0]] = val
	var up := _btn("  + ")
	up.pressed.connect(_nudge.bind(r[0], float(r[2])))
	row.add_child(up)
	parent.add_child(row)
	_grid[column].append([down, up])

## Up and down stay in a column and wrap through the back button; left and right
## cross between the two columns.
func _wire_focus() -> void:
	var order: Array[Button] = []
	for c in _grid.size():
		var column: Array = _grid[c]
		var other: Array = _grid[1 - c]
		for r in column.size():
			var minus: Button = column[r][0]
			var plus: Button = column[r][1]
			var across: Array = other[mini(r, other.size() - 1)]
			var above: Array = column[r - 1] if r > 0 else [_back_btn, _back_btn]
			var below: Array = column[r + 1] if r < column.size() - 1 \
				else [_back_btn, _back_btn]
			if minus == plus:
				_neighbours(minus, across[1] if c == 1 else minus, above[0],
					across[0] if c == 0 else minus, below[0])
				order.append(minus)
				continue
			_neighbours(minus, across[1] if c == 1 else minus, above[0], plus, below[0])
			_neighbours(plus, minus, above[1], across[0] if c == 0 else plus, below[1])
			order.append(minus)
			order.append(plus)
	_neighbours(_back_btn, _back_btn, _grid[0].back()[0], _reset_tips_btn,
		_grid[0][0][0])
	order.append(_back_btn)
	for i in order.size():
		var b := order[i]
		b.focus_next = b.get_path_to(order[(i + 1) % order.size()])
		b.focus_previous = b.get_path_to(order[(i - 1 + order.size()) % order.size()])

func _neighbours(b: Button, left: Button, top: Button, right: Button,
		bottom: Button) -> void:
	b.focus_neighbor_left = b.get_path_to(left)
	b.focus_neighbor_top = b.get_path_to(top)
	b.focus_neighbor_right = b.get_path_to(right)
	b.focus_neighbor_bottom = b.get_path_to(bottom)

func _label(t: String, size: int, c: Color) -> Label:
	var l := Label.new()
	l.text = t
	l.add_theme_font_size_override("font_size", size)
	l.add_theme_color_override("font_color", c)
	return l

func _spacer(h: int) -> Control:
	var s := Control.new()
	s.custom_minimum_size = Vector2(0, h)
	return s

func _btn(t: String) -> Button:
	var b := Button.new()
	b.text = t
	b.custom_minimum_size = Vector2(52, 30)
	return b

## Snapped, so ten steps of 0.1 down from 1.0 land on 0.0 rather than on a
## residue that leaves the CRT layer "on" at nothing.
func _nudge(key: String, delta: float) -> void:
	SaveGame.set_pref(key, snappedf(float(SaveGame.prefs()[key]) + delta, 0.01))
	SaveGame.save_state()
	_refresh()
	apply()

func _reset_tips() -> void:
	SaveGame.reset_tips()
	_reset_tips_btn.text = "  tips reset  "

func _refresh() -> void:
	var p := SaveGame.prefs()
	for key in _value_labels:
		var v := float(p[key])
		if key == "aim_mode":
			_value_labels[key].text = "auto-nearest" if v >= 0.5 else "manual"
		elif key in TOGGLES:
			_value_labels[key].text = "on" if v > 0.5 else "off"
		elif key == "shake":
			_value_labels[key].text = "off" if v <= 0.0 else "%.2fx" % v
		else:
			_value_labels[key].text = "%d%%" % int(round(v * 100.0))
	_reset_tips_btn.text = "  reset tips  "

func _refresh_prompts() -> void:
	_prompt_device = InputPrompts.device()
	_back_btn.text = "  back   [%s]  " % InputPrompts.label(&"cancel")
	_footer.text = InputPrompts.footer([[&"accept", "change"], [&"cancel", "back"]])

## The in-run host has no tracker of its own. Compares against what is on screen
## rather than trusting observe()'s return: another observer may have seen the
## event first. Never marks the event handled.
func _input(e: InputEvent) -> void:
	InputPrompts.observe(e,
		Input.get_joy_name(e.device) if InputPrompts.is_joy_event(e) else "")
	if visible and InputPrompts.device() != _prompt_device:
		_refresh_prompts()

## Push the audio and display prefs at the engine. The bus guard lives in
## sfx.gd, because a missing bus returns -1 and set_bus_volume_db(-1, x) errors
## on every press — and it emits ERROR:, not SCRIPT ERROR:, so the test runner
## would not see it.
func apply() -> void:
	var p := SaveGame.prefs()
	var sfx := load("res://scripts/audio/sfx.gd")
	sfx.apply_volume(float(p["volume_sfx"]))
	var music := load("res://scripts/audio/music.gd")
	music.apply_volume(float(p["volume_music"]))
	var master := AudioServer.get_bus_index("Master")
	if master >= 0:
		var lin := float(p["volume_master"])
		AudioServer.set_bus_mute(master, lin <= 0.0)
		AudioServer.set_bus_volume_db(master, linear_to_db(maxf(lin, 0.0001)))
	var crt := get_node_or_null("/root/CRTOverlay")
	if crt != null:
		crt.apply_intensity(float(p["crt_intensity"]))
	if DisplayServer.get_name() != "headless":
		var want_fs := float(p.get("fullscreen", 1.0)) > 0.5
		var cur_mode := DisplayServer.window_get_mode()
		var is_fs := cur_mode == DisplayServer.WINDOW_MODE_FULLSCREEN \
			or cur_mode == DisplayServer.WINDOW_MODE_EXCLUSIVE_FULLSCREEN
		if want_fs and not is_fs:
			DisplayServer.window_set_mode(DisplayServer.WINDOW_MODE_FULLSCREEN)
		elif not want_fs and is_fs:
			DisplayServer.window_set_mode(DisplayServer.WINDOW_MODE_WINDOWED)
			DisplayServer.window_set_size(Vector2i(1280, 720))

## Focus lands on back, as it does on every shell page: a stray second press
## leaves instead of changing a value.
func open() -> void:
	_refresh()
	_refresh_prompts()
	visible = true
	focus_default()

func focus_default() -> void:
	_back_btn.grab_focus()

func close() -> void:
	visible = false
	emit_signal("closed")
