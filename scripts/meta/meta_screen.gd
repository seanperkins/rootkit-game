extends Control

## The between-runs shell. A hub menu: start a run, continue (not yet), join
## the lobby, shop the permanent upgrades, or quit. The old single screen —
## shop, launches and lobby in one column — became three: what is permanent
## goes to the upgrades page, what is online goes to the multiplayer page, and
## the hub is just the six choices. Salvage banked by clearing a subnet is
## spent here, so the meta economy has somewhere to land.

const MusicScript = preload("res://scripts/audio/music.gd")
const SfxScript = preload("res://scripts/audio/sfx.gd")
const BusFxScript = preload("res://scripts/audio/bus_fx.gd")

const FG := Color(0.55, 1.0, 0.72)
## How many still-locked modules the shop lists before summarising the rest.
const UNLOCK_ROWS := 2
## Pixels per second a held up/down scrolls the codex, which holds no focusable
## rows for focus-following to walk.
const CODEX_SCROLL_SPEED := 600.0

const DIM := Color(0.32, 0.58, 0.45)
const HOT := Color(1.0, 0.72, 0.35)

## Every id here MUST exist in SaveGame._default()["buffs"]: _refresh indexes
## d["buffs"][id] directly with no .get, so a name present here and missing there
## crashes the shop on open.
const BUFFS := [
	[&"cpu_cycles",    "+CPU cycles",   "attack x1.04 per rank"],
	[&"draft_control", "Draft Control", "+1 Reroll (odd) / +1 Banish (even)"],
	[&"memory",        "+memory",       "integrity +8 per rank"],
	[&"firewall",      "+firewall",     "armor +0.6 per rank"],
	[&"encryption",    "+encryption",   "defense +6 per rank"],
	[&"bus_speed",     "+bus speed",    "move speed +6 per rank"],
	[&"addressing",    "+addressing",   "range x1.03 per rank"],
	[&"bandwidth",      "+bandwidth",     "pickup radius +6 per rank"],
	[&"overclock_xp",   "Overclock XP",   "+5% XP gain"],
	[&"branch_predict", "Branch Predict", "+2.5% crit chance"],
]

var _rows: Array = []
var _salvage: Label
var _status: Label
var _settings: Control

# ------------------------------------------------------------------ pages --
# _page_open is "" while the hub shows; otherwise exactly that page shows and
# the hub hides. Settings and the update modal sit ABOVE both as overlays.
var _hub: VBoxContainer
var _pages := {}
var _page_open := ""
var _version_label: Label
var _link_start_btn: Button
var _turbo_btn: Button
var _sec_btn: Button
var _codex_btn: Button
var _link_turbo_btn: Button
var _link_sec_btn: Button
var _codex_overlay: Control
var _codex_title: Label
var _codex_list: VBoxContainer
var _codex_back_btn: Button
var _codex_scroll: ScrollContainer
var _codex_hint: Label

# ------------------------------------------------------------------ gamepad --
var _hub_root: Control
var _test_bench_btn: Button
var _hint_label: Label
## The DeviceKind the prompts on screen were written for.
var _prompt_device := -1
## page name -> the hub button that opens it, where back returns focus.
var _page_buttons := {}
## modal -> whatever held focus when it opened.
var _return_focus := {}

# ------------------------------------------------------------------- link ---
#
# The co-op lobby. It owns the Transport until START, drains the session inbox
# every frame, and hands both to the run when the session starts — the run
# reparents the transport under itself, so the connection is never dropped and
# re-made between the lobby and play. No lobby open means the hub's start new
# run is solo.

var _link: VBoxContainer
var _name_edit: LineEdit
var _addr_edit: LineEdit
var _host_btn: Button
var _host_lan_btn: Button
var _code_label: Label
var _copy_btn: Button
## When a relay link that has not answered yet gives up (ticks msec), 0 = none.
var _link_deadline := 0
var _join_btn: Button
var _leave_btn: Button
var _start_btn: Button
var _players: Label
var _link_status: Label

# ----------------------------------------------------------------- update --
# On the menu, an update is loud: a scrimmed modal with install now / on quit
# (or move-to-/Applications when translocated) plus not-now. In a run the menu
# scene does not exist, so the HUD's version tag is the in-game signal.
var _update_modal: Control
## Set only by _on_update_ready — the single source the version tag and the
## modal both read, so a suite with no Updater autoload can still drive both
## by calling the handler directly, exactly as the real signal would.
var _update_available := false
var _update_body: Label
var _update_status: Label
var _update_now_btn: Button
var _update_quit_btn: Button
var _update_move_btn: Button
var _update_later_btn: Button
var _session: NetworkSession = null
var _transport: Transport = null
var _last_lobby_net_sig := ""
var _menu_music: AudioStreamPlayer
var _ui_sfx: Node
var _ui_ready := false

func _ready() -> void:
	BusFxScript.ensure_all()
	BusFxScript.set_music_cutoff(BusFxScript.MUSIC_CUTOFF_OPEN)
	MusicScript.apply_volume(float(SaveGame.prefs().get("volume_music", 0.5)))

	_ui_sfx = SfxScript.new()
	add_child(_ui_sfx)

	_menu_music = AudioStreamPlayer.new()
	_menu_music.bus = MusicScript.BUS
	var ambient := MusicScript.load_stem("res://audio/music/hub_ambient.ogg")
	if ambient != null:
		_menu_music.stream = ambient
	add_child(_menu_music)
	if _menu_music.stream != null:
		_menu_music.play()

	theme = TerminalStyle.build_theme()
	set_anchors_preset(Control.PRESET_FULL_RECT)
	var bg := ColorRect.new()
	bg.set_anchors_preset(Control.PRESET_FULL_RECT)
	bg.color = Color(0.016, 0.031, 0.027)
	add_child(bg)

	# Created here (not added yet) so _build_hub can bind its settings button
	# to a real object; added to the tree below, AFTER the hub and pages, so
	# it still draws on top of them once open() makes it visible.
	_settings = SettingsPanel.new()

	_build_hub()
	_build_version_label()
	_build_hint_label()
	_build_shop_page()
	_build_link_page()

	add_child(_settings)
	_build_codex_overlay()
	_build_update_modal()
	_wire_modals()
	_refresh_prompts()

	# Updater is the autoload, so it survives the menu -> run scene swap and
	# can apply-on-quit from inside a run. The menu re-enters this scene every
	# time a run ends, so guard the connections. Headless suites drive this
	# scene without a project main loop, so the autoload may simply not exist.
	if not OS.has_feature("headless"):
		var updater := get_node_or_null("/root/Updater")
		if updater != null and not updater.update_ready.is_connected(_on_update_ready):
			updater.update_ready.connect(_on_update_ready)
			updater.update_state.connect(_on_update_state)
			updater.update_failed.connect(_on_update_failed)
		# This menu may be the SECOND one this process (a run just ended): the
		# autoload kept whatever it found, so re-show it; a fresh process gets
		# the background check.
		if updater != null and not updater.available.is_empty():
			_on_update_ready(updater.available)
		elif updater != null:
			updater.begin_check()

	_refresh()
	_ui_ready = true

