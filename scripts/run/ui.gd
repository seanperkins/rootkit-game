extends CanvasLayer

const FG := Color(0.78, 0.95, 0.89)
const DIM := Color(0.70, 0.84, 0.86)
const WARN := Color(1.0, 0.45, 0.42)
const RARITY_RARE_COLOR := Color(0.35, 1.45, 1.8)
const RARITY_EPIC_COLOR := Color(1.8, 1.45, 0.35)
const BADGE_CYAN := Color(0.35, 0.95, 1.0)
const BADGE_MUTED_CYAN := Color(0.45, 0.78, 0.85)
const DECLINE_BASE := " Decline (+25 salvage)"
const DRAFT_CARDS_BASE := " Draft cards"
const FUSION_ALERT_SECONDS := 2.8
## The micro-tip strip: bottom centre in combat, clear of every HUD block and of
## the wave-theatre alert; beside the action buttons while an offer is open.
const TIP_RECT := Rect2(360, 540, 560, 48)
const TIP_OVERLAY_POS := Vector2(620, 638)
const TIP_SECONDS := 7.0
const TIP_POLL_SECONDS := 0.5
## Draft shortcuts on analog triggers; edge-gated through _nav_held.
const SHORTCUT_ACTIONS := ["reroll", "banish"]
## InputPrompts has no `recipes` row; same DeviceKind order as its LABELS.
const RECIPES_LABELS := ["R", "Y", "TRIANGLE", "NORTH"]

## Polled from the Updater autoload each _refresh, when it exists. A
## SceneTree-based suite has none, so a driver sets this directly instead —
## the same idiom run.gd uses for input_override.
var pending_update := false
var run: Node2D
var _chrome: Control
var _build_dock: HBoxContainer
var _hud: Control
var _lbl_status: Label
var _lbl_health: Label
var _lbl_skill: Label
var _lbl_centre: Label
var _lbl_clock: Label
var _lbl_alert: Label
var _lbl_objective: Label
var _lbl_fps: Label
var _lbl_tally: Label
var _lbl_build: Label
var _lbl_version: Label
var _dock_slots: Array = [] # [{panel, head, route, stats, inert_color}]
var _last_hp_warn := -1
var _last_skill_state := -1
var _last_clock_warn := -1
var _last_fps_warn := -1
var _last_tally_text := ""
var _last_chrome_alert := false
var _last_alert_color := WARN
var _fusion_alert_text := ""
var _fusion_alert_left := 0.0
var _fusion_alert_color := RANK
var _overlay: Control
## The card PanelContainers, so the SELECTED one can be lit. The card is the
## module; the row inside it is only where that module goes, so highlighting a
## row alone loses track of what is being placed.
var _cards: Array = []
## Base rarity border color per card (`DIM` for STANDARD, cyan for RARE, gold
## for EPIC) so `_apply_highlight()` preserves rarity hue across cursor moves.
var _card_borders: Array[Color] = []
## Per-card Banish footer button (Button or null for non-banishable cards).
var _banish_buttons: Array = []
## The keyboard's view of the overlay: one entry per card, holding only the
## buttons that can actually be pressed. Indexing enabled-only rows is what
## makes Enter always do something — the highlight can never come to rest on a
## `no room` row, where the key would look broken.
var _nav: Array = []
## The before/after comparison for each enabled row, aligned with `_nav` so the
## highlight indexes both with the same pair of numbers, plus the label in each
## card that shows it. Computed once when the offer is built — a compile per
## draw frame would be the same arithmetic sixty times a second.
var _previews: Array = []
var _preview_labels: Array = []
var _reroll: Button
var _decline: Button
## Which card, which of its enabled rows, or which button on the bottom strip.
var _col := 0
var _row := 0
var _bottom_idx := 0

## Card navigation is edge-triggered for the analog stick: a sweep past the
## deadzone arrives as several InputEventJoypadMotion events, every one of
## which reads as "pressed", so one push used to skip three cards. A held
## direction moves once, re-arms on release, and auto-repeats slowly from
## _process while it stays held.
const NAV_ACTIONS := ["move_up", "move_down", "move_left", "move_right"]
const NAV_REPEAT_DELAY := 0.40
const NAV_REPEAT_EVERY := 0.16
var _nav_held := {}
var _nav_repeat_left := NAV_REPEAT_DELAY
var _on_decline := false
var _route_screen := false
var _route_status: Label
var _end: Control
var _end_button: Button
var _copy_code_button: Button
var _last_share_code := ""
## Tactical HUD (untyped: loaded by path), inspectors and the Test Bench drawer.
var _pips
var _radar
var _inspector: RunInspector
var _peek: RunInspector
var _drawer: SandboxDrawer
var _presume: Button
var _psettings: Button
## The InputPrompts device the on-screen strings were last written for, and which
## overlay title is up, so a device change can rewrite it in place.
var _prompt_device := -1
var _title_kind := ""
## First-run micro-tips. Off headless: nobody sees them there, and a suite or a
## probe must not spend them in a real save. A driver sets this directly.
var tips_enabled := DisplayServer.get_name() != "headless"
var _tip_panel: PanelContainer
var _tip_title: Label
var _tip_body: Label
var _tip_queue: Array[StringName] = []
var _tip_left := 0.0
var _tip_poll_left := 0.0

func bind(r: Node2D) -> void:
	run = r
	_build()
	run.level_up_offered.connect(_on_cards)
	run.fusion_offered.connect(_on_fusion)
	run.fusion_compiled.connect(_on_fusion_compiled)
	run.chest_opened.connect(_on_chest_opened)
	run.theatre_alert.connect(_on_theatre_alert)
	run.route_offered.connect(_on_route)
	run.offer_waiting.connect(_on_waiting)
	run.run_ended.connect(_on_end)
	run.stats_changed.connect(_refresh)
	_bind_updater()
	_sync_prompts()
	_refresh()

## The in-game version tag. A check can complete WHILE already in a run (the
## menu started it, the player hit start new run before it answered), so this
## listens for the same signal the menu's modal does, once — never polled, so
## a test can drive pending_update directly with no autoload required, the
## same idiom run.gd uses for input_override.
func _bind_updater() -> void:
	var updater := get_node_or_null("/root/Updater")
	if updater == null:
		return
	pending_update = not updater.available.is_empty()
	if not updater.update_ready.is_connected(_on_updater_ready):
		updater.update_ready.connect(_on_updater_ready)

func _on_updater_ready(_info: Dictionary) -> void:
	pending_update = true

func _mono(size: int) -> Label:
	var l := Label.new()
	l.add_theme_font_size_override("font_size", size)
	l.add_theme_color_override("font_color", FG)
	return l

func _panel(c: Color, width: int = 1) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.02, 0.05, 0.04, 0.92)
	sb.border_color = c
	sb.set_border_width_all(width)
	sb.set_content_margin_all(14)
	return sb