## The hub: a centred column of the six entries. Continue Run is disabled until
## mid-run state can actually be saved — sessions are seeded and deterministic,
## but no checkpoint exists, so a "continue" would be a new run with a borrowed
## title.
var _program_select: OptionButton
var _program_detail: Label

func _play_ui(id: String) -> void:
	if _ui_sfx != null:
		_ui_sfx.play_ui(id)

func _wire_button_sfx(btn: BaseButton, include_click: bool = true) -> void:
	if btn == null:
		return
	btn.focus_entered.connect(func() -> void:
		if _ui_ready:
			_play_ui("ui_hover"))
	btn.mouse_entered.connect(func() -> void:
		if _ui_ready and not btn.disabled:
			_play_ui("ui_hover"))
	if include_click:
		btn.pressed.connect(func() -> void: _play_ui("ui_click"))

func _stop_menu_music() -> void:
	if _menu_music != null and _menu_music.playing:
		_menu_music.stop()

func _select_program(index: int) -> void:
	SaveGame.set_string_pref("program", ProgramTable.IDS[index])
	SaveGame.save_state()
	_program_detail.text = ProgramTable.DETAILS[index]
	_play_ui("ui_click")

func _build_hub() -> void:
	var centre := CenterContainer.new()
	centre.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(centre)
	_hub_root = centre
	_hub = VBoxContainer.new()
	_hub.add_theme_constant_override("separation", 8)
	centre.add_child(_hub)

	var title := _label("ROOTKIT", 30, FG)
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_hub.add_child(title)
	var sub := _label("rogue process // corporate network // subnet 01", 14, DIM)
	sub.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_hub.add_child(sub)
	_hub.add_child(_spacer(4))
	_program_select = OptionButton.new()
	for name in ProgramTable.NAMES:
		_program_select.add_item("STARTING PROGRAM / " + name)
	var pi := ProgramTable.index(SaveGame.string_pref("program"))
	_program_select.select(pi)
	_program_select.item_selected.connect(_select_program)
	_wire_button_sfx(_program_select)
	_hub.add_child(_program_select)
	_program_detail = _label(ProgramTable.DETAILS[pi], 14, FG)
	_hub.add_child(_program_detail)

	var mode_row := HBoxContainer.new()
	mode_row.add_theme_constant_override("separation", 10)
	_hub.add_child(mode_row)
	_turbo_btn = Button.new()
	_turbo_btn.custom_minimum_size = Vector2(185, 34)
	_turbo_btn.pressed.connect(_toggle_turbo)
	_wire_button_sfx(_turbo_btn)
	mode_row.add_child(_turbo_btn)
	_sec_btn = Button.new()
	_sec_btn.custom_minimum_size = Vector2(185, 34)
	_sec_btn.pressed.connect(_cycle_security)
	_wire_button_sfx(_sec_btn)
	mode_row.add_child(_sec_btn)

	_start_btn = _menu_button("start new run")
	_start_btn.pressed.connect(_start)
	_hub.add_child(_start_btn)

	var continue_btn := _menu_button("continue run")
	continue_btn.disabled = true
	# Permanently disabled, so a D-pad skips it rather than stopping on it.
	continue_btn.focus_mode = Control.FOCUS_NONE
	continue_btn.tooltip_text = "no saved run - mid-run checkpoints do not exist yet"
	_hub.add_child(continue_btn)

	var multi_btn := _menu_button("multiplayer")
	multi_btn.pressed.connect(_open_page.bind("multiplayer"))
	_hub.add_child(multi_btn)
	_page_buttons["multiplayer"] = multi_btn

	var shop_btn := _menu_button("upgrades")
	shop_btn.pressed.connect(_open_page.bind("upgrades"))
	_hub.add_child(shop_btn)
	_page_buttons["upgrades"] = shop_btn

	_codex_btn = _menu_button("CODEX (0/%d)" % RecipeTable.all().size())
	_codex_btn.pressed.connect(_open_codex)
	_hub.add_child(_codex_btn)

	_test_bench_btn = _menu_button("TEST BENCH")
	_test_bench_btn.tooltip_text = "solo sandbox: try builds against targets"
	_test_bench_btn.pressed.connect(_start_test_bench)
	_hub.add_child(_test_bench_btn)

	var settings_btn := _menu_button("settings")
	settings_btn.pressed.connect(_settings.open)
	_hub.add_child(settings_btn)

	var exit_btn := _menu_button("exit")
	exit_btn.pressed.connect(_quit)
	_hub.add_child(exit_btn)

	_wire_rows([[_program_select], [_turbo_btn, _sec_btn], [_start_btn],
		[multi_btn], [shop_btn], [_codex_btn], [_test_bench_btn], [settings_btn],
		[exit_btn]])
	_start_btn.grab_focus()

## Lower right on every menu view. A pending update lights the [update
## available] tag next to it — the modal is the loud path while the player is
## on the menu; the tag is what a dismissed modal leaves behind.
func _build_version_label() -> void:
	_version_label = _label("v%s" % _build_display(), 13, DIM)
	_version_label.set_anchors_preset(Control.PRESET_BOTTOM_RIGHT)
	_version_label.offset_left = -220
	_version_label.offset_top = -42
	_version_label.offset_right = -20
	_version_label.offset_bottom = -12
	_version_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	add_child(_version_label)
	_refresh_version_tag()

func _refresh_version_tag() -> void:
	_version_label.text = "v%s%s" % [_build_display(),
		"  [update available]" if _update_available else ""]

## Lower left: what accept and cancel are called on the device in hand. Built
## before the pages so every opaque overlay covers it.
func _build_hint_label() -> void:
	_hint_label = _label("", 13, DIM)
	_hint_label.set_anchors_preset(Control.PRESET_BOTTOM_LEFT)
	_hint_label.offset_left = 20
	_hint_label.offset_top = -42
	_hint_label.offset_right = 420
	_hint_label.offset_bottom = -12
	add_child(_hint_label)

func _refresh_prompts() -> void:
	_prompt_device = InputPrompts.device()
	var pairs := [[&"accept", "select"]]
	if _page_open != "":
		pairs.append([&"cancel", "back"])
	_hint_label.text = InputPrompts.footer(pairs)
	_codex_hint.text = "up/down  scroll   " + InputPrompts.hint(&"cancel", "back")

## Rows of controls, top to bottom: left and right walk a row, up and down move
## between rows and wrap. Explicit, because the engine's geometric search prefers
## an 8px gap below to a 10px gap beside and strands buttons that share a row.
## A hidden neighbour is skipped: the engine follows its same-side neighbour.
func _wire_rows(rows: Array) -> void:
	var n := rows.size()
	for r in n:
		var row: Array = rows[r]
		var above: Array = rows[(r - 1 + n) % n]
		var below: Array = rows[(r + 1) % n]
		for i in row.size():
			var c: Control = row[i]
			c.focus_neighbor_left = c.get_path_to(row[maxi(i - 1, 0)])
			c.focus_neighbor_right = c.get_path_to(row[mini(i + 1, row.size() - 1)])
			c.focus_neighbor_top = c.get_path_to(above[mini(i, above.size() - 1)])
			c.focus_neighbor_bottom = c.get_path_to(below[mini(i, below.size() - 1)])