func _build() -> void:
	_hud = Control.new()
	_hud.set_anchors_preset(Control.PRESET_FULL_RECT)
	_hud.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_hud.theme = TerminalStyle.build_theme()
	add_child(_hud)

	_chrome = Control.new()
	_chrome.set_script(load("res://scripts/ui/hud_chrome.gd"))
	_chrome.run = run
	_hud.add_child(_chrome)

	_pips = load("res://scripts/ui/edge_pips.gd").new()
	_hud.add_child(_pips)
	_pips.bind(run)
	_radar = load("res://scripts/ui/wireframe_radar.gd").new()
	_hud.add_child(_radar)
	_radar.bind(run)

	var status := _mono(13)
	status.name = "Status"
	status.position = Vector2(30, 25)
	_hud.add_child(status)
	_lbl_status = status
	var health := _mono(26)
	health.name = "HealthValue"
	health.position = Vector2(30, 43)
	_hud.add_child(health)
	_lbl_health = health
	var skill := _mono(12)
	skill.name = "Skill"
	skill.position = Vector2(30, 150)
	skill.add_theme_color_override("font_color", BADGE_CYAN)
	_hud.add_child(skill)
	_lbl_skill = skill

	var centre := _mono(14)
	centre.name = "Centre"
	centre.set_anchors_preset(Control.PRESET_TOP_WIDE)
	centre.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	centre.offset_top = 25
	centre.offset_bottom = 45
	_hud.add_child(centre)
	_lbl_centre = centre
	var clock := _mono(28)
	clock.name = "Clock"
	clock.set_anchors_preset(Control.PRESET_TOP_WIDE)
	clock.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	clock.offset_top = 44
	clock.offset_bottom = 82
	_hud.add_child(clock)
	_lbl_clock = clock
	var alert := _mono(12)
	alert.name = "Alert"
	alert.set_anchors_preset(Control.PRESET_TOP_WIDE)
	alert.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	alert.offset_top = 97
	alert.offset_bottom = 121
	alert.add_theme_color_override("font_color", WARN)
	_hud.add_child(alert)
	_lbl_alert = alert

	var objective_panel := PanelContainer.new()
	objective_panel.position = Vector2(20, 174)
	objective_panel.add_theme_stylebox_override("panel", _panel(Color(0.15, 0.4, 0.46)))
	_hud.add_child(objective_panel)
	var objective := _mono(13)
	objective.name = "Objective"
	objective_panel.name = "ObjectivePanel"
	objective.custom_minimum_size = Vector2(290, 0)
	objective_panel.add_child(objective)
	_lbl_objective = objective

	var fps := _mono(11)
	fps.name = "Fps"
	fps.set_anchors_preset(Control.PRESET_BOTTOM_RIGHT)
	fps.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	fps.offset_left = -100
	fps.offset_top = -17
	fps.offset_right = -20
	fps.offset_bottom = -2
	fps.add_theme_color_override("font_color", DIM)
	_hud.add_child(fps)
	_lbl_fps = fps

	var tally := _mono(14)
	tally.name = "Tally"
	tally.set_anchors_preset(Control.PRESET_TOP_RIGHT)
	tally.offset_left = -278
	tally.offset_top = 25
	tally.offset_right = -28
	tally.offset_bottom = 120
	tally.add_theme_color_override("font_color", DIM)
	tally.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_hud.add_child(tally)
	_lbl_tally = tally

	# The network diagnostics panel. Its own small box so it stays readable
	# over the arena; the tick rate it prints is the number a player reports.
	_net_panel = PanelContainer.new()
	_net_panel.set_anchors_preset(Control.PRESET_TOP_RIGHT)
	_net_panel.offset_left = -380
	_net_panel.offset_top = 220
	_net_panel.offset_right = -20
	_net_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var npbg := StyleBoxFlat.new()
	npbg.bg_color = Color(0.02, 0.05, 0.04, 0.88)
	npbg.border_color = DIM
	npbg.set_border_width_all(1)
	npbg.set_content_margin_all(8)
	_net_panel.add_theme_stylebox_override("panel", npbg)
	_net_text = _mono(13)
	_net_text.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_net_text.add_theme_color_override("font_color", DIM)
	_net_panel.add_child(_net_text)
	_hud.add_child(_net_panel)
	# A session without a transport (a test harness, a headless gate) has
	# nothing to report and a panel that says so helps nobody; run.tscn is
	# bound before _ready, so the real lobby always delivers a transport here.
	_net_shown = run != null and run._session != null \
		and run._session.role != NetworkSession.Role.SOLO \
		and run._transport != null
	_net_panel.visible = _net_shown

	var build := _mono(11)
	build.name = "Build"
	build.set_anchors_preset(Control.PRESET_BOTTOM_LEFT)
	build.position = Vector2(18, -122)
	build.add_theme_color_override("font_color", DIM)
	_hud.add_child(build)
	_lbl_build = build

	_build_dock = HBoxContainer.new()
	_build_dock.set_anchors_preset(Control.PRESET_BOTTOM_WIDE)
	_build_dock.offset_left = 16
	_build_dock.offset_right = -16
	_build_dock.offset_top = -103
	_build_dock.offset_bottom = -25
	_build_dock.add_theme_constant_override("separation", 8)
	_hud.add_child(_build_dock)
	_dock_slots.clear()
	for i in Loadout.MAX_EXPLOITS:
		var panel := PanelContainer.new()
		panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		panel.mouse_filter = Control.MOUSE_FILTER_PASS
		var style := TerminalStyle.panel_style(Color(0.18, 0.37, 0.40), Color(0.015, 0.035, 0.045, 0.98))
		style.set_content_margin_all(9)
		panel.add_theme_stylebox_override("panel", style)
		var stack := VBoxContainer.new()
		stack.add_theme_constant_override("separation", 3)
		panel.add_child(stack)
		var slot_ref := {"panel": panel, "inert_color": -1}
		for field in ["Head", "Route", "Stats"]:
			var label := _mono(16 if field == "Head" else 12)
			label.name = field
			label.clip_text = true
			label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
			label.add_theme_color_override("font_color", FG if field == "Head" else DIM)
			stack.add_child(label)
			slot_ref[field] = label
		_dock_slots.append(slot_ref)
		_build_dock.add_child(panel)

	var version := _mono(11)
	version.name = "Version"
	version.set_anchors_preset(Control.PRESET_BOTTOM_LEFT)
	version.offset_left = 18
	version.offset_top = -17
	version.offset_right = 500
	version.offset_bottom = -2
	version.add_theme_color_override("font_color", DIM)
	_hud.add_child(version)
	_lbl_version = version

	# The damage vignette. Screen space, because it is a fact about the player
	# rather than about a place, and it fades rather than strobes.
	_vignette = ColorRect.new()
	_vignette.set_anchors_preset(Control.PRESET_FULL_RECT)
	_vignette.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_vignette.color = Color(0.9, 0.1, 0.12, 0.0)
	var damage_material := ShaderMaterial.new()
	damage_material.shader = load("res://shaders/damage_vignette.gdshader")
	_vignette.material = damage_material
	_hud.add_child(_vignette)
	_hud.move_child(_vignette, 0) # damage tint belongs behind instruments

	# Below every modal: an offer, the pause screen and the summary cover both.
	if run != null and run.sandbox_mode:
		_drawer = SandboxDrawer.new()
		add_child(_drawer)
		_drawer.bind(run)
	_peek = RunInspector.new()
	_peek.set_peek_mode(true)
	_peek.position = ((Vector2(1280, 720) - RunInspector.PANEL_SIZE) * 0.5).floor()
	_peek.size = RunInspector.PANEL_SIZE
	_peek.visible = false
	add_child(_peek)
	_peek.bind(run)

	_overlay = Control.new()
	_overlay.set_anchors_preset(Control.PRESET_FULL_RECT)
	_overlay.visible = false
	_overlay.theme = TerminalStyle.build_theme()
	add_child(_overlay)

	var scrim := ColorRect.new()
	scrim.set_anchors_preset(Control.PRESET_FULL_RECT)
	scrim.color = Color(0, 0, 0, 0.72)
	_overlay.add_child(scrim)

	# 16, not 20: the title carries the whole button legend for any device.
	var title := _mono(16)
	title.name = "Title"
	title.text = "  LEVEL UP  ::  select module"
	title.position = Vector2(60, 46)
	_overlay.add_child(title)

	# A column, rather than two hardcoded y positions. The cards stretch to the
	# tallest stats line, and decline sat at a fixed 452 that the row had
	# already grown past — so the one option you reach by pressing DOWN was
	# drawn underneath the first card.
	var column := VBoxContainer.new()
	column.name = "Column"
	column.position = Vector2(60, 88)
	column.add_theme_constant_override("separation", 14)
	_overlay.add_child(column)

	var row := HBoxContainer.new()
	row.name = "Row"
	row.add_theme_constant_override("separation", 18)
	column.add_child(row)

	var actions := HBoxContainer.new()
	actions.name = "Actions"
	actions.add_theme_constant_override("separation", 14)
	column.add_child(actions)

	_reroll = Button.new()
	_reroll.name = "Reroll"
	_reroll.text = " Reroll (2 free)"
	_reroll.custom_minimum_size = Vector2(240, 34)
	_reroll.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	_reroll.alignment = HORIZONTAL_ALIGNMENT_LEFT
	_reroll.focus_mode = Control.FOCUS_NONE
	_reroll.set_meta("base", _reroll.text)
	_reroll.set_meta("tint", BADGE_CYAN)
	actions.add_child(_reroll)
	_reroll.pressed.connect(_reroll_current)
	_reroll.mouse_entered.connect(_hover_reroll)

	_decline = Button.new()
	_decline.name = "Decline"
	# A leading space, so the selection marker can replace it without the label
	# shifting sideways as the highlight moves.
	_decline.custom_minimum_size = Vector2(260, 34)
	# Left-aligned in a box that would otherwise stretch it the full width.
	_decline.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	_decline.alignment = HORIZONTAL_ALIGNMENT_LEFT
	_decline.focus_mode = Control.FOCUS_NONE
	_decline.set_meta("tint", DIM)
	_set_decline_base(DECLINE_BASE)
	actions.add_child(_decline)
	_decline.pressed.connect(_decline_current)
	# Connected once, here rather than per offer: the cards are rebuilt on every
	# level-up but this button is not, and reconnecting would stack handlers.
	_decline.mouse_entered.connect(_hover_decline)

	# The recipe panel, over the level-up overlay. Exact-id recipes are not
	# discoverable by play, so this is part of the feature rather than a nicety.
	_recipes = PanelContainer.new()
	_recipes.name = "Recipes"
	_recipes.add_theme_stylebox_override("panel",
		_panel(Color(0.08, 0.18, 0.15, 0.96), 1))
	# Explicit geometry. A PanelContainer with only an anchor preset sizes to its
	# child's minimum and lands at an anchor-relative origin — not reliably on
	# screen, let alone readable.
	_recipes.set_anchors_preset(Control.PRESET_FULL_RECT)
	_recipes.offset_left = 80
	_recipes.offset_right = -80
	_recipes.offset_top = 60
	_recipes.offset_bottom = -60
	_recipes.visible = false
	var scroll := ScrollContainer.new()
	# Held by reference: the label sits under the ScrollContainer, not directly
	# under _recipes, so a get_node("Body") off the panel would miss it.
	_recipes_body = _mono(13)
	scroll.add_child(_recipes_body)
	_recipes.add_child(scroll)
	_overlay.add_child(_recipes)

	# The micro-tip strip: above the offer scrim, below pause. Takes no input.
	_tip_panel = PanelContainer.new()
	_tip_panel.name = "Tip"
	_tip_panel.theme = TerminalStyle.build_theme()
	_tip_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var tip_style := TerminalStyle.panel_style(BADGE_CYAN, Color(0.015, 0.035, 0.045, 0.94))
	tip_style.set_content_margin_all(6)
	_tip_panel.add_theme_stylebox_override("panel", tip_style)
	_tip_panel.position = TIP_RECT.position
	_tip_panel.size = TIP_RECT.size
	_tip_panel.visible = false
	var tip_stack := VBoxContainer.new()
	tip_stack.mouse_filter = Control.MOUSE_FILTER_IGNORE
	tip_stack.add_theme_constant_override("separation", 1)
	_tip_panel.add_child(tip_stack)
	_tip_title = _mono(11)
	_tip_title.add_theme_color_override("font_color", BADGE_CYAN)
	tip_stack.add_child(_tip_title)
	_tip_body = _mono(11)
	_tip_body.clip_text = true
	tip_stack.add_child(_tip_body)
	add_child(_tip_panel)

	# The pause panel. Its own screen, driven by run.user_paused rather than
	# run.paused — the modal-offer flag has four unconditional clearers, and
	# sharing it would let a card decline release a pause it never took.
	_pause_panel = Control.new()
	_pause_panel.set_anchors_preset(Control.PRESET_FULL_RECT)
	_pause_panel.visible = false
	_pause_panel.theme = TerminalStyle.build_theme()
	add_child(_pause_panel)
	var pscrim := ColorRect.new()
	pscrim.set_anchors_preset(Control.PRESET_FULL_RECT)
	pscrim.color = Color(0, 0, 0, 0.78)
	_pause_panel.add_child(pscrim)
	var pcol := VBoxContainer.new()
	pcol.position = Vector2(60, 150)
	pcol.add_theme_constant_override("separation", 12)
	_pause_panel.add_child(pcol)
	var ptitle := _mono(22)
	ptitle.text = "  SUSPENDED"
	pcol.add_child(ptitle)
	var presume := Button.new()
	_presume = presume
	presume.custom_minimum_size = Vector2(260, 34)
	presume.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	presume.alignment = HORIZONTAL_ALIGNMENT_LEFT
	presume.focus_mode = Control.FOCUS_ALL
	pcol.add_child(presume)
	presume.pressed.connect(_toggle_pause)
	var pabandon := Button.new()
	pabandon.text = " abandon run  ->  shell"
	pabandon.custom_minimum_size = Vector2(260, 34)
	pabandon.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	pabandon.alignment = HORIZONTAL_ALIGNMENT_LEFT
	pabandon.focus_mode = Control.FOCUS_ALL
	pcol.add_child(pabandon)
	pabandon.pressed.connect(_abandon)

	_inspector = RunInspector.new()
	_inspector.position = Vector2(340, 40)
	_inspector.size = RunInspector.PANEL_SIZE
	_pause_panel.add_child(_inspector)
	_inspector.bind(run)

	# The same panel the shell uses. A second settings screen for the same four
	# values would be a second thing to keep in sync.
	_settings = SettingsPanel.new()
	add_child(_settings)
	_settings.closed.connect(_on_settings_closed)
	var psettings := Button.new()
	psettings.text = " settings"
	psettings.custom_minimum_size = Vector2(260, 34)
	psettings.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	psettings.alignment = HORIZONTAL_ALIGNMENT_LEFT
	psettings.focus_mode = Control.FOCUS_ALL
	_psettings = psettings
	pcol.add_child(psettings)
	psettings.pressed.connect(_settings.open)

	_end = Control.new()
	_end.set_anchors_preset(Control.PRESET_FULL_RECT)
	_end.visible = false
	_end.theme = TerminalStyle.build_theme()
	add_child(_end)
	var escrim := ColorRect.new()
	escrim.set_anchors_preset(Control.PRESET_FULL_RECT)
	escrim.color = Color(0, 0, 0, 0.86)
	_end.add_child(escrim)
	# 13px monospace keeps summary + 5 build lines + 5-row DPS telemetry table
	# comfortably above the bottom-anchored Disconnect button inside 1280x720.
	var etext := _mono(13)
	etext.name = "Text"
	etext.position = Vector2(60, 36)
	_end.add_child(etext)
	var again := Button.new()
	again.name = "Disconnect"
	again.text = "disconnect  ->  shell   [R]"
	again.set_anchors_preset(Control.PRESET_BOTTOM_LEFT)
	again.offset_left = 60
	again.offset_top = -76
	again.offset_right = 340
	again.offset_bottom = -40
	again.custom_minimum_size = Vector2(280, 36)
	_end.add_child(again)
	again.pressed.connect(_restart)
	_end_button = again
	var copy_btn := Button.new()
	copy_btn.name = "CopyCode"
	copy_btn.text = "COPY CODE"
	copy_btn.set_anchors_preset(Control.PRESET_BOTTOM_LEFT)
	copy_btn.offset_left = 356
	copy_btn.offset_top = -76
	copy_btn.offset_right = 536
	copy_btn.offset_bottom = -40
	copy_btn.custom_minimum_size = Vector2(180, 36)
	_end.add_child(copy_btn)
	copy_btn.pressed.connect(_copy_build_code)
	_copy_code_button = copy_btn

func _mode_tags() -> PackedStringArray:
	var tags := PackedStringArray()
	if run != null:
		if run.security_level > 0:
			tags.append("SEC %d" % run.security_level)
		if run.turbo_mode:
			tags.append("TURBO")
	return tags

func _compass_bearing(from: Vector2, to: Vector2) -> String:
	var heading: Vector2 = run.to_iso(to - from)
	return ("N" if heading.y < -40 else "S" if heading.y > 40 else "") \
		+ ("E" if heading.x > 40 else "W" if heading.x < -40 else "")

func _refresh() -> void:
	if run != null:
		var text: String = run.program_name(run.view_slot)
		text += " / " + (RouteTable.NAMES[run.route_active] if run.route_active >= 0 else "ENTRY NETWORK")
		var mode_tags := _mode_tags()
		if not mode_tags.is_empty():
			text += " / " + " / ".join(mode_tags)
		if run.sandbox_mode:
			text += "\nTEST BENCH / sandbox (no progression saved)"
		elif run.phase == run.Phase.FIGHTING and not run.director.boss_spawned:
			if run.ops_state == 0:
				text += "\nOPTIONAL JOB / scanning network..."
			else:
				var distance: int = int(run.player_pos[run.view_slot].distance_to(run.ops_pos))
				var bearing := _compass_bearing(run.player_pos[run.view_slot], run.ops_pos)
				text += "\n%s / %dm %s" % [run.OPS_NAMES[run.subnet - 1], distance, bearing]
				if run.ops_state == 1:
					text += "\n%s / %d%% / %d linked" % ["Escort node" if run.subnet == 3 else "Hold marked zone", int(run.ops_progress / 12.0 * 100.0), run._ops_near(run.ops_pos, run.OPS_RADIUS).size()]
					text += "\n" + ["Reward: rank upgrade + 75 salvage", "Reward: shield / pulse + 75 salvage", "Reward: rank upgrade / heal + 75 salvage"][run.subnet - 1]
				else:
					text += "\n" + ("ONLINE / stay nearby to link defenses" if run.subnet == 2 else "COMPLETE / rewards acquired")
		var cpos: Vector2 = run.active_courier_pos()
		if is_finite(cpos.x) and is_finite(cpos.y):
			var cdist: int = int(run.player_pos[run.local_slot].distance_to(cpos))
			var cdir := _compass_bearing(run.player_pos[run.local_slot], cpos)
			text += ("\nCOURIER %s %dm" % [cdir, cdist]) if not cdir.is_empty() else ("\nCOURIER %dm" % cdist)
		if _lbl_objective.text != text:
			_lbl_objective.text = text
	if run == null:
		return
	var t: float = run.time_left()
	# The HUD renders the LOCAL slot only; teammates get their own strip later.
	var ls: int = run.local_slot
	var hp := int(run.player_health[ls])
	# The maximum was hardcoded in the FORMAT STRING, so no compiler caught it:
	# a memory-r10 player read "integrity 180/100".
	var maxhp := int(run._eff_integrity(ls))

	var status_text := "integrity                 lvl %02d\n\n\narmor %.0f   def %.0f   shield %.0f\nXP %d / %d" % [
		run.level, run._eff_armor(ls), run._eff_defense(ls), run.player_shield[ls], run.xp, run.xp_needed]
	var chrome_dirty := false
	if _lbl_status.text != status_text:
		_lbl_status.text = status_text
		chrome_dirty = true
	var hp_text := "%d / %d" % [hp, maxhp]
	if _lbl_health.text != hp_text:
		_lbl_health.text = hp_text
		chrome_dirty = true
	var hp_warn := 1 if float(hp) < float(maxhp) * 0.3 else 0
	if hp_warn != _last_hp_warn:
		_last_hp_warn = hp_warn
		var hp_col := WARN if hp_warn == 1 else FG
		_lbl_health.add_theme_color_override("font_color", hp_col)
		_lbl_status.add_theme_color_override("font_color", hp_col)
	var s_name: String = run.skill_name(ls)
	var s_active: bool = run.skill_is_active(ls)
	var s_cd: float = run.skill_cd_remaining(ls)
	var skill_state := 2 if s_active else (0 if s_cd <= 0.0 else 1)
	var skill_key := InputPrompts.label(&"skill")
	var skill_text: String
	if s_active:
		skill_text = "[%s] %s: ACTIVE" % [skill_key, s_name]
	elif s_cd <= 0.0:
		skill_text = "[%s] %s: READY" % [skill_key, s_name]
	else:
		skill_text = "[%s] %s: %.1fs" % [skill_key, s_name, s_cd]
	if _lbl_skill.text != skill_text:
		_lbl_skill.text = skill_text
	if skill_state != _last_skill_state:
		_last_skill_state = skill_state
		var scol := RARITY_EPIC_COLOR if skill_state == 2 else (BADGE_CYAN if skill_state == 0 else DIM)
		_lbl_skill.add_theme_color_override("font_color", scol)

	var banner := ""
	# Name a live mini-boss — a set-piece the player does not notice arriving is
	# not a set-piece. Gated on arrival: under §6 the entity exists for the
	# whole 0.9s charge, and naming it then spoils the entrance the telegraph is
	# building.
	for i in run.enemies.count:
		if run._is_miniboss(run.enemies.type_index[i]) and not run.is_arriving(i):
			banner = "%s ACTIVE" % String(
				run.enemy_types[run.enemies.type_index[i]].id).to_upper()
			break
	var bo: String = run.boss_objective()
	if not bo.is_empty():
		banner = bo
	if run.phase == run.Phase.CLEARED:
		banner = "COLLAPSE // TELEPORTER %d/%d" % [run.teleporter_gathered(), run._live_slots().size()]
	if run.transfer_ticks > 0:
		banner = "TRANSFERRING // " + RouteTable.NAMES[run.route_selected]
	elif run.terrain.room_unlocked and not run.room_claimed and run.phase == run.Phase.FIGHTING and not run.director.boss_spawned:
		banner = "HIDDEN ARCHIVE REVEALED // EAST SERVICE PORT"
	var centre_text := "subnet %02d / %02d   //   %s" % [run.subnet,
		SpawnDirector.CAMPAIGN_SUBNETS, ["EDGE", "MEMORY", "CORE"][clampi(run.subnet - 1, 0, 2)]]
	if _lbl_centre.text != centre_text:
		_lbl_centre.text = centre_text
	var display_time: int = int(ceil(maxf(run.collapse_left, 0.0))) if run.phase == run.Phase.CLEARED else int(t)
	var clock_text := "%02d:%02d" % [display_time / 60, display_time % 60]
	if _lbl_clock.text != clock_text:
		_lbl_clock.text = clock_text
	var clock_warn := 1 if run.phase == run.Phase.CLEARED else 0
	if clock_warn != _last_clock_warn:
		_last_clock_warn = clock_warn
		_lbl_clock.add_theme_color_override("font_color", WARN if clock_warn == 1 else FG)
	var has_brief := _fusion_alert_left > 0.0 and not _fusion_alert_text.is_empty()
	if has_brief:
		banner = _fusion_alert_text
	var alert_color := _fusion_alert_color if has_brief else WARN
	if alert_color != _last_alert_color:
		_last_alert_color = alert_color
		_lbl_alert.add_theme_color_override("font_color", alert_color)
	if _lbl_alert.text != banner:
		_lbl_alert.text = banner
	var alert_now := banner != ""
	if alert_now != _last_chrome_alert:
		_last_chrome_alert = alert_now
		_chrome.alert = alert_now
		chrome_dirty = true

	# Display rate, not tick rate — the F1 net panel already reports the tick.
	# Engine.get_frames_per_second() is averaged over the last second, so it
	# does not flicker on a single long frame.
	var fps := Engine.get_frames_per_second()
	var fps_text := "%d fps" % fps
	if _lbl_fps.text != fps_text:
		_lbl_fps.text = fps_text
	var fps_warn := 0 if fps >= 55 else 1
	if fps_warn != _last_fps_warn:
		_last_fps_warn = fps_warn
		_lbl_fps.add_theme_color_override("font_color", DIM if fps_warn == 0 else WARN)

	var tally := "RESOURCES / NETWORK\nsalvage %-7d botnet %d\nkills %-9d flips %d" % [
		run.salvage, run.botnet.count, run.kills[ls], run.flips[ls]]
	# The stall notice: once lockstep has waited STALL_NOTICE callbacks on a
	# record, name the slots it is waiting on. Presentation only.
	if run._stalled_ticks >= SessionRules.STALL_NOTICE:
		var names := []
		for s in run.missing_slots():
			names.append(str(s))
		tally += "\nwaiting for input: %s" % ", ".join(names)
	# Recovery is presentation here and nowhere else: the notice reads session
	# state, and simulation state never carries it.
	if run._session != null and run._session.recovering():
		tally += "\nresynchronising…"
	if run._session != null and run._session.reconnecting:
		tally += "\nreconnecting… (attempt %d of %d)" % [run._reconnect_attempts,
			run.RECONNECT_ATTEMPTS]
	tally += _teammate_strip(ls)
	if tally != _last_tally_text:
		_last_tally_text = tally
		_lbl_tally.text = tally
		var new_h := maxf(86.0, 26.0 + _lbl_tally.get_minimum_size().y)
		if not is_equal_approx(_chrome.tally_height, new_h):
			_chrome.tally_height = new_h
			_net_panel.offset_top = 28.0 + _chrome.tally_height
			chrome_dirty = true
	if chrome_dirty:
		_chrome.queue_redraw()
	var build_text := "EXPLOIT BUS // %d / %d SLOTS" % [run.loadouts[ls].exploits.size(), Loadout.MAX_EXPLOITS]
	if _lbl_build.text != build_text:
		_lbl_build.text = build_text
	_refresh_build_dock()

	# pending_update is set once at bind() and by the update_ready signal
	# (see _bind_updater) — never polled here, so it cannot be clobbered
	# between real frames or by a test driving it directly.
	var ver_text := "v%s%s" % [_version_string(),
		"  [update available]" if pending_update else ""]
	if _lbl_version.text != ver_text:
		_lbl_version.text = ver_text

	if _net_panel != null and _net_panel.visible:
		_refresh_net()
	if _overlay != null and _overlay.visible:
		_refresh_offer_affordability()

## One line per exploit of the LOCAL slot's build. Shared with the run summary,
## so the two cannot drift. `resolved` is slot-strided, so each exploit's
## compiled row is looked up by its global id.
## The strip for everyone else in the session: name, integrity or state. And
## this screen's own notices — whom it is spectating once its slot is not
## LIVE, and the leash when a teammate is holding it at the window's edge.
## Presentation only, read straight off the run.
func _teammate_strip(ls: int) -> String:
	var out := ""
	if run._session == null:
		return out
	for s in SessionRules.MAX_PLAYERS:
		if s == ls or run._session.profile(s).is_empty():
			continue
		var nm := _slot_name(s)
		match run.slot_state[s]:
			run.SlotState.LIVE:
				var hp := int(run.player_health[s])
				var mx := int(run._eff_integrity(s))
				out += "\n%-10s [%s] %3d" % [nm, _bar(float(hp) / maxf(float(mx), 1.0), 8), hp]
			run.SlotState.DEAD:
				out += "\n%-10s down" % nm
			_:
				out += "\n%-10s away" % nm
	if run.slot_state[ls] != run.SlotState.LIVE and run.view_slot != ls:
		out += "\nspectating %s — confirm cycles" % _slot_name(run.view_slot)
	elif run.slot_state[ls] == run.SlotState.LIVE:
		var held := []
		for s in SessionRules.MAX_PLAYERS:
			if s == ls or run.slot_state[s] != run.SlotState.LIVE:
				continue
			var d: Vector2 = (run.player_pos[s] - run.player_pos[ls]).abs()
			if maxf(d.x, d.y) >= SessionRules.LEASH - 1.0:
				held.append(_slot_name(s))
		if not held.is_empty():
			out += "\nat the leash: %s" % ", ".join(held)
	return out

func _slot_name(s: int) -> String:
	var nm := String(run._session.profile(s).get("name", ""))
	return nm if nm != "" else "slot %d" % s

## The network panel body. Reads transport counters and lockstep state straight
## off the run — presentation only, never the tick. The headline is the tick
## rate against wall time, because that is the slowdown: a healthy link reads
## ~60, and a starved pipeline reads 30 or less.
func _refresh_net() -> void:
	var t: Transport = run._transport
	var stats: Dictionary = t.net_stats() if t != null else {}
	var lines: Array = []
	if t == null:
		_net_text.text = "NET  no wire (offline)"
		return
	var stall_pct := 0.0
	var denom: int = run.tick + run._stalled_total
	if denom > 0:
		stall_pct = 100.0 * float(run._stalled_total) / float(denom)
	var now := Time.get_ticks_msec()
	if _net_sample_ms == 0 or now - _net_sample_ms >= 1000:
		if _net_sample_ms != 0:
			var dt := now - _net_sample_ms
			_net_tick_rate = 1000.0 * float(run.tick - _net_sample_tick) / float(dt)
			_net_recv_rate = 1000.0 * float(
				int(stats.get("records_in", 0)) - _net_recv_total) / float(dt)
			for s in SessionRules.MAX_PLAYERS:
				_net_slot_rate[s] = 1000.0 * float(
					int(stats.get("slot_records_in", {}).get(s, 0))
					- int(_net_slot_recv.get(s, 0))) / float(dt)
			var stall_delta: int = run._stalled_total - _net_stall_total
			_net_slot_stall.clear()
			if stall_delta > 0:
				for s in run._stall_slots.keys():
					var d: int = int(run._stall_slots[s]) - int(_net_prev_stall.get(s, 0))
					if d > 0:
						_net_slot_stall[int(s)] = 100.0 * float(d) / float(stall_delta)
		_net_sample_ms = now
		_net_sample_tick = run.tick
		_net_recv_total = int(stats.get("records_in", 0))
		_net_slot_recv = stats.get("slot_records_in", {}).duplicate()
		_net_stall_total = run._stalled_total
		_net_prev_stall = run._stall_slots.duplicate()
	var head: String = "NET %s  slot %d  d%d  tick %d" % [
		"host" if t.is_host else "client", run.local_slot,
		run.lockstep.delay, run.tick]
	lines.append(head)
	lines.append("rate %4.1f/s   stall %.0f%%   recv %.1f/s" % [
		_net_tick_rate, stall_pct, _net_recv_rate])
	# The delay budget versus the worst measured round trip: the one number
	# that explains the fault — a delay smaller than the RTT starves the
	# pipeline to roughly delay/RTT ticks per second.
	var worst_rtt := 0
	for s in stats.get("ping", {}).keys():
		worst_rtt = maxi(worst_rtt, int(stats.get("ping", {}).get(s, 0)))
	var budget_ms: float = float(run.lockstep.delay) * 1000.0 / 60.0
	if worst_rtt > 0:
		if worst_rtt > budget_ms:
			lines.append("flow d%d=%.0fms vs rtt %3dms  -> ~%d t/s max" % [
				run.lockstep.delay, budget_ms, worst_rtt,
				roundi(1000.0 * float(run.lockstep.delay) / float(worst_rtt))])
		else:
			lines.append("flow d%d=%.0fms vs rtt %3dms  -> ok" % [
				run.lockstep.delay, budget_ms, worst_rtt])
	for s in SessionRules.MAX_PLAYERS:
		if run._session.profile(s).is_empty():
			continue
		var nm: String = "you" if s == run.local_slot else _slot_name(s)
		var st: String = {run.SlotState.LIVE: "LIVE", run.SlotState.DEAD: "DEAD"} \
			.get(run.slot_state[s], "AWAY")
		var rtt := int(stats.get("ping", {}).get(s, 0))
		var rtt_s: String = "%3dms" % rtt if rtt > 0 else "  — "
		var path: String = "local"
		if s != run.local_slot:
			path = "direct" if not t.relayed else (
				"direct" if t.direct_to(int(t.peer_of_slot.get(s, -1))) else "relay ")
		lines.append("%-9s %-4s %s %s %5.1f/s" % [nm, st, rtt_s, path,
			float(_net_slot_rate.get(s, 0.0))])
	var relay_err: String = str(stats.get("relay_error", ""))
	var err_s: String = ("  err %s" % relay_err) if relay_err != "" else ""
	lines.append("pkts %s out/%s in  fb %d  mal %d%s" % [
		_k(int(stats.get("packets_out", 0))), _k(int(stats.get("packets_in", 0))),
		int(stats.get("direct_fallbacks", 0)), int(stats.get("malformed", 0)),
		err_s])
	if run._stalled_ticks > 0 and run._stalled_ticks >= SessionRules.STALL_NOTICE:
		var names: Array = []
		for s in run.missing_slots():
			names.append(_slot_name(s))
		lines.append("waiting on %s  %.1fs" % [", ".join(names),
			float(run._stalled_ticks) / 60.0])
	if not _net_slot_stall.is_empty():
		var parts: Array = []
		for s in _net_slot_stall.keys():
			parts.append("%s %.0f%%" % [_slot_name(int(s)), float(_net_slot_stall[s])])
		lines.append("starved by: %s" % ", ".join(parts))
	_net_text.text = "\n".join(lines)