## The shop: salvage, permanent upgrades, unlocks. No launch button — starting
## is the hub's job.
func _build_shop_page() -> void:
	var page := VBoxContainer.new()
	page.position = Vector2(64, 52)
	page.add_theme_constant_override("separation", 10)
	page.visible = false
	_pages["upgrades"] = page
	add_child(page)

	var back := _menu_button("back")
	back.custom_minimum_size = Vector2(220, 36)
	back.add_theme_font_size_override("font_size", 15)
	back.pressed.connect(_back)
	page.add_child(back)
	page.add_child(_spacer(10))

	_salvage = _label("", 18, HOT)
	page.add_child(_salvage)
	page.add_child(_spacer(6))
	page.add_child(_label("UPGRADES  ::  permanent, applied at run start", 13, DIM))
	page.add_child(_spacer(4))

	# Eight rows at 40px each is 320px of a column, so the rows scroll and the
	# page does not. The explicit height is load-bearing: an unbounded
	# ScrollContainer adopts its content's minimum height and would push the
	# back button (or the whole page) off-screen. test_meta_layout measures a
	# page that fits the viewport rather than trusting the number.
	var scroll := ScrollContainer.new()
	scroll.custom_minimum_size = Vector2(680, 240)
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.follow_focus = true
	page.add_child(scroll)

	var rows := VBoxContainer.new()
	rows.add_theme_constant_override("separation", 10)
	scroll.add_child(rows)

	for b in BUFFS:
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", 12)
		var name_l := _label("", 15, FG)
		name_l.custom_minimum_size = Vector2(230, 0)
		var desc_l := _label(b[2], 13, DIM)
		desc_l.custom_minimum_size = Vector2(240, 0)
		var buy := Button.new()
		buy.custom_minimum_size = Vector2(150, 30)
		buy.pressed.connect(_buy.bind(b[0]))
		_wire_button_sfx(buy, false)
		row.add_child(name_l)
		row.add_child(desc_l)
		row.add_child(buy)
		rows.add_child(row)
		_rows.append({"id": b[0], "label": b[1], "name": name_l, "buy": buy})

	# An unaffordable (disabled) row stays in the walk: the pad has to be able
	# to scroll down and read it.
	var chain: Array = [[back]]
	for r in _rows:
		chain.append([r["buy"]])
	_wire_rows(chain)

	page.add_child(_spacer(14))
	page.add_child(_label("UNLOCKS  ::  earned in-run, banked on a clear", 13, DIM))
	_status = _label("", 13, DIM)
	page.add_child(_status)

## The multiplayer page: the lobby content that used to sit beside the shop,
## plus its own start-session button, plus a way back.
func _build_link_page() -> void:
	var page := VBoxContainer.new()
	page.position = Vector2(64, 52)
	page.add_theme_constant_override("separation", 8)
	page.visible = false
	_pages["multiplayer"] = page
	add_child(page)

	var back := _menu_button("back")
	back.custom_minimum_size = Vector2(220, 36)
	back.add_theme_font_size_override("font_size", 15)
	back.pressed.connect(_back)
	page.add_child(back)
	page.add_child(_spacer(10))

	_link = VBoxContainer.new()
	_link.add_theme_constant_override("separation", 8)
	page.add_child(_link)
	_link.add_child(_label("LINK  ::  online co-op", 14, DIM))
	_link.add_child(_spacer(6))

	_link.add_child(_label("handle", 12, DIM))
	_name_edit = LineEdit.new()
	_name_edit.custom_minimum_size = Vector2(300, 30)
	_name_edit.max_length = SessionRules.NAME_MAX
	_name_edit.text = SaveGame.string_pref("display_name")
	_name_edit.placeholder_text = "display name"
	_link.add_child(_name_edit)

	_link.add_child(_label("room code or address", 12, DIM))
	_addr_edit = LineEdit.new()
	_addr_edit.custom_minimum_size = Vector2(300, 30)
	_addr_edit.max_length = SessionRules.ADDRESS_MAX
	_addr_edit.text = SaveGame.string_pref("last_address")
	_addr_edit.placeholder_text = "room code or address"
	_link.add_child(_addr_edit)

	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 10)
	_link.add_child(row)
	_host_btn = Button.new()
	_host_btn.text = "  host  "
	_host_btn.custom_minimum_size = Vector2(120, 34)
	_host_btn.pressed.connect(_host)
	_wire_button_sfx(_host_btn)
	row.add_child(_host_btn)
	_host_lan_btn = Button.new()
	_host_lan_btn.text = "  host LAN  "
	_host_lan_btn.custom_minimum_size = Vector2(120, 34)
	_host_lan_btn.pressed.connect(_host_lan)
	_wire_button_sfx(_host_lan_btn)
	row.add_child(_host_lan_btn)
	_join_btn = Button.new()
	_join_btn.text = "  join  "
	_join_btn.custom_minimum_size = Vector2(120, 34)
	_join_btn.pressed.connect(_join)
	_wire_button_sfx(_join_btn)
	row.add_child(_join_btn)
	_leave_btn = Button.new()
	_leave_btn.text = "  leave  "
	_leave_btn.custom_minimum_size = Vector2(120, 34)
	_leave_btn.pressed.connect(_leave)
	_wire_button_sfx(_leave_btn)
	_leave_btn.disabled = true
	row.add_child(_leave_btn)

	_link.add_child(_spacer(6))
	_link.add_child(_label("players", 12, DIM))
	_players = _label("", 14, FG)
	_players.custom_minimum_size = Vector2(440, 0)
	_link.add_child(_players)
	_link_status = _label("no link - the hub's start new run runs solo", 13, DIM)
	_link_status.custom_minimum_size = Vector2(440, 0)
	_link_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_link.add_child(_link_status)

	# The room code, large enough to read aloud, with a copy button; both
	# empty until the relay answers a host.
	_code_label = _label("", 22, FG)
	_link.add_child(_code_label)
	_copy_btn = Button.new()
	_copy_btn.text = "  copy code  "
	_copy_btn.custom_minimum_size = Vector2(120, 30)
	_copy_btn.visible = false
	_copy_btn.pressed.connect(func(): DisplayServer.clipboard_set(_transport.code if _transport != null else ""))
	_wire_button_sfx(_copy_btn)
	_link.add_child(_copy_btn)

	# Lobby run modifiers: host sets Turbo and Security Level before START;
	# clients see the host's frozen values and cannot edit them.
	var link_mode_row := HBoxContainer.new()
	link_mode_row.add_theme_constant_override("separation", 10)
	_link.add_child(link_mode_row)
	_link_turbo_btn = Button.new()
	_link_turbo_btn.custom_minimum_size = Vector2(185, 32)
	_link_turbo_btn.pressed.connect(_toggle_turbo)
	_wire_button_sfx(_link_turbo_btn)
	link_mode_row.add_child(_link_turbo_btn)
	_link_sec_btn = Button.new()
	_link_sec_btn.custom_minimum_size = Vector2(185, 32)
	_link_sec_btn.pressed.connect(_cycle_security)
	_wire_button_sfx(_link_sec_btn)
	link_mode_row.add_child(_link_sec_btn)

	# The lobby's own start, for a host about to go; solo runs start from the
	# hub. A client waits for the host, so the button is disabled in
	# _set_link_buttons.
	var start_row := HBoxContainer.new()
	start_row.add_theme_constant_override("separation", 12)
	_link.add_child(start_row)
	_link_start_btn = _menu_button("start session")
	_link_start_btn.pressed.connect(_start)
	start_row.add_child(_link_start_btn)

	_wire_rows([[back], [_name_edit], [_addr_edit],
		[_host_btn, _host_lan_btn, _join_btn, _leave_btn], [_copy_btn],
		[_link_turbo_btn, _link_sec_btn], [_link_start_btn]])