## 1234 -> "1234", 12345 -> "12.3k": the panel's packet counts stay one word.
func _k(n: int) -> String:
	return str(n) if n < 1000 else "%.1fk" % (float(n) / 1000.0)

## The build number as a human reads it, so a dev run says so in the corner
## (0.4.2.dev) and cannot be mistaken for the release it was cut from. The
## DISPLAY form deliberately — the wire and the updater use BuildInfo.version().
func _version_string() -> String:
	return BuildInfo.display_version()

func _build_lines() -> Array:
	var lines := []
	var ls: int = run.local_slot
	var lo: Loadout = run.loadouts[ls]
	for i in lo.exploits.size():
		var r: ResolvedExploit = run.resolved[run._gid(ls, i)]
		var ex: Exploit = lo.exploits[i]
		var mods := []
		for em in ex.equipped():
			mods.append("%s%s" % [em.module.display_name,
				"" if em.rank == 1 else "·%d" % em.rank])
		if ex.vector != null and ex.trigger == null and not ex.head_is_fused():
			mods.insert(1, "(bare)")        # fires on the built-in interval
		lines.append("exploit_%02d  %s%s" % [i + 1, " + ".join(mods),
			"   [INERT]" if r.inert else "   dmg %.0f  cd %.2f  corr %.0f" % [
				r.damage, r.cooldown, r.corruption]])
	return lines

## Fixed-width slots retain the full build as a hover reference and in the
## end summary, while combat gets names, trigger and readiness at a glance.
func _refresh_build_dock() -> void:
	var ls: int = run.local_slot
	var lo: Loadout = run.loadouts[ls]
	var lines := _build_lines()
	for i in Loadout.MAX_EXPLOITS:
		var slot_ref: Dictionary = _dock_slots[i]
		var panel: PanelContainer = slot_ref["panel"]
		var head_lbl: Label = slot_ref["Head"]
		var route_lbl: Label = slot_ref["Route"]
		var stats_lbl: Label = slot_ref["Stats"]
		if i >= lo.exploits.size():
			var empty_head := "%02d  EMPTY SLOT" % (i + 1)
			if head_lbl.text != empty_head:
				head_lbl.text = empty_head
			if not is_equal_approx(head_lbl.modulate.a, 0.45):
				head_lbl.modulate.a = 0.45
			if route_lbl.text != "awaiting vector":
				route_lbl.text = "awaiting vector"
			if stats_lbl.text != "—":
				stats_lbl.text = "—"
			if panel.tooltip_text != "":
				panel.tooltip_text = ""
			continue
		var ex: Exploit = lo.exploits[i]
		var r: ResolvedExploit = run.resolved[run._gid(ls, i)]
		var equipped: Array = ex.equipped()
		if not is_equal_approx(head_lbl.modulate.a, 1.0):
			head_lbl.modulate.a = 1.0
		var title := "EMPTY" if equipped.is_empty() else String(equipped[0].module.display_name)
		var rank := 0 if equipped.is_empty() else int(equipped[0].rank)
		var head_text := "%02d  %s ·%d" % [i + 1, title, rank]
		if head_lbl.text != head_text:
			head_lbl.text = head_text
		var route := []
		for j in range(1, equipped.size()):
			route.append(String(equipped[j].module.display_name))
		var route_text := " + ".join(route) if not route.is_empty() else "built-in interval"
		if route_lbl.text != route_text:
			route_lbl.text = route_text
		var ready := "INERT" if r.inert else ("REARM" if run._fire_cd[run._gid(ls, i)] > 0.0 else "ARMED")
		var stats_text := "%s  /  DMG %.0f  /  %.2fs" % [ready, r.damage, r.cooldown]
		if stats_lbl.text != stats_text:
			stats_lbl.text = stats_text
		var inert_col := 1 if r.inert else 0
		if int(slot_ref["inert_color"]) != inert_col:
			slot_ref["inert_color"] = inert_col
			stats_lbl.add_theme_color_override("font_color", WARN if r.inert else DIM)
		var tip := String(lines[i])
		if panel.tooltip_text != tip:
			panel.tooltip_text = tip

func _bar(f: float, w: int) -> String:
	var n := int(clampf(f, 0.0, 1.0) * w)
	return "#".repeat(n) + ".".repeat(w - n)

var _cards_data: Array = []
var _fusion_buttons: Array = []
var _recipes: PanelContainer
var _recipes_body: Label
var _vignette: ColorRect
var _pause_panel: Control
var _settings: Control
## The network diagnostics panel, top-right under the tally. F1 toggles it;
## shown by default in a session. Reads transport counters and lockstep state
## every frame — presentation only, never the tick.
var _net_panel: PanelContainer
var _net_text: Label
var _net_shown := false
var _net_sample_ms := 0
var _net_sample_tick := 0
var _net_slot_recv: Dictionary = {}
var _net_slot_rate: Dictionary = {}
var _net_tick_rate := 0.0
var _net_recv_total := 0
var _net_recv_rate := 0.0
var _net_stall_total := 0
var _net_prev_stall: Dictionary = {}
## slot -> percent of the last second's stall callbacks that were waiting on
## it, computed from _net_prev_stall deltas.
var _net_slot_stall: Dictionary = {}

func _dps_bar(dmg: float, max_dmg: float, width: int = 10) -> String:
	var filled := 0
	if max_dmg > 0.0 and dmg > 0.0:
		filled = clampi(roundi(dmg / max_dmg * float(width)), 1, width)
	return "█".repeat(filled) + "░".repeat(width - filled)

func _show_brief_alert(text: String, color: Color = RANK, duration: float = FUSION_ALERT_SECONDS) -> void:
	if text.is_empty():
		return
	_fusion_alert_text = text
	_fusion_alert_color = color
	_fusion_alert_left = duration
	_refresh()

func _on_fusion_compiled(display_name: String) -> void:
	_show_brief_alert("FUSION COMPILED: %s" % display_name, RANK)

func _on_chest_opened(summary: String) -> void:
	var msg := summary.strip_edges()
	if msg.is_empty():
		msg = "CACHE CRACKED"
	_show_brief_alert(msg, RANK)

func _on_theatre_alert(message: String) -> void:
	var msg := message.strip_edges()
	if msg.is_empty():
		return
	var col := RANK if msg.contains("INTERCEPTED") else (BADGE_CYAN if msg.contains("COURIER") else WARN)
	_show_brief_alert(msg, col)

func _set_decline_base(base: String) -> void:
	if _decline == null:
		return
	_decline.text = base
	_decline.set_meta("base", base)

func _on_cards(cards: Array) -> void:
	_cards_data = cards
	_show_cards()
	_overlay.visible = true
	queue_tip(&"draft_basics", true)

func _show_cards() -> void:
	var saved_cards := _cards_data
	_clear_offer_cards()
	_cards_data = saved_cards
	_recipes.visible = false
	_set_decline_base(DECLINE_BASE)
	_reroll.visible = true
	_decline.visible = true
	_set_title("cards")
	var row: HBoxContainer = card_row()
	for ci in _cards_data.size():
		var entry: Array = _cards_data[ci]
		var buttons: Array = []
		var previews: Array = []
		var card := _make_card(entry, buttons, previews, ci)
		row.add_child(card)
		_cards.append(card)
		_card_borders.append(card.get_meta("rarity_border") if card.has_meta("rarity_border") else DIM)
		_banish_buttons.append(card.get_meta("banish_button") if card.has_meta("banish_button") else null)
		_nav.append(buttons)
		_previews.append(previews)
		_preview_labels.append(card.get_meta("preview") if card.has_meta("preview") else null)
	# Hovering moves the highlight, so the mouse and the keyboard never disagree
	# about what Enter would press.
	for ci in _nav.size():
		var list: Array = _nav[ci]
		for bi in list.size():
			var btn := list[bi] as Button
			if not btn.has_meta("hover_bound"):
				btn.mouse_entered.connect(_hover_button.bind(ci, btn))
				btn.set_meta("hover_bound", true)
	_refresh_offer_affordability()
	_reset_selection()

## The cards are rebuilt on every offer, so the selection is too. Index 0 of an
## enabled-only list is always a legal target; a card with no legal row at all
## is skipped, and if none of them has one there is only decline left.
## One decline path for both input devices and both screens. _activate() routes
## Enter through the button's own `pressed` signal precisely so the keyboard and
## the mouse cannot diverge; patching only KEY_ESCAPE would have reopened that
## gap from the other side, leaving every click calling decline_card() on a
## fusion screen — which never clears _pending_fusions and wrongly decrements
## pending_levels.
func _decline_current() -> void:
	if _route_screen:
		return
	if _fusion_buttons.is_empty():
		run.decline_card()
	else:
		_fusion_buttons = []
		run.decline_fusion()

func _reroll_current() -> void:
	if _route_screen or not _fusion_buttons.is_empty():
		return
	if run != null:
		run.reroll_offer()

## The one screen this feature adds. It reuses the level-up overlay wholesale —
## same row, same highlight, same keys — because a second navigation model for a
## screen that appears once or twice a run is a second thing to get wrong.
## The local slot has answered its offer; teammates have not. The overlay stays
## up — the world is still held — but shows only the wait, never another
## player's cards: the HUD renders local_slot and nothing else.
func _clear_offer_cards() -> void:
	_route_screen = false
	if _reroll != null:
		_reroll.visible = false
	if _decline != null:
		_decline.visible = true
		_set_decline_base(DECLINE_BASE)
	_cards_data = []
	_fusion_buttons = []
	var row: HBoxContainer = card_row()
	for c in row.get_children():
		row.remove_child(c)
		c.queue_free()
	_cards.clear()
	_card_borders.clear()
	_banish_buttons.clear()
	_nav.clear()
	_previews.clear()
	_preview_labels.clear()

func _on_waiting(unresolved: int) -> void:
	_clear_offer_cards()
	if run.route_pending:
		_on_route()
		return
	if unresolved <= 0:
		return
	_decline.visible = false
	_title_kind = ""
	_overlay.get_node("Title").text = "  waiting for %d…" % unresolved
	_overlay.visible = true