func _build_codex_overlay() -> void:
	_codex_overlay = Control.new()
	_codex_overlay.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_codex_overlay.visible = false
	add_child(_codex_overlay)
	var scrim := ColorRect.new()
	scrim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	scrim.color = ProjectSettings.get_setting(
		"rendering/environment/defaults/default_clear_color")
	_codex_overlay.add_child(scrim)
	var centre := CenterContainer.new()
	centre.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_codex_overlay.add_child(centre)
	var panel := VBoxContainer.new()
	panel.add_theme_constant_override("separation", 10)
	centre.add_child(panel)

	var header := HBoxContainer.new()
	header.add_theme_constant_override("separation", 16)
	panel.add_child(header)
	_codex_title = _label("FUSION CODEX", 18, HOT)
	_codex_title.custom_minimum_size = Vector2(780, 0)
	header.add_child(_codex_title)
	_codex_back_btn = Button.new()
	_codex_back_btn.text = "  back  "
	_codex_back_btn.custom_minimum_size = Vector2(140, 34)
	_codex_back_btn.pressed.connect(_close_codex)
	_wire_button_sfx(_codex_back_btn)
	header.add_child(_codex_back_btn)

	var scroll := ScrollContainer.new()
	scroll.custom_minimum_size = Vector2(960, 520)
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	panel.add_child(scroll)
	_codex_scroll = scroll
	_codex_list = VBoxContainer.new()
	_codex_list.add_theme_constant_override("separation", 6)
	scroll.add_child(_codex_list)
	_codex_hint = _label("", 13, DIM)
	panel.add_child(_codex_hint)

func _open_codex() -> void:
	_refresh_codex()
	_codex_overlay.visible = true
	_codex_back_btn.grab_focus()

func _close_codex() -> void:
	_codex_overlay.visible = false
	if _hub.visible and _codex_btn != null:
		_codex_btn.grab_focus()

func _format_fusion_stats(stats: Dictionary) -> String:
	var parts := []
	if stats.has(&"damage"):
		parts.append("dmg %.1f" % float(stats[&"damage"]))
	if stats.has(&"cooldown"):
		parts.append("cd %.2fs" % float(stats[&"cooldown"]))
	if stats.has(&"radius"):
		parts.append("rad %.0f" % float(stats[&"radius"]))
	if stats.has(&"pierce"):
		parts.append("pierce %d" % int(stats[&"pierce"]))
	if stats.has(&"chain_count"):
		parts.append("chain %d" % int(stats[&"chain_count"]))
	if stats.has(&"corruption"):
		parts.append("corrupt %.1f" % float(stats[&"corruption"]))
	if stats.has(&"slow_amount"):
		parts.append("slow %d%%" % roundi(float(stats[&"slow_amount"]) * 100.0))
	if stats.has(&"shield"):
		parts.append("shield %.0f" % float(stats[&"shield"]))
	if stats.has(&"burst"):
		parts.append("burst %d" % int(stats[&"burst"]))
	if stats.has(&"split_count"):
		parts.append("split %d" % int(stats[&"split_count"]))
	if stats.has(&"orbit_count"):
		parts.append("orbit %d" % int(stats[&"orbit_count"]))
	return " | ".join(parts)

func _refresh_codex() -> void:
	var recipes := RecipeTable.all()
	var discovered := SaveGame.discovered_fusions()
	if _codex_btn != null:
		_codex_btn.text = "  CODEX (%d/%d)  " % [discovered.size(), recipes.size()]
	if _codex_title != null:
		_codex_title.text = "FUSION CODEX  ::  %d / %d DISCOVERED" % [
			discovered.size(), recipes.size()]
	if _codex_list == null:
		return
	for c in _codex_list.get_children():
		_codex_list.remove_child(c)
		c.queue_free()
	for r in recipes:
		var unlocked := String(r.fused.id) in discovered
		var line := ""
		if unlocked:
			line = "[X] %-18s  %s + %s + %s   ::   %s" % [
				r.fused.display_name,
				String(r.vector_id), String(r.trigger_id), String(r.payload_id),
				_format_fusion_stats(r.fused.stats)]
		else:
			line = "[ ] ??? [LOCKED]       hint: %s + ??? + ???" % String(r.vector_id)
		var lbl := _label(line, 13, FG if unlocked else DIM)
		lbl.custom_minimum_size = Vector2(940, 0)
		lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		_codex_list.add_child(lbl)

## The update modal: a scrimmed panel over the menu. On the MENU an update is
## loud — a pending version is game-changing enough to interrupt the hub. In a
## run the modal does not exist (the menu scene is gone); the HUD's version
## tag is the in-game signal instead.
func _build_update_modal() -> void:
	_update_modal = Control.new()
	_update_modal.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_update_modal.visible = false
	add_child(_update_modal)
	var scrim := ColorRect.new()
	scrim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	# OPAQUE, and the shell's own background colour rather than a translucent
	# black: the hub stays in the tree underneath (page-switch precedent), so
	# anything the scrim lets through is hub text drawn across the modal —
	# exactly the bug settings_panel.gd's own scrim comment warns about.
	scrim.color = ProjectSettings.get_setting(
		"rendering/environment/defaults/default_clear_color")
	_update_modal.add_child(scrim)
	var centre := CenterContainer.new()
	centre.set_anchors_preset(Control.PRESET_FULL_RECT)
	_update_modal.add_child(centre)
	var panel := VBoxContainer.new()
	panel.add_theme_constant_override("separation", 12)
	centre.add_child(panel)
	var title := _label("UPDATE AVAILABLE", 20, HOT)
	panel.add_child(title)
	_update_body = _label("", 15, FG)
	_update_body.custom_minimum_size = Vector2(540, 0)
	_update_body.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	panel.add_child(_update_body)
	_update_status = _label("", 13, DIM)
	_update_status.custom_minimum_size = Vector2(540, 22)
	_update_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	panel.add_child(_update_status)
	panel.add_child(_spacer(6))

	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 10)
	panel.add_child(row)
	_update_now_btn = Button.new()
	_update_now_btn.text = "  install & restart  "
	_update_now_btn.custom_minimum_size = Vector2(170, 36)
	_update_now_btn.pressed.connect(_install_now)
	_wire_button_sfx(_update_now_btn)
	row.add_child(_update_now_btn)
	_update_quit_btn = Button.new()
	_update_quit_btn.text = "  apply on quit  "
	_update_quit_btn.custom_minimum_size = Vector2(150, 36)
	_update_quit_btn.pressed.connect(_install_on_quit)
	_wire_button_sfx(_update_quit_btn)
	row.add_child(_update_quit_btn)
	_update_move_btn = Button.new()
	_update_move_btn.text = "  move to /Applications  "
	_update_move_btn.custom_minimum_size = Vector2(200, 36)
	_update_move_btn.pressed.connect(_move_to_applications)
	_wire_button_sfx(_update_move_btn)
	row.add_child(_update_move_btn)
	var later := Button.new()
	later.text = "  not now  "
	later.custom_minimum_size = Vector2(120, 36)
	later.pressed.connect(func() -> void: _update_modal.visible = false)
	_wire_button_sfx(later)
	row.add_child(later)
	_update_later_btn = later
	_wire_rows([[_update_now_btn, _update_quit_btn, _update_move_btn, later]])

## The three overlays, topmost first: draw order, and the order cancel peels.
func _modals() -> Array[Control]:
	return [_update_modal, _codex_overlay, _settings]

func _top_modal() -> Control:
	for m in _modals():
		if m.visible:
			return m
	return null

func _wire_modals() -> void:
	for m in _modals():
		m.visibility_changed.connect(_on_modal_visibility.bind(m))

## A modal leaves the hub and pages in the tree underneath it, and a D-pad focus
## search does not care what covers a button: switch focus off everywhere below
## the top modal, then hand focus back where it came from when the modal closes.
func _on_modal_visibility(modal: Control) -> void:
	if modal.visible:
		_return_focus[modal] = get_viewport().gui_get_focus_owner()
	var top := _top_modal()
	var layers: Array[Control] = [_hub_root, _pages["upgrades"],
		_pages["multiplayer"]]
	layers.append_array(_modals())
	for layer in layers:
		layer.focus_behavior_recursive = Control.FOCUS_BEHAVIOR_INHERITED \
			if top == null or layer == top else Control.FOCUS_BEHAVIOR_DISABLED
	var back_to: Variant = _return_focus.get(modal)
	if not modal.visible and is_instance_valid(back_to) \
			and (back_to as Control).is_visible_in_tree() \
			and (top == null or top.is_ancestor_of(back_to)):
		(back_to as Control).grab_focus()
	else:
		_default_focus()

func _default_focus() -> void:
	var top := _top_modal()
	if top == null:
		if _page_open != "":
			_pages[_page_open].get_child(0).grab_focus()
		else:
			_start_btn.grab_focus()
	elif top == _update_modal:
		# "not now", never install: the modal arrives on its own, and a press
		# already on its way must not restart the game.
		_update_later_btn.grab_focus()
	elif top == _codex_overlay:
		_codex_back_btn.grab_focus()
	else:
		_settings.focus_default()

## Page switching: one page visible at a time, the hub otherwise. The back
## button is always each page's first child (see _build_shop_page /
## _build_link_page) - focusing it means a keyboard or gamepad player who
## never touches the mouse can still leave, and gives confirm/ui_accept
## something on the page to land on at all.
func _open_page(name: String) -> void:
	_page_open = name
	_hub.visible = false
	for p in _pages:
		_pages[p].visible = (p == name)
	_pages[name].get_child(0).grab_focus()
	_refresh_prompts()

func _back() -> void:
	var from: Button = _page_buttons.get(_page_open, _start_btn)
	_page_open = ""
	for p in _pages:
		_pages[p].visible = false
	_hub.visible = true
	from.grab_focus()
	_refresh_prompts()

func _quit() -> void:
	# A pending apply-on-quit update must run even when the exit is a menu
	# button rather than the window close control — the updater hooks
	# WM_CLOSE_REQUEST, not SceneTree quitting on its own.
	get_tree().root.propagate_notification(Node.NOTIFICATION_WM_CLOSE_REQUEST)
	get_tree().quit()

func _menu_button(text: String) -> Button:
	var b := Button.new()
	b.text = "  %s  " % text
	b.custom_minimum_size = Vector2(380, 40)
	b.add_theme_font_size_override("font_size", 16)
	_wire_button_sfx(b)
	return b

func _selected_turbo() -> bool:
	return float(SaveGame.prefs().get("turbo", 0.0)) >= 0.5

func _selected_security() -> int:
	return clampi(int(round(float(SaveGame.prefs().get("security_level", 0.0)))),
		0, SaveGame.max_security())

func _toggle_turbo() -> void:
	if _session != null and _session.role == NetworkSession.Role.CLIENT:
		return
	var next := not _selected_turbo()
	SaveGame.set_pref("turbo", 1.0 if next else 0.0)
	SaveGame.save_state()
	if _session != null and _session.role == NetworkSession.Role.HOST:
		_session.lobby_turbo = next
		if _transport != null:
			_broadcast_welcome(-1)
	_refresh_mode_controls()

func _select_security(level: int) -> void:
	if _session != null and _session.role == NetworkSession.Role.CLIENT:
		return
	var clamped := clampi(level, 0, SaveGame.max_security())
	SaveGame.set_pref("security_level", float(clamped))
	SaveGame.save_state()
	if _session != null and _session.role == NetworkSession.Role.HOST:
		_session.lobby_security = clamped
		if _transport != null:
			_broadcast_welcome(-1)
	_refresh_mode_controls()

func _cycle_security() -> void:
	var cap := SaveGame.max_security()
	if cap <= 0:
		_select_security(0)
		return
	_select_security((_selected_security() + 1) % (cap + 1))

func _refresh_mode_controls() -> void:
	var is_client := _session != null and _session.role == NetworkSession.Role.CLIENT
	var turbo := _session.lobby_turbo if is_client else _selected_turbo()
	var sec := _session.lobby_security if is_client else _selected_security()
	var max_sec := SaveGame.max_security()
	var turbo_text := "TURBO: ON (3m)" if turbo else "TURBO: OFF (5m)"
	var sec_text := "SEC %d" % sec if max_sec <= 0 else "SEC %d / %d" % [sec, max_sec]
	var sec_tip := "Win a run to unlock Security Level 1" if max_sec <= 0 \
		else "Cycle Security Level (0..%d)" % max_sec
	for btn in [_turbo_btn, _link_turbo_btn]:
		if btn != null:
			btn.text = turbo_text
			btn.disabled = is_client
	for btn in [_sec_btn, _link_sec_btn]:
		if btn != null:
			btn.text = sec_text
			btn.tooltip_text = sec_tip
			btn.disabled = is_client or max_sec <= 0

func _solo_descriptor() -> Dictionary:
	var rng := RandomNumberGenerator.new()
	rng.randomize()
	return NetworkSession.validate_descriptor(
		NetworkSession.solo_descriptor(_profile(), rng.randi(), _build(),
			_selected_turbo(), _selected_security()))

## Six characters from the code alphabet route through the relay; anything
## else is a direct address.
func _wants_relay(text: String) -> bool:
	return RelayFrame.is_code(text)

## One extra tick of input delay for the hop through the relay.
func _delay_for(relay: bool) -> int:
	return SessionRules.RELAY_DELAY if relay else SessionRules.DEFAULT_DELAY