func _on_fusion(matches: Array) -> void:
	_clear_offer_cards()
	_recipes.visible = false
	_reroll.visible = false
	_decline.visible = true
	_set_decline_base(DRAFT_CARDS_BASE if (run != null and run.is_round_fusion_open()) else DECLINE_BASE)
	_set_title("fusion")
	queue_tip(&"fusion_ready", true)
	var row: HBoxContainer = card_row()
	for i in matches.size():
		var ei: int = matches[i][0]
		var rec = matches[i][1]
		# A PanelContainer, like _make_card produces: _apply_highlight hard-casts
		# every entry of _cards to PanelContainer, and a VBoxContainer there
		# yields null and takes the first offer down with a script error.
		var card := PanelContainer.new()
		var body := VBoxContainer.new()
		body.add_theme_constant_override("separation", 6)
		card.add_child(body)
		var head := _mono(20)
		head.text = rec.fused.display_name
		body.add_child(head)
		var from := _mono(13)
		from.text = "%s + %s + %s" % [rec.vector_id, rec.trigger_id,
			rec.payload_id]
		from.add_theme_color_override("font_color", DIM)
		body.add_child(from)
		var b := Button.new()
		b.custom_minimum_size = Vector2(0, 34)
		b.focus_mode = Control.FOCUS_NONE
		b.text = " * compile into exploit_%02d" % (ei + 1)
		b.set_meta("base", b.text)
		b.pressed.connect(run.choose_fusion.bind(i))
		body.add_child(b)
		row.add_child(card)
		_cards.append(card)
		_card_borders.append(DIM)
		_nav.append([b])
		_fusion_buttons.append(b)
	_fusion_buttons.append(decline_button())
	# Hover moves the highlight, exactly as _show_cards wires it, under a comment
	# saying it exists so the mouse and the keyboard never disagree about what
	# Enter would press. A fusion screen without it reintroduces that gap.
	for ci in _nav.size():
		var list: Array = _nav[ci]
		for bi in list.size():
			var btn := list[bi] as Button
			btn.mouse_entered.connect(_hover_button.bind(ci, btn))
			btn.set_meta("hover_bound", true)
	_overlay.visible = true
	_reset_selection()

## One line per recipe the player could actually assemble, with a mark per slot
## against what the loadout holds right now. Recipes whose modules are still
## locked are omitted entirely — the point of the panel is to show what is
## within reach, and a wall of unreachable rows is the opposite of that.
##
## A slot counts as filled once the module is held at Exploit.FUSION_MIN_RANK,
## and [READY] appears strictly when a single exploit row passes lo.can_fuse()
## (never when three rank-3 constituents sit on separate rows).
func recipe_lines() -> Array:
	var unlocked := {}
	var lo: Loadout = run.loadouts[run.local_slot]
	for m in run._unlocked[run.local_slot]:
		unlocked[m.id] = true
	var out := []
	for r in RecipeTable.all():
		if not (unlocked.has(r.vector_id) and unlocked.has(r.trigger_id)
				and unlocked.has(r.payload_id)):
			continue
		var marks := ""
		for id in [r.vector_id, r.trigger_id, r.payload_id]:
			var at: Array = lo._slot_holding(id)
			if at.is_empty():
				marks += "[ ]"
			else:
				var em: EquippedModule = lo.exploits[at[0]].at(at[1])
				marks += "[x]" if em.rank >= Exploit.FUSION_MIN_RANK else "[-]"
		var ready := false
		for ei in lo.exploits.size():
			if lo.can_fuse(ei, r.fused):
				ready = true
				break
		var suffix := "  [READY]" if ready else ""
		out.append("%s  %-18s %s + %s + %s%s" % [marks, r.fused.display_name,
			r.vector_id, r.trigger_id, r.payload_id, suffix])
	return out

func fusion_buttons() -> Array:
	return _fusion_buttons

func _reset_selection() -> void:
	_col = 0
	_row = 0
	_on_decline = false
	_bottom_idx = 0
	while _col < _nav.size() and (_nav[_col] as Array).is_empty():
		_col += 1
	if _col >= _nav.size():
		_col = 0
		_on_decline = true
		_bottom_idx = 0
	_apply_highlight()

const COLUMN_NAMES := ["VECTOR", "TRIGGER", "PAYLOAD"]

## One colour and one mark per outcome. Placing and founding a row are both
## "nothing is lost" but they are not the same move — founding spends one of the
## MAX_EXPLOITS rows — so they read differently.
const RANK := Color(1.0, 0.86, 0.35)
const NEW_ROW := Color(0.45, 0.72, 1.0)
const OFF := Color(0.18, 0.26, 0.22)

## Three squares, one per exploit column, this module's own filled. The card
## answers WHERE before it answers what, because with a single slot per column
## the column plus the row is the entire placement — which is what collapses the
## old module-then-slot pair of clicks into one.
func _column_marks(slot: int) -> Control:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 5)
	for i in COLUMN_NAMES.size():
		var sq := Panel.new()
		sq.custom_minimum_size = Vector2(13, 13)
		var sb := StyleBoxFlat.new()
		sb.bg_color = FG if i == slot else Color(0, 0, 0, 0)
		sb.border_color = FG if i == slot else OFF
		sb.set_border_width_all(1)
		sq.add_theme_stylebox_override("panel", sb)
		row.add_child(sq)
	var l := _mono(11)
	l.text = "  " + COLUMN_NAMES[slot]
	l.add_theme_color_override("font_color", DIM)
	row.add_child(l)
	return row

## One button per exploit row, and every one of them is terminal: pressing it
## places the module. `target` is null when this row is no legal home for it,
## which after the column is fixed can only be a max-rank duplicate, an id
## already held elsewhere, or a trigger that would leave the board with nothing
## firing on its own — all three worth naming rather than greying out silently.
func _row_button(m: Module, e: int, target, rank_delta: int = 1) -> Button:
	var b := Button.new()
	b.custom_minimum_size = Vector2(0, 32)
	b.add_theme_font_size_override("font_size", 12)
	b.alignment = HORIZONTAL_ALIGNMENT_LEFT
	var sl := Exploit.slot_index_of(int(m.slot))
	var lo: Loadout = run.loadouts[run.local_slot]
	var founded: bool = e < lo.exploits.size()
	var ex: Exploit = lo.exploits[e] if founded else null
	var occupant: EquippedModule = ex.at(sl) if ex != null else null

	var mark := "·"
	var detail := ""
	var tint := OFF
	if target == null:
		if occupant != null and occupant.module.id == m.id:
			detail = "%s at max rank" % occupant.module.display_name
		elif lo.strands_auto_fire(m, e):
			# Not "the last interval": the source being protected is often a
			# BARE row, which holds no trigger module to name.
			detail = "keep one auto-firing weapon"
		elif lo.holds(m.id) >= 0:
			detail = "held in exploit_%02d" % (lo.holds(m.id) + 1)
		else:
			detail = "no room"
	else:
		match target.action:
			Loadout.Rule.RANK_UP:
				mark = "^"
				detail = "rank %d -> %d" % [occupant.rank,
					mini(occupant.rank + maxi(1, rank_delta), m.max_rank)]
				tint = RANK
			Loadout.Rule.REPLACE:
				mark = "x"
				detail = "replace %s" % target.victim.display_name
				tint = WARN
			_:
				if founded:
					mark = "+"
					detail = "empty slot"
					tint = FG
				else:
					mark = "*"
					detail = "new row"
					tint = NEW_ROW

	b.text = " %s  exploit_%02d   %s" % [mark, e + 1, detail]
	# Kept so the highlight can restyle and re-mark this button later without
	# rebuilding it or reverse-engineering which outcome it represents.
	b.set_meta("base", b.text)
	b.set_meta("tint", tint)
	# The engine's own focus navigation would fight the grid below, and the grid
	# is what knows that a card is a module and a row is an exploit.
	b.focus_mode = Control.FOCUS_NONE
	if target == null:
		b.disabled = true
		b.add_theme_stylebox_override("disabled", _panel(OFF))
		b.add_theme_color_override("font_disabled_color", OFF)
	else:
		for state in ["normal", "hover", "pressed", "focus"]:
			b.add_theme_stylebox_override(state, _panel(tint))
		for state in ["font_color", "font_hover_color", "font_pressed_color"]:
			b.add_theme_color_override(state, tint)
		b.pressed.connect(func(): run.choose_card(m, target))
	return b

## Eats the slack between a card's text and its buttons, so the buttons sit on
## the bottom edge whatever the stats line above them runs to.
func _spacer() -> Control:
	var c := Control.new()
	c.size_flags_vertical = Control.SIZE_EXPAND_FILL
	return c

func _card_code(card_index: int, m) -> int:
	if run == null:
		return OfferManager.SALVAGE_CODE
	var open: Dictionary = run.offers.open[run.local_slot]
	if not open.is_empty():
		var kind: int = int(open.get("kind", -1))
		if kind != OfferManager.OfferKind.FUSION and kind != OfferManager.OfferKind.ROUTE:
			var contents: PackedInt32Array = open.get("contents", PackedInt32Array())
			if card_index >= 0 and card_index < contents.size():
				return int(contents[card_index])
	return run._encode_card(m)

func _rarity_border(rarity: int) -> Color:
	match rarity:
		OfferManager.Rarity.RARE:
			return RARITY_RARE_COLOR
		OfferManager.Rarity.EPIC:
			return RARITY_EPIC_COLOR
		_:
			return DIM

func _make_recipe_badge(lo: Loadout, m: Module, targets: Array, rank_delta: int) -> Label:
	var badge: Dictionary = RecipeTable.card_badge(lo, m, rank_delta)
	if badge.is_empty():
		return null
	var row_tag: String = (" [ROW %d]" % (int(badge[&"row"]) + 1)) if targets.size() > 1 else ""
	var fused_name: String = String(badge.get(&"fused", ""))
	var text := ""
	var col := BADGE_CYAN
	match badge.get(&"kind", &""):
		&"ready":
			text = "FUSION READY%s: %s" % [row_tag, fused_name]
			col = RANK
		&"completes":
			text = "COMPLETES%s: %s" % [row_tag, fused_name]
			col = BADGE_CYAN
		&"progress":
			text = "RECIPE %d/3%s -> %s" % [int(badge.get(&"count", 2)), row_tag, fused_name]
			col = BADGE_MUTED_CYAN
		_:
			return null
	var lbl := _mono(11)
	lbl.name = "RecipeBadge"
	lbl.text = text
	lbl.add_theme_color_override("font_color", col)
	return lbl

## `out_buttons` collects this card's pressable rows, in the order they are laid
## out, and `out_previews` the resolved comparison for each of them — the two
## stay index-aligned because the keyboard indexes rows through `_nav` and reads
## the comparison with the same number. Gathered while building rather than by
## walking children afterwards: the builder already knows which rows are legal,
## and a walker would have to re-derive it from the node tree.
func _make_card(entry: Array, out_buttons: Array, out_previews: Array = [],
		card_index: int = 0) -> Control:
	var m = entry[0]
	var targets: Array = entry[1]
	var rarity: int = int(entry[2]) if entry.size() >= 3 else OfferManager.Rarity.STANDARD
	if m == null:
		rarity = OfferManager.Rarity.STANDARD
	var rank_delta: int = rarity + 1
	var card := PanelContainer.new()
	card.set_meta("rarity_border", _rarity_border(rarity))
	# A minimum height, and a spacer above the buttons in every branch below.
	# HBoxContainer already stretches all three cards to the tallest one, so
	# without the spacer a card with a short stats line floats its buttons up
	# and the rows of buttons no longer line up across the screen. The height
	# carries one 32 px button plus 5 px separation per exploit row, the compact
	# banish footer, plus the fixed comparison block — reserved rather than
	# fitted, so navigating from a one-line diff to a five-line one does not
	# move the buttons under the cursor.
	card.custom_minimum_size = Vector2(286,
		150.0 + 37.0 * Loadout.MAX_EXPLOITS + PREVIEW_LINE_H * PREVIEW_MAX_LINES)
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 5)
	card.add_child(box)

	if m == null:
		var t := _mono(13)
		t.text = "[ salvage ]\n\nno module fits"
		box.add_child(t)
		box.add_child(_spacer())
		var b := Button.new()
		b.text = " +50 salvage"
		b.alignment = HORIZONTAL_ALIGNMENT_LEFT
		b.custom_minimum_size = Vector2(0, 32)
		b.add_theme_font_size_override("font_size", 12)
		b.focus_mode = Control.FOCUS_NONE
		b.set_meta("base", b.text)
		b.set_meta("tint", DIM)
		for state in ["normal", "hover", "pressed", "focus"]:
			b.add_theme_stylebox_override(state, _panel(DIM))
		b.pressed.connect(func(): run.choose_card(null, null))
		box.add_child(b)
		out_buttons.append(b)
		return card

	box.add_child(_column_marks(int(m.slot)))
	var name_label := _mono(16)
	name_label.text = m.display_name
	box.add_child(name_label)
	if rarity == OfferManager.Rarity.RARE:
		var rlbl := _mono(11)
		rlbl.name = "RarityBadge"
		rlbl.text = "[OVERCLOCKED +2]"
		rlbl.add_theme_color_override("font_color", RARITY_RARE_COLOR)
		box.add_child(rlbl)
	elif rarity == OfferManager.Rarity.EPIC:
		var rlbl := _mono(11)
		rlbl.name = "RarityBadge"
		rlbl.text = "[ZERO-DAY +3]"
		rlbl.add_theme_color_override("font_color", RARITY_EPIC_COLOR)
		box.add_child(rlbl)
	var badge_lbl := _make_recipe_badge(run.loadouts[run.local_slot], m, targets, rank_delta)
	if badge_lbl != null:
		box.add_child(badge_lbl)
	# Show the resolved comparison instead of raw contributions. A bounded
	# scrollable region keeps every replacement loss available without moving
	# the row buttons as the selection changes.
	var preview := RichTextLabel.new()
	preview.add_theme_font_size_override("normal_font_size", 11)
	preview.add_theme_color_override("default_color", FG)
	preview.custom_minimum_size = Vector2(258, PREVIEW_LINE_H * PREVIEW_MAX_LINES)
	preview.scroll_active = true
	box.add_child(preview)
	card.set_meta("preview", preview)
	box.add_child(_spacer())

	# At most one target per row now, so a row and a button are the same thing.
	var by_row := {}
	for t in targets:
		by_row[t.exploit] = t
	for e in Loadout.MAX_EXPLOITS:
		var t = by_row.get(e)
		var rb := _row_button(m, e, t, rank_delta)
		box.add_child(rb)
		if not rb.disabled:
			out_buttons.append(rb)
			out_previews.append(_preview_text(m, t, rank_delta))

	var code := _card_code(card_index, m)
	if OfferManager.is_banishable_code(code, run._modules.size(), run._recipes.size()):
		var banishes_left: int = int(run.offers.banishes_left[run.local_slot])
		var bb := Button.new()
		bb.name = "Banish"
		bb.text = " Banish (%d)" % banishes_left
		bb.alignment = HORIZONTAL_ALIGNMENT_LEFT
		bb.custom_minimum_size = Vector2(0, 26)
		bb.add_theme_font_size_override("font_size", 11)
		bb.focus_mode = Control.FOCUS_NONE
		bb.set_meta("base", bb.text)
		bb.set_meta("tint", WARN)
		bb.pressed.connect(run.banish_card.bind(card_index))
		bb.mouse_entered.connect(_hover_button.bind(card_index, bb))
		bb.set_meta("hover_bound", true)
		bb.disabled = banishes_left <= 0
		if bb.disabled:
			bb.add_theme_stylebox_override("disabled", _panel(OFF))
			bb.add_theme_color_override("font_disabled_color", OFF)
		else:
			out_buttons.append(bb)
			out_previews.append("Banish this module for the rest of the run.")
		box.add_child(bb)
		card.set_meta("banish_button", bb)
	return card

## The trigger conditions as a player reads them, in enum order.
const TRIGGER_WORDS := ["interval", "on kill", "on hit", "on damage taken",
	"on low integrity", "on flip", "on level up"]

## The resolved fields worth naming, with the precision each is read in. NOT
## every STAT_KEY: a diff across all of them buries the two numbers that
## changed under twenty that did not.
const PREVIEW_FIELDS := [
	[&"damage", "damage", "%.1f"],
	[&"corruption", "corruption", "%.1f"],
	[&"radius", "radius", "%.0f"],
	[&"knockback", "knockback", "%.0f"],
	[&"travel", "travel", "%.0f"],
	[&"projectile_speed", "speed", "%.0f"],
	[&"pierce", "pierce", "%.0f"],
	[&"chain_count", "chain", "%.0f"],
	[&"split_count", "split", "%.0f"],
	[&"orbit_count", "orbit", "%.0f"],
	[&"burst", "burst", "%.0f"],
	[&"blast_radius", "blast", "%.0f"],
	[&"lifesteal", "lifesteal", "%.2f"],
	[&"execute_below", "execute", "%.2f"],
	[&"slow_amount", "slow", "%.2f"],
	[&"slow_duration", "slow time", "%.1fs"],
	[&"homing", "homing", "%.1f"],
	[&"shield", "shield", "%.0f"],
	[&"shield_rearm", "shield rearm", "%.2fs"],
	[&"ward_armor", "ward armor", "%.1f"],
	[&"ward_defense", "ward defense", "%.0f"],
	[&"ward_clock_speed", "ward speed", "%.0f"],
	[&"ward_duration", "ward time", "%.1fs"],
	[&"botnet_cap", "botnet", "%.0f"],
	[&"botnet_lifetime", "botnet time", "%.1fs"],
	[&"botnet_damage_ratio", "botnet dmg", "%.2f"],
]
## Nine visible lines; longer comparisons scroll rather than hiding losses.
const PREVIEW_MAX_LINES := 9
const PREVIEW_LINE_H := 17

## A detached copy of one row, ranks included. The preview must never touch the
## live loadout: it runs while the choice is still only highlighted, and the
## pick itself is a STAGED input record that the tick applies later.
func _clone_row(ex: Exploit) -> Exploit:
	var out := Exploit.new()
	for sl in Exploit.SLOT_COUNT:
		var em := ex.at(sl)
		if em != null:
			out.set_at(sl, EquippedModule.new(em.module, em.rank))
	return out

## What this row would actually become, compiled twice through the real build
## layer rather than described from the module's raw stats.
##
## The card used to print the module's own contributions — "cadence x0.70",
## "damage +3.00" — which is not what the player gets: a rank scales it, the
## row's other modules fold with it, the player's own multipliers scale the
## total, and two floors clamp the result. Compiling a clone means the number
## on the card is the number the run will hold, and there is no second copy of
## the arithmetic to drift from Compiler.build.
func _preview_text(m: Module, target, rank_delta: int = 1) -> String:
	if target == null:
		return ""
	var lo: Loadout = run.loadouts[run.local_slot]
	var live: Exploit = lo.exploits[target.exploit] \
		if target.exploit < lo.exploits.size() else Exploit.new()
	var after_ex := _clone_row(live)
	var sim := Loadout.new()
	sim.mult = lo.mult
	sim.exploits = [after_ex]
	var overflow: int = sim.place_at(m, 0, target.slot, rank_delta)
	var comparison := Loadout.new()
	comparison.mult = lo.mult
	comparison.exploits = [live, sim.exploits[0]]
	var compiled := comparison.compile_all()
	var before: ResolvedExploit = compiled[0]
	var after: ResolvedExploit = compiled[1]
	var lines := []
	if after.inert:
		lines.append("no vector: this row will not fire")
	else:
		# An event trigger's cooldown is a CEILING on how often the condition
		# may fire it, never a promise of a shot every N seconds.
		var word := "every" if after.trigger_kind == Module.TriggerKind.INTERVAL \
			else "at most every"
		if before.inert:
			lines.append("starts firing %s %.2fs" % [word, after.cooldown])
		else:
			if after.trigger_kind != before.trigger_kind:
				lines.append("fires %s -> %s" % [
					TRIGGER_WORDS[before.trigger_kind],
					TRIGGER_WORDS[after.trigger_kind]])
			if absf(after.cooldown - before.cooldown) > 1e-6:
				lines.append("%s %.2fs -> %.2fs" % [
					word, before.cooldown, after.cooldown])
			else:
				lines.append("%s %.2fs, unchanged" % [word, after.cooldown])
	for f in PREVIEW_FIELDS:
		var b := float(before.get(f[0]))
		var a := float(after.get(f[0]))
		if absf(a - b) <= 1e-6:
			continue
		lines.append("%s %s -> %s" % [f[1], f[2] % b, f[2] % a])
	if overflow > 0:
		lines.append("Overflow: +%d salvage" % (overflow * OfferManager.OVERFLOW_SALVAGE))
	return "\n".join(lines)

## A run summary rather than a verdict line. This is where a run becomes
## something the player can compare against the next one; _on_end already
## printed subnet, kills and flips, so this is an improvement on a real starting
## point rather than a rescue.
func _on_end(won: bool, salvage: int) -> void:
	_overlay.visible = false
	if _recipes != null:
		_recipes.visible = false
	if _pause_panel != null:
		_pause_panel.visible = false
	if _settings != null:
		_settings.visible = false
	if run != null:
		run.user_paused = false
	var t: Label = _end.get_node("Text")
	var sub_limit: float = SessionRules.TURBO_SUBNET_SECONDS if run.turbo_mode else SpawnDirector.SUBNET_SECONDS
	var elapsed: float = maxf(0.0, sub_limit - run.time_left())
	var head := "  CORE BREACHED" if won else "  PROCESS TERMINATED"
	var mode_tags := _mode_tags()
	if not mode_tags.is_empty():
		head += "   [%s]" % " / ".join(mode_tags)
	var ls: int = run.local_slot
	var seed_val := int(run._session.descriptor.get("seed", 0)) if run._session != null else 0
	var raw_prog: Variant = run._program[ls] if ls >= 0 and ls < run._program.size() else "operator"
	var prog_id := ProgramTable.clean(raw_prog)
	var summary := BuildShare.summarize_loadout(
		run.loadouts[ls], seed_val, prog_id, run.security_level, run.turbo_mode)
	var report: Array = run.exploit_report(ls)
	var breakdown := BuildShare.damage_breakdown(report, 10)
	var archetype := BuildShare.classify_archetype(summary, breakdown)
	_last_share_code = BuildShare.encode(summary)
	if _copy_code_button != null:
		var has_clip := DisplayServer.has_feature(DisplayServer.FEATURE_CLIPBOARD)
		_copy_code_button.disabled = not has_clip
		_copy_code_button.text = "COPY CODE" if has_clip else "NO CLIPBOARD"
	var rows := [
		"  archetype      %s" % archetype,
		"  build code     %s" % _last_share_code,
		"",
		"  outcome        %-26s  subnet   %d of %d" % [
			"ICE terminated" if won else "died on subnet %d" % run.subnet,
			run.subnet, SpawnDirector.CAMPAIGN_SUBNETS],
		"  time in subnet %-26s  level    %d" % [
			"%d:%02d" % [int(elapsed) / 60, int(elapsed) % 60], run.level],
		"  kills          %-26d  flips    %d" % [run.kills[ls], run.flips[ls]],
		"  salvage        %s" % ("%d banked" % salvage if won else
			"lost since the last clear"),
		"",
		"  final build",
	]
	# Tolerates a run that ended holding fewer than three: indexing three
	# unconditionally is how a summary crashes the screen it summarises.
	var bl := _build_lines()
	if bl.is_empty():
		rows.append("    (none)")
	else:
		for line in bl:
			rows.append("    " + line)
	if not breakdown.is_empty():
		var max_dmg: float = float(breakdown[0].get("damage", 0.0))
		rows.append("")
		rows.append("  exploit breakdown")
		rows.append("    %-20s  %-10s  %-17s  %8s  %10s  %6s  %5s" % [
			"EXPLOIT", "PEAK", "SHARE", "DMG", "DPS", "K", "F"])
		for entry in breakdown:
			var ename := "%s R%d" % [String(entry.get("vector_name", "?")), int(entry.get("rank", 1))]
			var dmg := float(entry.get("damage", 0.0))
			var dps := float(entry.get("dps", 0.0))
			var k := int(entry.get("kills", 0))
			var fl := int(entry.get("flips", 0))
			var share_bar := String(entry.get("ascii_bar", "[░░░░░░░░░░] 0%"))
			rows.append("    %-20s  %s  %-17s  %8d  %8.1f/s  %5dK  %4dF" % [
				ename, _dps_bar(dmg, max_dmg, 10), share_bar, roundi(dmg), dps, k, fl])
	t.text = head + "\n" + "\n".join(rows)
	t.add_theme_color_override("font_color", FG if won else WARN)
	_end.visible = true

func _copy_build_code() -> void:
	if _last_share_code.is_empty():
		return
	if DisplayServer.has_feature(DisplayServer.FEATURE_CLIPBOARD):
		DisplayServer.clipboard_set(_last_share_code)
		if _copy_code_button != null:
			_copy_code_button.text = "COPIED"

func _restart() -> void:
	get_tree().change_scene_to_file("res://scenes/main.tscn")

# ------------------------------------------------------- keyboard selection ---

## The button Enter would press, or null when there is nothing to press.
func highlighted() -> Button:
	if _on_decline:
		var bottom := _bottom_buttons()
		if bottom.is_empty():
			return null
		return bottom[clampi(_bottom_idx, 0, bottom.size() - 1)]
	if _col < 0 or _col >= _nav.size():
		return null
	var list: Array = _nav[_col]
	return list[_row] if _row >= 0 and _row < list.size() else null

## The card strip and the bottom action buttons, so their placement is assertable.
func card_row() -> Control:
	return _overlay.get_node("Column/Row")

func reroll_button() -> Button:
	return _reroll

func decline_button() -> Button:
	return _decline

func banish_buttons() -> Array:
	return _banish_buttons