## Whatever the fields say, as the save will keep it: sanitised on write.
func _profile() -> Dictionary:
	SaveGame.set_string_pref("display_name", _name_edit.text)
	SaveGame.set_string_pref("last_address", _addr_edit.text)
	SaveGame.save_state()
	return {"slot": 0, "name": SaveGame.string_pref("display_name"),
		"counters": SaveGame.session_counters(), "program": SaveGame.string_pref("program")}

## The update modal's actions. The player is on the menu when they press
## these — a session is never interrupted; apply happens either right away
## (spawn helper, restart) or at the next quit (the autoload's close hook).
func _install_now() -> void:
	_update_now_btn.disabled = true
	_update_quit_btn.disabled = true
	Updater.install_now()

func _install_on_quit() -> void:
	_update_now_btn.disabled = true
	_update_quit_btn.disabled = true
	Updater.install_on_quit()

## A quarantined zip-launched app runs from a randomized read-only mount; the
## update can only swap the bundle where it lives after the player moves it.
## /Applications needs admin for this, hence the osascript prompt.
func _move_to_applications() -> void:
	var exe := OS.get_executable_path()
	var idx := exe.find("ROOTKIT.app")
	if idx <= 0:
		_update_status.text = "could not find the app bundle to move"
		return
	var src := exe.substr(0, idx + "ROOTKIT.app".length())
	var qsrc := "'" + src.replace("'", "'\\''") + "'"
	var cmd := "rm -rf '/Applications/ROOTKIT.app' && ditto %s '/Applications/ROOTKIT.app' && xattr -dr com.apple.quarantine '/Applications/ROOTKIT.app'" % qsrc
	var as_cmd := cmd.replace("\\", "\\\\").replace("\"", "\\\"")
	var ok := OS.execute("osascript", ["-e",
		"do shell script \"%s\" with administrator privileges" % as_cmd])
	_update_status.text = "now quit and relaunch ROOTKIT from /Applications" if ok == 0 \
		else "could not move it — drag ROOTKIT.app into /Applications and relaunch"

func _on_update_ready(info: Dictionary) -> void:
	_update_available = true
	_update_body.text = "a new version of ROOTKIT is available - v%s (you are on v%s)" \
		% [str(info.get("version", "?")), _build_display()]
	_update_status.text = ""
	_update_now_btn.disabled = false
	_update_quit_btn.disabled = false
	_update_move_btn.visible = Updater.translocated()
	_update_now_btn.visible = not _update_move_btn.visible
	_update_quit_btn.visible = not _update_move_btn.visible
	_update_modal.visible = true
	_refresh_version_tag()

func _on_update_state(text: String) -> void:
	_update_status.text = text
	_update_modal.visible = true

func _on_update_failed(reason: String) -> void:
	_update_now_btn.disabled = false
	_update_quit_btn.disabled = false
	# A background check failing (offline, blocked CDN) is normal and common;
	# only failures on a path the player clicked deserve the modal.
	if not Updater.user_requested:
		return
	_update_status.text = reason
	_update_modal.visible = true

func _host() -> void:
	_start_hosting(true)

func _host_lan() -> void:
	_start_hosting(false)

## Host through the relay (a room code friends type) or directly on
## DEFAULT_PORT (LAN, or a forwarded port).
func _start_hosting(relay: bool) -> void:
	if _transport != null:
		return
	var profile := _profile()
	# The session id and seed are the HOST's choice, made once here — outside
	# the simulation, so a real random source is fine.
	var rng := RandomNumberGenerator.new()
	rng.randomize()
	_session = NetworkSession.host_lobby(profile, rng.randi() | 1, rng.randi(),
		_delay_for(relay), SessionRules.CHOICE_TIMEOUT_TICKS, _build(),
		_selected_turbo(), _selected_security())
	_transport = Transport.new()
	add_child(_transport)
	var err: Error
	if relay:
		var ep := Transport.relay_endpoint()
		err = _transport.host_relayed(_session, str(ep["host"]), int(ep["port"]), int(ep["punch_port"]))
	else:
		err = _transport.host(SessionRules.DEFAULT_PORT, _session)
	if err != OK:
		if relay:
			_link_status.text = "the relay is not reachable (%s)" % error_string(err)
		else:
			_link_status.text = "could not bind port %d (%s)" % [SessionRules.DEFAULT_PORT,
				error_string(err)]
		_transport.queue_free()
		_transport = null
		_session = null
		return
	_transport.peer_left.connect(_on_peer_left)
	if relay:
		_transport.room_ready.connect(_on_room_ready)
		_link_status.text = "asking the relay for a room…"
		_link_deadline = Time.get_ticks_msec() + 5000
	else:
		_link_status.text = "hosting on port %d — the host's start begins when everyone is in" \
			% SessionRules.DEFAULT_PORT
	_set_link_buttons(true)
	_refresh_players()

func _on_room_ready(code: String) -> void:
	_code_label.text = "room  %s" % code
	_copy_btn.visible = true
	_link_deadline = 0
	_link_status.text = "hosting through the relay — friends join with the code; the host starts when everyone is in"

func _join() -> void:
	if _transport != null:
		return
	_profile()
	_session = NetworkSession.client_lobby(_build())
	_transport = Transport.new()
	add_child(_transport)
	var addr := SaveGame.string_pref("last_address")
	var relay := _wants_relay(addr)
	var err: Error
	if relay:
		var ep := Transport.relay_endpoint()
		err = _transport.join_relayed(addr, _session, str(ep["host"]), int(ep["port"]), int(ep["punch_port"]))
	else:
		err = _transport.join(addr, SessionRules.DEFAULT_PORT, _session)
	if err != OK:
		_link_status.text = "could not start a link to %s (%s)" % [addr, error_string(err)]
		_transport.queue_free()
		_transport = null
		_session = null
		return
	_transport.peer_joined.connect(_on_connected_to_host)
	_transport.peer_left.connect(_on_peer_left)
	_link_deadline = Time.get_ticks_msec() + 5000
	if relay:
		_link_status.text = "joining room %s…" % RelayFrame.normalise_code(addr)
	else:
		_link_status.text = "connecting to %s…" % addr
	_set_link_buttons(true)

func _leave() -> void:
	if _transport == null:
		return
	if _session != null and _session.role == NetworkSession.Role.CLIENT \
			and _session.local_slot >= 0:
		_transport.send_control(Protocol.Message.LEAVE, 0, {"slot": _session.local_slot})
		_transport.poll()
	_transport.close()
	_transport.queue_free()
	_transport = null
	_session = null
	_link_deadline = 0
	_code_label.text = ""
	_copy_btn.visible = false
	_link_status.text = "no link - the hub's start new run runs solo"
	_players.text = ""
	_set_link_buttons(false)
	_start_btn.disabled = false

func _set_link_buttons(linked: bool) -> void:
	_program_select.disabled = linked
	_test_bench_btn.disabled = linked
	_host_btn.disabled = linked
	_host_lan_btn.disabled = linked
	_join_btn.disabled = linked
	_leave_btn.disabled = not linked
	_name_edit.editable = not linked
	_addr_edit.editable = not linked
	# Only a host starts a session - a client waits for START.
	_start_btn.disabled = linked and _session.role != NetworkSession.Role.HOST
	if _link_start_btn != null:
		_link_start_btn.disabled = linked and _session.role != NetworkSession.Role.HOST
	_refresh_mode_controls()