func _bottom_buttons() -> Array:
	var out: Array = []
	if _reroll != null and _reroll.visible and not _reroll.disabled:
		out.append(_reroll)
	if _decline != null and _decline.visible and not _decline.disabled:
		out.append(_decline)
	return out

## Keep Reroll and Banish labels, disabled state, and navigation membership in
## sync with live run state — called from _show_cards, _refresh, and _process
## while the overlay is visible (even while run.paused == true).
func _refresh_offer_affordability() -> void:
	if run == null or _overlay == null or (not _overlay.visible and _cards_data.is_empty()):
		return
	if _route_screen or not _fusion_buttons.is_empty():
		return
	var ls: int = run.local_slot
	var open: Dictionary = run.offers.open[ls]
	var rerolls_left: int = int(run.offers.rerolls_left[ls])
	var banishes_left: int = int(run.offers.banishes_left[ls])
	var paid_rerolls: int = int(open.get("paid_rerolls", 0)) if not open.is_empty() else 0
	var was_sel := highlighted()
	var need_rehighlight := false

	if _reroll != null and _reroll.visible:
		var base := ""
		var can_reroll := false
		if rerolls_left > 0:
			base = " Reroll (%d free)" % rerolls_left
			can_reroll = true
		else:
			var cost: int = OfferManager.reroll_cost(paid_rerolls)
			base = " Reroll (%d salvage)" % cost
			can_reroll = paid_rerolls < OfferManager.PAID_REROLL_MAX \
				and run.spendable_salvage() >= cost
		var prev_base: String = _reroll.get_meta("base", "")
		var prev_disabled: bool = _reroll.disabled
		if prev_base != base or prev_disabled != (not can_reroll):
			_reroll.set_meta("base", base)
			_reroll.disabled = not can_reroll
			if _reroll.disabled:
				_reroll.text = base
				_reroll.add_theme_stylebox_override("disabled", _panel(OFF))
				_reroll.add_theme_color_override("font_disabled_color", OFF)
			if _on_decline:
				var bottom := _bottom_buttons()
				if bottom.is_empty():
					_on_decline = false
					_bottom_idx = 0
				else:
					var kept := bottom.find(was_sel)
					_bottom_idx = kept if kept >= 0 else clampi(_bottom_idx, 0, bottom.size() - 1)
			need_rehighlight = true

	for ci in _banish_buttons.size():
		var bb = _banish_buttons[ci]
		if bb == null:
			continue
		var btn := bb as Button
		var b_base := " Banish (%d)" % banishes_left
		var b_disabled := banishes_left <= 0
		var prev_b_base: String = btn.get_meta("base", "")
		var prev_b_disabled: bool = btn.disabled
		if prev_b_base != b_base or prev_b_disabled != b_disabled:
			btn.set_meta("base", b_base)
			btn.disabled = b_disabled
			var list: Array = _nav[ci] if ci < _nav.size() else []
			var idx := list.find(btn)
			if b_disabled:
				btn.text = b_base
				btn.add_theme_stylebox_override("disabled", _panel(OFF))
				btn.add_theme_color_override("font_disabled_color", OFF)
				if idx >= 0:
					list.remove_at(idx)
					if ci < _previews.size() and idx < (_previews[ci] as Array).size():
						(_previews[ci] as Array).remove_at(idx)
					if not _on_decline and _col == ci:
						if list.is_empty():
							_on_decline = true
							_bottom_idx = 0
							_row = 0
						else:
							_row = mini(_row, list.size() - 1)
			else:
				if idx < 0 and ci < _nav.size():
					list.append(btn)
					if ci < _previews.size():
						(_previews[ci] as Array).append(
							"Banish this module for the rest of the run.")
			need_rehighlight = true

	if need_rehighlight:
		_apply_highlight()

## Down past the last row (and Banish) lands on the bottom strip (Reroll /
## Decline), and once more wraps to the top, so every option is reachable
## without knowing a shortcut exists.
func _move_row(delta: int) -> void:
	if _route_screen:
		return
	var bottom := _bottom_buttons()
	var bn := bottom.size()
	if _nav.is_empty():
		if bn > 0:
			_on_decline = true
			_bottom_idx = posmod(_bottom_idx + delta, bn)
			_apply_highlight()
		return
	var n: int = (_nav[_col] as Array).size()
	var total := n + bn
	if total == 0:
		return
	var at := (n + clampi(_bottom_idx, 0, maxi(0, bn - 1))) if _on_decline else _row
	at = posmod(at + delta, total)
	if at >= n:
		_on_decline = true
		_bottom_idx = at - n
		_row = 0
	else:
		_on_decline = false
		_bottom_idx = 0
		_row = at
	_apply_highlight()

## Sideways picks a different MODULE, or moves between Reroll and Decline when
## on the bottom strip with both active. Cards with no legal row at all are
## passed over rather than landed on.
func _move_card(delta: int) -> void:
	if _on_decline:
		var bottom := _bottom_buttons()
		if bottom.size() > 1:
			_bottom_idx = posmod(_bottom_idx + delta, bottom.size())
			_apply_highlight()
			return
	if _nav.is_empty():
		return
	var was_decline := _on_decline
	_on_decline = false
	_bottom_idx = 0
	for _try in _nav.size():
		_col = posmod(_col + delta, _nav.size())
		if not (_nav[_col] as Array).is_empty():
			break
	var n: int = (_nav[_col] as Array).size()
	if n == 0:
		_on_decline = true          # no card has a legal row; only bottom strip left
	else:
		_row = 0 if was_decline else mini(_row, n - 1)
	_apply_highlight()

func _activate() -> void:
	var b := highlighted()
	# Through the button's own signal, so the keyboard and the mouse take
	# exactly the same path into choose_card.
	if b != null and not b.disabled:
		b.pressed.emit()

func _hover(card: int, row: int) -> void:
	if card < 0 or card >= _nav.size():
		return
	var list: Array = _nav[card]
	if row < 0 or row >= list.size():
		return
	if not _route_screen and (list[row] as Button).disabled:
		return
	_col = card
	_row = row
	_on_decline = false
	_bottom_idx = 0
	_apply_highlight()

func _hover_button(card: int, btn: Button) -> void:
	if card < 0 or card >= _nav.size():
		return
	var idx: int = (_nav[card] as Array).find(btn)
	if idx >= 0:
		_hover(card, idx)

func _hover_reroll() -> void:
	if _reroll == null or not _reroll.visible or _reroll.disabled:
		return
	var idx := _bottom_buttons().find(_reroll)
	if idx < 0:
		return
	_on_decline = true
	_bottom_idx = idx
	_apply_highlight()

func _hover_decline() -> void:
	if _decline == null or not _decline.visible or _decline.disabled:
		return
	var idx := _bottom_buttons().find(_decline)
	if idx < 0:
		return
	_on_decline = true
	_bottom_idx = idx
	_apply_highlight()

## The selected card is lit and the others dimmed, and inside it the selected
## row is marked and brightened. Rarity border hues (cyan for RARE, gold for
## EPIC) are preserved across highlight transitions rather than clobbered to
## FG/DIM.
func _apply_highlight() -> void:
	for ci in _cards.size():
		var lit: bool = ci == _col and not _on_decline
		var base_border: Color = _card_borders[ci] if ci < _card_borders.size() else DIM
		var border_col: Color
		if base_border == DIM:
			border_col = FG if lit else DIM
		elif lit:
			border_col = base_border
		else:
			border_col = Color(base_border.r * 0.65, base_border.g * 0.65,
				base_border.b * 0.65, 0.85)
		(_cards[ci] as PanelContainer).add_theme_stylebox_override(
			"panel", _panel(border_col, 2 if lit else 1))
		# The comparison belongs to the row the highlight is ON, so it is
		# written here rather than baked into the button: it follows the
		# selection whether the mouse or the keyboard moved it, and an unlit
		# card shows none — three sets of numbers at once is not a comparison.
		if ci < _preview_labels.size() and _preview_labels[ci] != null:
			var text := ""
			if lit and ci < _previews.size():
				var rows: Array = _previews[ci]
				if _row >= 0 and _row < rows.size():
					text = rows[_row]
			var preview := _preview_labels[ci] as RichTextLabel
			preview.text = text
			preview.scroll_to_line(0)
	var sel := highlighted()
	for ci in _nav.size():
		for b in _nav[ci]:
			_mark(b, b == sel)
	if _reroll != null and _reroll.visible:
		if _reroll.disabled:
			_reroll.text = _reroll.get_meta("base", _reroll.text)
			_reroll.add_theme_stylebox_override("disabled", _panel(OFF))
			_reroll.add_theme_color_override("font_disabled_color", OFF)
		else:
			_mark(_reroll, _reroll == sel)
	if _decline != null and _decline.visible:
		_mark(_decline, _decline == sel)

func _mark(b: Button, on: bool) -> void:
	var base: String = b.get_meta("base", b.text)
	var tint: Color = b.get_meta("tint", FG)
	b.text = (">" + base.substr(1)) if on else base
	var col := tint if on else tint.darkened(0.15 if _route_screen else 0.45)
	for state in ["normal", "hover", "pressed", "focus"]:
		b.add_theme_stylebox_override(state, _panel(col, 2 if on else 1))
	for state in ["font_color", "font_hover_color", "font_pressed_color"]:
		b.add_theme_color_override(state, col)

## Actions, not keycodes. An InputEventJoypadButton has no keycode, so a
## keycode match meant a gamepad player could walk and pause but never navigate,
## confirm or decline a level-up — unable to operate the build system the game
## is named for.
func _input(e: InputEvent) -> void:
	InputPrompts.observe(e,
		Input.get_joy_name(e.device) if InputPrompts.is_joy_event(e) else "")
	_sync_prompts()
	if e.is_echo():
		return
	var shortcut := _shortcut_edge(e)
	var handled := true
	if e.is_action_pressed("restart") and _end.visible:
		_restart()
	elif e.is_action_pressed("cancel"):
		_route_cancel()
	elif e.is_action_pressed("pause") and _can_pause():
		_toggle_pause()
	elif e.is_action_pressed("netinfo") and _net_panel != null \
			and run != null and run._session != null \
			and run._session.role != NetworkSession.Role.SOLO:
		_toggle_netinfo()
	elif e.is_action_pressed("radar") and not _end.visible \
			and (_settings == null or not _settings.visible):
		_toggle_radar()
	elif _drawer != null and e.is_action_pressed("recipes") and not _overlay.visible \
			and not _end.visible and not _pause_panel.visible and not _settings.visible:
		# No draft ever opens in the bench, so the recipes button is free to hand
		# keyboard / pad focus to the drawer and take it back.
		_drawer.set_engaged(not _drawer.engaged)
	elif _recipes != null and _recipes.visible:
		if e.is_action_pressed("recipes"):
			_toggle_recipes()
		else:
			handled = false
	elif _overlay.visible and not _end.visible \
			and (_settings == null or not _settings.visible) \
			and (_pause_panel == null or not _pause_panel.visible):
		if e.is_action_pressed("ui_page_up") or e.is_action_pressed("ui_page_down"):
			if _col < _preview_labels.size() and _preview_labels[_col] != null:
				var preview := _preview_labels[_col] as RichTextLabel
				var bar := preview.get_v_scroll_bar()
				bar.value += bar.page * (-1.0 if e.is_action_pressed("ui_page_up") else 1.0)
			get_viewport().set_input_as_handled()
			return
		var nav := ""
		for a in NAV_ACTIONS:
			if e.is_action_released(a):
				_nav_held[a] = false
			elif e.is_action_pressed(a):
				nav = a
		if nav != "":
			if e is InputEventJoypadMotion and _nav_held.get(nav, false):
				pass                         # still the same push; see NAV_ACTIONS
			else:
				_nav_held[nav] = true
				_nav_repeat_left = NAV_REPEAT_DELAY
				_nav_move(nav)
		elif e.is_action_pressed("confirm"):      _activate()
		elif e.is_action_pressed("recipes"):      _toggle_recipes()
		elif shortcut == "reroll":                _reroll_shortcut()
		elif shortcut == "banish":                _banish_shortcut()
		else:                                     handled = false
	# A confirm over pause or settings belongs to the focused button.
	elif e.is_action_pressed("confirm") and not _settings.visible \
			and not _pause_panel.visible and run != null and run.cycle_spectate():
		# No offer owns confirm: a spectator looks through the next LIVE slot.
		pass
	else:
		handled = false
	if not handled:
		return
	var vp := get_viewport()
	if vp != null:
		vp.set_input_as_handled()

## Leaving mid-run banks nothing beyond what a death would, so it goes through
## the same _die path rather than inventing a second one.
## Solo: the local slot dies, so kills and flips still bank and the summary
## shows before the shell. Networked: leave. A death applied here would be
## a callback outside the tick that no other peer sees, so a client's exit is
## the host parking its slot, and a host's exit is the host going away.
func _abandon() -> void:
	if run == null:
		return
	run.user_paused = false
	_pause_panel.visible = false
	if run._session != null and run._session.role != NetworkSession.Role.SOLO:
		_restart()
		return
	run._die(run.local_slot)

func _toggle_recipes() -> void:
	if _route_screen:
		return
	_recipes.visible = not _recipes.visible
	if _recipes.visible:
		_recipes_body.text = "\n".join(recipe_lines())

func _can_pause() -> bool:
	return run != null and run.alive and not run.won and not run.paused

## Five arms, not two. "Overlay visible -> decline, otherwise -> pause" does not
## cover the screens that exist: the recipe panel is a CHILD of _overlay, so
## cancel with it open would decline the card underneath it; _end is a SIBLING,
## so cancel on a finished run would pause it; and the pause panel itself would
## have no way to close.
func _route_cancel() -> void:
	if _settings != null and _settings.visible:
		_settings.close()
	elif _recipes != null and _recipes.visible:
		_recipes.visible = false
	elif _pause_panel != null and _pause_panel.visible:
		_toggle_pause()
	elif _drawer != null and _drawer.engaged:
		_drawer.set_engaged(false)
	# `run.paused`, not `_overlay.visible`: the overlay is hidden by _process,
	# one frame AFTER the decline clears the flag, so keying off visibility made
	# a second cancel in the same frame decline again instead of pausing.
	elif _overlay.visible and run != null and run.paused:
		_decline_current()
	elif _end.visible:
		_restart()
	elif _can_pause():
		_toggle_pause()

## The live run holds its own copies of the presentation prefs, so closing the
## panel has to push them across or a shake change would not take effect until
## the next run.
func _on_settings_closed() -> void:
	if run == null:
		return
	var p := SaveGame.prefs()
	run._shake_pref = float(p.get("shake", 1.0))
	run._numbers_pref = float(p.get("damage_numbers", 1.0)) > 0.5
	run.refresh_comfort_prefs()
	_radar.bind(run)
	if _pause_panel.visible:
		_psettings.grab_focus()

func _toggle_pause() -> void:
	if run == null:
		return
	run.user_paused = not run.user_paused
	_pause_panel.visible = run.user_paused
	if run.user_paused:
		if _drawer != null:
			_drawer.set_engaged(false)
		_presume.grab_focus()

func _toggle_netinfo() -> void:
	_net_shown = not _net_shown
	_net_panel.visible = _net_shown

# ------------------------------------------------------------------ prompts ---

## Rewrite every on-screen button name when the device changes. Compared against
## what is shown, not observe()'s return: the settings panel is a child and sees
## each event first.
func _sync_prompts() -> void:
	var kind := InputPrompts.device()
	if kind == _prompt_device or _presume == null:
		return
	_prompt_device = kind
	_presume.text = " resume   [%s]" % InputPrompts.label(&"pause")
	if _drawer != null:
		_drawer.set_hint(RECIPES_LABELS[kind])
	if _title_kind != "":
		_set_title(_title_kind)
	if run != null:
		_refresh()

func _set_title(kind: String) -> void:
	_title_kind = kind
	var text := ""
	match kind:
		"cards":
			text = "  LEVEL UP  ::  %s   [%s] recipes   %s" % [
				InputPrompts.footer([[&"move", "choose"], [&"accept", "place"],
					[&"reroll", "reroll"], [&"banish", "banish"]]),
				RECIPES_LABELS[InputPrompts.device()],
				InputPrompts.hint(&"cancel", "decline")]
		"fusion":
			text = "  FUSION  ::  " + InputPrompts.footer([[&"move", "choose"],
				[&"accept", "compile"], [&"cancel", "decline"]])
		"route":
			text = "  SELECT DESTINATION / SUBNET %02d  ::  most votes win; tied leaders draw   %s" % [
				run.subnet + 1,
				InputPrompts.footer([[&"move", "choose"], [&"accept", "vote"]])]
	_overlay.get_node("Title").text = text

# ---------------------------------------------------------------- shortcuts ---

## "reroll" / "banish" on a fresh press, "" otherwise. A trigger pull arrives as
## several motion events that all read as pressed; only the first one counts,
## and the next needs a release. Tracked on every screen, so a trigger already
## held when an offer opens spends nothing.
func _shortcut_edge(e: InputEvent) -> String:
	for a in SHORTCUT_ACTIONS:
		if e.is_action_released(a):
			_nav_held[a] = false
		elif e.is_action_pressed(a):
			var repeat: bool = e is InputEventJoypadMotion and _nav_held.get(a, false)
			_nav_held[a] = true
			if not repeat:
				return a
	return ""

## Through the buttons' own signals, like Enter, so there is one path per action.
func _reroll_shortcut() -> void:
	if _route_screen or not _fusion_buttons.is_empty():
		return
	if _reroll.visible and not _reroll.disabled:
		_reroll.pressed.emit()

func _banish_shortcut() -> void:
	if _on_decline or _col < 0 or _col >= _banish_buttons.size():
		return
	var b: Button = _banish_buttons[_col]
	if b != null and not b.disabled:
		b.pressed.emit()

# ----------------------------------------------------------- tactical / peek ---

func _toggle_radar() -> void:
	_radar.set_enabled(not _radar.enabled)
	SaveGame.set_pref("show_radar", 1.0 if _radar.enabled else 0.0)
	SaveGame.save_state()

## Hold to look. Presentation only: neither pause flag is touched.
func _update_peek() -> void:
	var want: bool = run != null and InputMap.has_action("peek") \
		and Input.is_action_pressed("peek") and not run.paused and not run.user_paused \
		and not run.won and not _overlay.visible and not _end.visible \
		and not _settings.visible
	if _peek.visible != want:
		_peek.visible = want
		_hud.modulate.a = 0.16 if want else 1.0

# --------------------------------------------------------------- micro-tips ---

func _tips_live() -> bool:
	return tips_enabled and run != null and not run.sandbox_mode

## `urgent` is for a tip about the screen that just opened: it replaces the one
## showing rather than waiting behind it.
func queue_tip(id: StringName, urgent: bool = false) -> void:
	if not _tips_live() or id in _tip_queue or SaveGame.tip_seen(id):
		return
	if urgent:
		_tip_queue.push_front(id)
		_tip_left = 0.0
	else:
		_tip_queue.append(id)

## The tips that are about run state rather than about a screen opening.
func _poll_tips() -> void:
	if not run.alive or run.won:
		return
	var ls: int = run.local_slot
	var lo: Loadout = run.loadouts[ls]
	for i in lo.exploits.size():
		var ex: Exploit = lo.exploits[i]
		if ex.vector != null and ex.trigger == null and not ex.head_is_fused():
			queue_tip(&"bare_weapon")
		if run.resolved[run._gid(ls, i)].corruption > 0.0:
			queue_tip(&"corruption_flip")
	if run.flips[ls] > 0:
		queue_tip(&"corruption_flip")
	if not SaveGame.tip_seen(&"fusion_ready"):
		for entry in RecipeTable.radar_entries(lo, SaveGame.discovered_fusions()):
			if int(entry["ready_row"]) >= 0:
				queue_tip(&"fusion_ready")
				break
	if not run.boss_objective().is_empty():
		queue_tip(&"boss_objective")

## A tip is marked seen when it is SHOWN, never when it is queued.
func _step_tips(d: float) -> void:
	if not _tips_live():
		_tip_panel.visible = false
		return
	_tip_poll_left -= d
	if _tip_poll_left <= 0.0:
		_tip_poll_left = TIP_POLL_SECONDS
		_poll_tips()
	var blocked: bool = _end.visible or _pause_panel.visible or _settings.visible \
		or (_overlay.visible and _recipes.visible)
	if not blocked:
		_tip_left = maxf(0.0, _tip_left - d)
		while _tip_left <= 0.0 and not _tip_queue.is_empty():
			var id: StringName = _tip_queue.pop_front()
			if SaveGame.mark_tip_seen(id):
				_tip_title.text = "TIP :: " + MicroTips.title(id)
				_tip_body.text = MicroTips.body(id)
				_tip_left = TIP_SECONDS
	_tip_panel.visible = not blocked and _tip_left > 0.0
	_tip_panel.position = TIP_OVERLAY_POS if _overlay.visible else TIP_RECT.position

func _nav_move(action: String) -> void:
	match action:
		"move_up":    _move_row(-1)
		"move_down":  _move_row(1)
		"move_left":  _move_card(-1)
		"move_right": _move_card(1)

## Auto-repeat for a held navigation direction on the card screen. The UI is
## presentation, so reading the device here is not a second source of truth
## for the simulation (test_input's one-place rule covers run.gd).
func _nav_repeat(d: float) -> void:
	var held := ""
	for a in NAV_ACTIONS:
		if Input.is_action_pressed(a):
			held = a
			break
	if held == "":
		_nav_repeat_left = NAV_REPEAT_DELAY
		return
	_nav_repeat_left -= d
	if _nav_repeat_left <= 0.0:
		_nav_repeat_left = NAV_REPEAT_EVERY
		_nav_move(held)

func _process(d: float) -> void:
	if _route_status != null:
		_route_status.visible = run.route_pending
		if run.route_pending:
			var counts := [0, 0, 0]
			for slot in SessionRules.MAX_PLAYERS:
				var v: int = run.route_votes[slot]
				if v >= 0:
					counts[v] += 1
			_route_status.text = "BALLOTS / route 1: %d   route 2: %d   route 3: %d" % counts
			var offer: Dictionary = run.offers.open[run.local_slot]
			if not offer.is_empty() and int(offer["kind"]) == run.OfferKind.ROUTE:
				var deadline: int = offer["deadline"]
				if deadline >= 0:
					_route_status.text += "   /   auto-vote route 1 in %ds" % maxi(0, ceili(float(deadline - run.tick) / 60.0))
	if _fusion_alert_left > 0.0:
		_fusion_alert_left = maxf(0.0, _fusion_alert_left - d)
		if _fusion_alert_left <= 0.0:
			_fusion_alert_text = ""
			_refresh()
	_sync_prompts()
	if run != null and _vignette != null:
		_vignette.color.a = clampf(run._vignette, 0.0, 1.0) * 0.30
	if _overlay.visible:
		_nav_repeat(d)
		_refresh_offer_affordability()
	if run != null and not run.paused:
		if _overlay.visible:
			_overlay.visible = false
		_refresh()
	elif run != null and run.user_paused:
		# The modal-offer guard above stops refreshing while `paused` is set,
		# which would leave the pause panel drawn over a frozen HUD.
		_refresh()
	_update_peek()
	_step_tips(d)


func _on_route() -> void:
	if _route_status == null:
		_route_status = _mono(15)
		_route_status.position = Vector2(60, 445)
		_overlay.add_child(_route_status)
	_clear_offer_cards()
	_route_screen = true
	_decline.visible = false
	_recipes.visible = false
	_set_title("route")
	var row := card_row()
	var builds := []
	for s in run._live_slots():
		for e in Loadout.MAX_EXPLOITS:
			builds.append(run.resolved[run._gid(s, e)])
	for i in 3:
		var card := PanelContainer.new()
		card.custom_minimum_size = Vector2(300, 260)
		var body := VBoxContainer.new()
		body.add_theme_constant_override("separation", 18)
		card.add_child(body)
		var head := _mono(20)
		head.text = RouteTable.NAMES[run.route_candidates[i]]
		body.add_child(head)
		var detail := _mono(16)
		detail.text = RouteTable.DETAILS[run.route_candidates[i]]
		body.add_child(detail)
		var fit := _mono(14)
		fit.custom_minimum_size = Vector2(275, 64)
		fit.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		fit.text = ("PARTY BUILD\n" if run.route_candidates[i] < 3 else "ROUTE INTEL\n") + RouteTable.affinity(run.route_candidates[i], builds)
		fit.add_theme_color_override("font_color", Color(0.4, 0.9, 1.0))
		body.add_child(fit)
		var button := Button.new()
		var ballot: Dictionary = run.offers.open[run.local_slot]
		button.disabled = ballot.is_empty() or int(ballot.get("kind", -1)) != run.OfferKind.ROUTE
		button.text = " ballot submitted" if button.disabled and run.route_votes[run.local_slot] == i else (" waiting for party" if button.disabled else " vote for this route")
		button.set_meta("base", button.text)
		button.add_theme_color_override("font_disabled_color", FG if run.route_votes[run.local_slot] == i else DIM)
		button.focus_mode = Control.FOCUS_NONE
		button.custom_minimum_size.y = 40
		button.pressed.connect(run.choose_route.bind(i))
		button.mouse_entered.connect(_hover.bind(i, 0))
		body.add_child(button)
		row.add_child(card)
		_cards.append(card)
		_card_borders.append(DIM)
		_nav.append([button])
	_overlay.visible = true
	_reset_selection()
	if run.route_votes[run.local_slot] >= 0:
		_col = run.route_votes[run.local_slot]
		_apply_highlight()