## A client is connected to the host: introduce this profile.
func _on_connected_to_host(_id: int) -> void:
	if _session == null or _session.role != NetworkSession.Role.CLIENT:
		return
	_transport.bind_peer(Transport.HOST_PEER, 0)
	var p := _profile()
	_transport.send_control(Protocol.Message.HELLO, 0, {
		"protocol": SessionRules.PROTOCOL, "name": p["name"],
		"counters": p["counters"], "program": p["program"], "session_id": 0, "slot": -1,
		"version": _build()})
	_link_status.text = "connected — waiting for a slot"

func _on_peer_left(id: int) -> void:
	if _session == null:
		return
	if _session.role == NetworkSession.Role.HOST:
		_session.remove_peer(id)
		_broadcast_welcome(-1)
		_refresh_players()
	else:
		# A link cut before any WELCOME assigned a slot is the host refusing
		# this build at the envelope (old host, new client) or cutting us off;
		# the REFUSED message can only travel between builds that share the
		# enum, so name the likely cause. Capture the flag FIRST: _leave()
		# nulls the session, so reading it after would turn every client
		# disconnect — including a fully admitted one — into a version hint.
		var never_admitted := _session.local_slot < 0
		_link_status.text = "the host went away"
		_leave()
		if never_admitted:
			_link_status.text = "the host closed the link — it may be a different game version; check for updates"

func _scroll_codex(dt: float) -> void:
	if not _codex_overlay.visible or _update_modal.visible:
		return
	var axis := Input.get_axis("ui_up", "ui_down")
	if axis != 0.0:
		_codex_scroll.scroll_vertical += int(signf(axis)) \
			* maxi(1, int(absf(axis) * CODEX_SCROLL_SPEED * dt))

func _process(dt: float) -> void:
	_scroll_codex(dt)
	if _transport == null or _session == null:
		return
	# _leave() resets the status line, so the reason is written after it.
	if _link_deadline > 0 and Time.get_ticks_msec() > _link_deadline and not _transport.connected():
		var why := "the relay did not answer" if _transport.relayed \
			else "no answer from %s" % SaveGame.string_pref("last_address")
		_leave()
		# An OLD build cannot decode REFUSED (its Message enum is shorter), so
		# the version-skew case that can never produce a message is a silent
		# dead link — treat it as probable skew too, like the explicit one.
		_link_status.text = "%s — it may be an older game version; check for updates" % why
		return
	if _transport.relayed and _transport.relay_error != "":
		var reason: String = {"unknown": "no room with that code", "full": "that room is full",
			"closed": "the host closed the room", "bad": "the relay refused the link (version mismatch?)",
			"lost": "lost the relay"}.get(_transport.relay_error, _transport.relay_error)
		_leave()
		_link_status.text = reason
		return
	_transport.poll()
	# poll() delivers peer_disconnected synchronously, and a client's handler
	# calls _leave(), which nulls the session and the transport. Draining a
	# session that just went away would be a crash on the next line.
	if _session == null or _transport == null:
		return
	while not _session.inbox.is_empty():
		var msg: Dictionary = _session.inbox.pop_front()
		_handle(int(msg["kind"]), msg["body"], int(msg["peer"]))
		if _session == null or _transport == null:
			return
	_sync_lobby_rtt()

func _max_lobby_rtt() -> int:
	if _transport == null:
		return 0
	var worst := 0
	for v in _transport.ping_ms.values():
		worst = maxi(worst, int(v))
	return worst

func _sync_lobby_rtt() -> void:
	if _session == null or _transport == null:
		return
	if _session.role == NetworkSession.Role.HOST:
		_session.lobby_rtt_ms = _max_lobby_rtt()
	var parts := PackedStringArray()
	for row in _session.lobby_rows:
		var s := int(row["slot"])
		var rtt := int(_transport.ping_ms.get(s, -1))
		var pid := int(_transport.peer_of_slot.get(s, -1))
		var direct := _transport.relayed and pid > 0 and _transport.direct_to(pid)
		parts.append("%d:%d:%d" % [s, rtt, 1 if direct else 0])
	var sig := ",".join(parts)
	if sig != _last_lobby_net_sig:
		_last_lobby_net_sig = sig
		_refresh_players()

func _handle(kind: int, body: Dictionary, peer: int) -> void:
	match kind:
		Protocol.Message.HELLO:
			if _session.role != NetworkSession.Role.HOST:
				return
			var slot := _session.admit(body, peer)
			if slot == NetworkSession.ADMIT_VERSION_MISMATCH:
				# Same wire protocol, different build: a lockstep friend that
				# has not updated would desync. Name the build, then cut the
				# link — the joiner's client shows the reason in the lobby.
				_transport.send_control(Protocol.Message.REFUSED, 0,
					{"reason": "build", "build": _build()}, peer)
				_transport.poll()
				_transport.drop_peer(peer)
				return
			if slot < 0:
				_transport.drop_peer(peer)
				return
			_transport.bind_peer(peer, slot)
			_transport.send_control(Protocol.Message.WELCOME, 0,
				{"descriptor": _session.lobby_descriptor(), "slot": slot}, peer)
			_broadcast_welcome(peer)
			_refresh_players()
		Protocol.Message.WELCOME:
			if _session.role != NetworkSession.Role.CLIENT or peer != Transport.HOST_PEER:
				return
			if _session.apply_welcome(body):
				_link_status.text = "in the lobby as slot %d — waiting for the host to start" \
					% _session.local_slot
				_refresh_players()
				_refresh_mode_controls()
			elif _session.reject_reason == "version":
				_leave()
				_link_status.text = "the host is running v%s — you are on v%s; update to play together" \
					% [str(body.get("descriptor", {}).get("version", "?")), _build()]
		Protocol.Message.START:
			if _session.role != NetworkSession.Role.CLIENT or peer != Transport.HOST_PEER:
				return
			if _session.apply_start(body):
				_launch_session()
			else:
				_link_status.text = "the host started a session this link does not belong to"
		Protocol.Message.LEAVE:
			if _session.role == NetworkSession.Role.HOST:
				_session.remove_peer(peer)
				_transport.drop_peer(peer)
				_broadcast_welcome(-1)
				_refresh_players()
		Protocol.Message.REFUSED:
			if _session.role != NetworkSession.Role.CLIENT or peer != Transport.HOST_PEER:
				return
			if str(body.get("reason", "")) != "build":
				return
			_leave()
			_link_status.text = "the host runs v%s — you are on v%s; update to play together" \
				% [str(body.get("build", "?")), _build()]

## Refresh every OTHER peer's roster after a change; the joining peer already
## has its own WELCOME with its slot.
func _broadcast_welcome(except: int) -> void:
	for id in _transport.slot_of_peer.keys():
		if int(id) == except:
			continue
		_transport.send_control(Protocol.Message.WELCOME, 0,
			{"descriptor": _session.lobby_descriptor(), "slot": -1}, int(id))

func _refresh_players() -> void:
	if _session == null:
		_players.text = ""
		return
	var lines := []
	for row in _session.lobby_rows:
		var s := int(row["slot"])
		var tag := "  (you)" if s == _session.local_slot else ""
		var net_info := ""
		if _transport != null and s != _session.local_slot:
			var rtt := int(_transport.ping_ms.get(s, -1))
			if rtt >= 0:
				net_info += "  %dms" % rtt
			if _transport.relayed:
				var pid := int(_transport.peer_of_slot.get(s, -1))
				if pid > 0:
					net_info += " [direct]" if _transport.direct_to(pid) else " [relay]"
		lines.append("slot %d   %s%s%s" % [s,
			row["name"] if String(row["name"]) != "" else "anonymous",
			tag + " / " + ProgramTable.NAMES[ProgramTable.index(row.get("program", "operator"))],
			net_info])
	_players.text = "\n".join(lines)

## Hand the live session and its connection to the run and replace the scene.
## The transport is reparented, not recreated: the same ENet peers carry the
## lobby and the game.
func _launch_session() -> void:
	_stop_menu_music()
	if _transport != null:
		if _transport.peer_left.is_connected(_on_peer_left):
			_transport.peer_left.disconnect(_on_peer_left)
		if _transport.peer_joined.is_connected(_on_connected_to_host):
			_transport.peer_joined.disconnect(_on_connected_to_host)
		if _transport.room_ready.is_connected(_on_room_ready):
			_transport.room_ready.disconnect(_on_room_ready)
	var run: Node2D = load("res://scenes/run.tscn").instantiate()
	run.configure_session(_session)
	remove_child(_transport)
	run.add_child(_transport)
	run.attach_transport(_transport)
	_transport = null
	var tree := get_tree()
	tree.root.add_child(run)
	var old := tree.current_scene
	tree.current_scene = run
	if old != null:
		old.queue_free()
	elif is_inside_tree():
		queue_free()

func _exit_tree() -> void:
	_stop_menu_music()
	if _transport != null:
		_transport.close()

func _label(t: String, size: int, c: Color) -> Label:
	var l := Label.new()
	l.text = t
	l.add_theme_font_size_override("font_size", size)
	l.add_theme_color_override("font_color", c)
	return l

func _spacer(h: int) -> Control:
	var c := Control.new()
	c.custom_minimum_size = Vector2(0, h)
	return c

## The CANONICAL build version — the one peers refuse each other over. Every
## handshake site below uses this, never the display form: a dev tree and a
## release build cut from the same tag must still be able to play together,
## which is exactly what stamping ".dev" into the wire would prevent.
func _build() -> String:
	return BuildInfo.version()

## The same version as a human should read it, carrying ".dev" in a dev build.
## Labels and the update modal only — see BuildInfo.
func _build_display() -> String:
	return BuildInfo.display_version()

func _refresh() -> void:
	var d := SaveGame.load_state()
	_salvage.text = "salvage  %d" % d["salvage"]
	for r in _rows:
		var n: int = d["buffs"][String(r["id"])]
		r["name"].text = "%-16s %s" % [r["label"], _pips(n)]
		if n >= SaveGame.BUFF_MAX:
			r["buy"].text = "MAXED"
			r["buy"].disabled = true
		else:
			var price := SaveGame.buff_price(n)
			r["buy"].text = "buy  %d" % price
			r["buy"].disabled = d["salvage"] < price
	# Only what is still to come, and only a few of them.
	#
	# One row per locked module was fine at three and pushed ./intrude off the
	# bottom of the screen at fourteen. A player wants to know what is next, not
	# to read the whole ladder.
	var lines := []
	var have_n := 0
	var hidden := 0
	for id in ModuleTable.LOCKED:
		if SaveGame.is_unlocked(id):
			have_n += 1
			continue
		if lines.size() < UNLOCK_ROWS:
			lines.append("  [ ] %-18s %s" % [id, SaveGame.milestone_text(id, d)])
		else:
			hidden += 1
	# EXACTLY UNLOCK_ROWS + 1 lines, always. The panel sits above the back
	# button in a fixed layout, so a list that grows with the table pushes the
	# page past the bottom of the screen — which is what fourteen locked
	# modules did.
	while lines.size() < UNLOCK_ROWS:
		lines.append("")
	lines.append("  %d of %d unlocked%s" % [have_n, ModuleTable.LOCKED.size(),
		"   (+%d more locked)" % hidden if hidden > 0 else ""])
	_status.text = "\n".join(lines)
	_refresh_mode_controls()
	_refresh_codex()

func _pips(n: int) -> String:
	return "[" + "#".repeat(n) + ".".repeat(SaveGame.BUFF_MAX - n) + "]"

func _buy(id: StringName) -> void:
	if SaveGame.buy(id):
		_play_ui("ui_buy")
	else:
		_play_ui("ui_error")
	_refresh()

## Start: solo when no link is open; as host, freeze the roster, send START
## to every peer and go; as client, nothing — the host starts.
func _start() -> void:
	if _transport == null or _session == null:
		_launch_solo(_solo_descriptor())
		return
	if _session.role != NetworkSession.Role.HOST:
		return
	_session.lobby_turbo = _selected_turbo()
	_session.lobby_security = _selected_security()
	_session.lobby_rtt_ms = _max_lobby_rtt()
	var desc := _session.start()
	if desc.is_empty():
		_link_status.text = "the lobby could not be frozen into a session"
		return
	_transport.send_control(Protocol.Message.START, 0, {"descriptor": desc, "slot": -1})
	_transport.flush_outbound()
	_transport.poll()
	_launch_session()

## A solo run whose descriptor says sandbox. The flag is added after
## _solo_descriptor because validate_descriptor rebuilds from known keys only.
## Refused while a link is open: the menu that owns the transport is about to be
## freed.
func _start_test_bench() -> Node2D:
	if _transport != null:
		return null
	var desc := _solo_descriptor()
	desc["sandbox"] = true
	return _launch_solo(desc)

func _launch_solo(desc: Dictionary) -> Node2D:
	_stop_menu_music()
	var solo := NetworkSession.create(desc, 0, NetworkSession.Role.SOLO)
	var run: Node2D = load("res://scenes/run.tscn").instantiate()
	run.configure_session(solo)
	var tree := get_tree()
	tree.root.add_child(run)
	var old := tree.current_scene
	tree.current_scene = run
	if old != null:
		old.queue_free()
	elif is_inside_tree():
		queue_free()
	return run

## Native ui_accept owns focused-control activation on keyboard and gamepad.
## Synthetic pressed signals bypass OptionButton and popup behavior.
func _input(e: InputEvent) -> void:
	InputPrompts.observe(e,
		Input.get_joy_name(e.device) if InputPrompts.is_joy_event(e) else "")
	if InputPrompts.device() != _prompt_device:
		_refresh_prompts()
	if e.is_action_pressed("cancel"):
		_dismiss_top()

func _dismiss_top() -> void:
	if _update_modal.visible:
		_update_modal.visible = false
	elif _codex_overlay != null and _codex_overlay.visible:
		_close_codex()
	elif _settings.visible:
		_settings.close()
	elif _page_open != "":
		_back()
