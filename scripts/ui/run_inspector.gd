class_name RunInspector extends PanelContainer

## The three-column run inspector: your build and stats, the fusion radar, and
## the party (or, solo, your Program).
##
## Presentation only. It reads the run and writes nothing to it — in particular
## never `paused` or `user_paused`, so quick-peek leaves combat running. It has
## no buttons, no scrolling and no focus, so it cannot steal input from the
## pause menu or the game.

const PANEL_SIZE := Vector2(920, 640)
## While visible it refreshes itself this often; hidden it does no work.
const REFRESH_SECONDS := 0.25
## The radar is sorted by priority, so the cap only drops the furthest away.
const MAX_RADAR_ROWS := 8
const FONT_SIZE := 12
const PARTY_FONT_SIZE := 11
## Longest module name in the party column's one-line rows.
const SHORT_NAME := 10

const HEAD := TerminalStyle.HOT
const GOLD := Color(1.0, 0.84, 0.28)
const CYAN := Color(0.4, 0.95, 1.0)
const MUTED := TerminalStyle.DIM
const DOWN := Color(1.0, 0.42, 0.42)
const PEEK_ALPHA := 0.42

var _run: Node2D = null
var _peek := false
var _since := 0.0
var _title: Label
var _build: RichTextLabel
var _radar: RichTextLabel
var _party: RichTextLabel

func _init() -> void:
	theme = TerminalStyle.build_theme()
	custom_minimum_size = PANEL_SIZE
	var column := VBoxContainer.new()
	column.mouse_filter = Control.MOUSE_FILTER_IGNORE
	column.add_theme_constant_override("separation", 6)
	add_child(column)
	_title = Label.new()
	_title.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_title.clip_text = true
	_title.add_theme_font_size_override("font_size", 14)
	_title.add_theme_color_override("font_color", TerminalStyle.FG)
	column.add_child(_title)
	var row := HBoxContainer.new()
	row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.size_flags_vertical = Control.SIZE_EXPAND_FILL
	row.add_theme_constant_override("separation", 14)
	column.add_child(row)
	_build = _column(row, "Build", FONT_SIZE)
	_radar = _column(row, "Radar", FONT_SIZE)
	_party = _column(row, "Party", PARTY_FONT_SIZE)
	set_peek_mode(false)

func _column(row: HBoxContainer, node_name: String, font_size: int) -> RichTextLabel:
	var t := RichTextLabel.new()
	t.name = node_name
	t.bbcode_enabled = true
	t.scroll_active = false
	t.mouse_filter = Control.MOUSE_FILTER_IGNORE
	t.focus_mode = Control.FOCUS_NONE
	t.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	t.add_theme_font_override("normal_font", TerminalStyle.mono_font())
	t.add_theme_font_size_override("normal_font_size", font_size)
	t.add_theme_color_override("default_color", TerminalStyle.FG)
	t.add_theme_color_override("font_outline_color", Color.BLACK)
	row.add_child(t)
	return t

func bind(run: Node2D) -> void:
	_run = run
	if is_visible_in_tree():
		refresh()

## false: the opaque panel inside the pause screen. true: the translucent
## quick-peek over live combat, transparent to the mouse.
func set_peek_mode(is_peek: bool) -> void:
	_peek = is_peek
	mouse_filter = Control.MOUSE_FILTER_IGNORE if is_peek else Control.MOUSE_FILTER_STOP
	var bg := TerminalStyle.BG
	var border := MUTED
	if is_peek:
		bg.a = PEEK_ALPHA
		border.a = 0.5
	add_theme_stylebox_override("panel", TerminalStyle.panel_style(border, bg))
	# Over a bright swarm the translucent text needs an edge to stay readable.
	for t in [_build, _radar, _party]:
		t.add_theme_constant_override("outline_size", 4 if is_peek else 0)
	refresh()

func _notification(what: int) -> void:
	if what == NOTIFICATION_VISIBILITY_CHANGED and is_visible_in_tree():
		refresh()

func _process(delta: float) -> void:
	if not is_visible_in_tree():
		return
	_since += delta
	if _since >= REFRESH_SECONDS:
		refresh()

func refresh() -> void:
	_since = 0.0
	if not is_instance_valid(_run) or _run.loadouts.is_empty():
		return
	var s: int = _run.local_slot
	if _run.loadouts[s] == null:
		return
	var title := "RUN INSPECTOR / SUBNET %d / LVL %d%s" % [_run.subnet, _run.level,
		" / LIVE" if _peek else ""]
	if _title.text != title:
		_title.text = title
	_set_text(_build, _build_column(s))
	_set_text(_radar, _radar_column(s))
	_set_text(_party, _solo_column(s) if _roster_size() <= 1 else _party_column())

## Reassigning identical bbcode would re-parse and re-shape for nothing.
func _set_text(t: RichTextLabel, bbcode: String) -> void:
	if t.text != bbcode:
		t.text = bbcode

# --------------------------------------------------------------- formatting ---

static func _paint(text: String, color: Color) -> String:
	return "[color=#%s]%s[/color]" % [color.to_html(false), text]

## Names come off the wire: neutralise markup and line breaks.
static func _escape(text: String) -> String:
	return text.replace("\n", " ").replace("[", "[lb]")

static func _num(v: float) -> String:
	if v < 10000.0:
		return str(int(v))
	if v < 1000000.0:
		return "%.1fk" % (v / 1000.0)
	return "%.1fM" % (v / 1000000.0)

## One decimal while it is short enough to keep its line.
static func _rate(v: float) -> String:
	return "%.1f" % v if v < 10000.0 else _num(v)

## Relative to the strongest row, as on the end screen.
static func _share_bar(dmg: float, max_dmg: float, width: int = 10) -> String:
	var filled := 0
	if max_dmg > 0.0 and dmg > 0.0:
		filled = clampi(roundi(dmg / max_dmg * float(width)), 1, width)
	return "█".repeat(filled) + "░".repeat(width - filled)

func _mode_tags() -> String:
	var tags := PackedStringArray()
	if _run.security_level > 0:
		tags.append("SEC %d" % _run.security_level)
	if _run.turbo_mode:
		tags.append("TURBO")
	return "STANDARD" if tags.is_empty() else " / ".join(tags)

# ------------------------------------------------------------------ column 1 ---

func _build_column(s: int) -> String:
	var lines := [_paint("YOUR BUILD", HEAD)]
	var report: Array = _run.exploit_report(s)
	var max_dmg := 0.0
	var total := 0.0
	for e in report:
		max_dmg = maxf(max_dmg, float(e["damage"]))
		total += float(e["damage"])
	if report.is_empty():
		lines.append(_paint("no exploit equipped", MUTED))
	for i in report.size():
		var e: Dictionary = report[i]
		var dmg := float(e["damage"])
		var pct := roundi(dmg / total * 100.0) if total > 0.0 else 0
		lines.append("%02d %s R%d" % [i + 1, e["name"], e["rank"]])
		lines.append("   %s %d%%  %s dmg" % [_share_bar(dmg, max_dmg), pct, _num(dmg)])
		lines.append(_paint("  %s/s %s kills %s flips" % [
			_rate(e["dps"]), _num(e["kills"]), _num(e["flips"])], MUTED))
	var sheet: Dictionary = _run._sheet[s]
	var route: int = _run.route_active
	lines.append("")
	lines.append(_paint("STATS", HEAD))
	for row in [
			["Integrity", "%d / %d" % [int(_run.player_health[s]), int(_run._eff_integrity(s))]],
			["Armor", "%.0f" % _run._eff_armor(s)],
			["Defense", "%.0f" % _run._eff_defense(s)],
			["Move speed", "%.0f" % _run._eff_clock_speed(s)],
			["Pickup radius", "%.0f" % _run.pickup_radius[s]],
			["Crit", "%.1f%% x%.2f" % [float(sheet.get(&"crit_chance", 0.0)) * 100.0,
				float(sheet.get(&"crit_mult", 1.0))]],
			["XP mult", "x%.2f" % float(sheet.get(&"xp_gain", 1.0))],
			["Route", RouteTable.NAMES[route] if route >= 0 else "ENTRY NETWORK"],
			["Mode", _mode_tags()]]:
		lines.append("%-14s %s" % row)
	return "\n".join(lines)

# ------------------------------------------------------------------ column 2 ---

## What still stands between this board and the entry's fusion.
static func radar_hint(lo: Loadout, entry: Dictionary) -> String:
	if int(entry["ready_row"]) >= 0:
		return "row %d: next level-up, block or chest" % (int(entry["ready_row"]) + 1)
	var recipe: RecipeTable.Recipe = entry["recipe"]
	var low := PackedStringArray()
	var rows := {}
	for id in [recipe.vector_id, recipe.trigger_id, recipe.payload_id]:
		var row := lo.holds(id)
		if row < 0:
			continue
		rows[row] = true
		var em: EquippedModule = lo.exploits[row].holds(id)
		if em.rank < Exploit.FUSION_MIN_RANK:
			low.append("%s·%d" % [em.module.display_name, em.rank])
	var parts := PackedStringArray()
	var missing: Array = entry["missing_names"]
	if not missing.is_empty():
		parts.append("need " + ", ".join(missing))
	if rows.size() > 1:
		parts.append("split: one row must hold all 3")
	if not low.is_empty():
		parts.append("rank %d: %s" % [Exploit.FUSION_MIN_RANK, ", ".join(low)])
	if parts.is_empty():
		parts.append("blocked: keep one auto-firing row")
	return "\n  ".join(parts)

## Cards come only from the slot's unlocked set, so a recipe wanting a locked
## module cannot be finished this run. Left out, as the recipe panel does, rather
## than letting it crowd reachable ones past the row cap.
func _reachable(s: int, entries: Array) -> Array:
	var available := {}
	for m in _run._unlocked[s]:
		available[m.id] = true
	var lo: Loadout = _run.loadouts[s]
	return entries.filter(func(e: Dictionary) -> bool:
		var r: RecipeTable.Recipe = e["recipe"]
		for id in [r.vector_id, r.trigger_id, r.payload_id]:
			if not available.has(id) and lo.holds(id) < 0:
				return false
		return true)

func _radar_column(s: int) -> String:
	var lo: Loadout = _run.loadouts[s]
	var entries := _reachable(s, RecipeTable.radar_entries(lo, SaveGame.discovered_fusions()))
	var lines := [_paint("FUSION RADAR", HEAD)]
	if entries.is_empty():
		lines.append(_paint("no recipe started", MUTED))
	for i in mini(entries.size(), MAX_RADAR_ROWS):
		var e: Dictionary = entries[i]
		var name: String = e["display_name"]
		if not e["discovered"]:
			name += " (%s)" % e["recipe"].vector_id
		var head := "%s %d/%d  %s" % [e["status"], e["owned_count"], e["total_count"], name]
		var color := MUTED
		if e["status"] == "READY":
			head = "[lb]READY] " + name
			color = GOLD
		elif e["status"] == "CLOSE":
			color = CYAN
		lines.append(_paint(head, color))
		lines.append("  " + radar_hint(lo, e))
	if entries.size() > MAX_RADAR_ROWS:
		lines.append(_paint("+%d more" % (entries.size() - MAX_RADAR_ROWS), MUTED))
	return "\n".join(lines)

# ------------------------------------------------------------------ column 3 ---

func _roster_size() -> int:
	var n := 0
	for s in SessionRules.MAX_PLAYERS:
		if not _run._session.profile(s).is_empty():
			n += 1
	return n

func _skill_state(s: int) -> String:
	if _run.skill_is_active(s):
		return "ACTIVE"
	var left: float = _run.skill_cd_remaining(s)
	return "READY" if left <= 0.0 else "%.1fs" % left

func _solo_column(s: int) -> String:
	var p := ProgramTable.index(_run._program[s])
	var lines := [_paint("PROGRAM", HEAD), ProgramTable.NAMES[p], "",
		_paint("SKILL", HEAD), "%s  %s" % [ProgramTable.SKILL_NAMES[p], _skill_state(s)],
		_paint(ProgramTable.SKILL_DETAILS[p], MUTED), "",
		_paint("PASSIVE", HEAD), _paint(ProgramTable.PASSIVE_DETAILS[p], MUTED), "",
		_paint("ACTIVE EFFECTS", HEAD)]
	var effects := []
	if _run.player_shield[s] > 0.0:
		effects.append("shield %.0f" % _run.player_shield[s])
	for ward in [["armor", &"ward_armor"], ["defense", &"ward_defense"], ["speed", &"ward_clock_speed"]]:
		var amount: float = _run._ward_max(s, ward[1])
		if amount > 0.0:
			effects.append("ward %s +%.0f" % [ward[0], amount])
	if _run._zone_slow_player[s] != 0:
		effects.append(_paint("slow zone", DOWN))
	var route: int = _run.route_active
	if route >= 0:
		effects.append("route: " + RouteTable.NAMES[route])
		effects.append(_paint(RouteTable.DETAILS[route], MUTED))
		var builds := []
		for i in Loadout.MAX_EXPLOITS:
			builds.append(_run.resolved[_run._gid(s, i)])
		effects.append(("synergy: " if route < 3 else "tip: ") + RouteTable.affinity(route, builds))
	if effects.is_empty():
		effects.append(_paint("none", MUTED))
	lines.append_array(effects)
	return "\n".join(lines)

static func _short(em: EquippedModule) -> String:
	var name := em.module.display_name.trim_suffix("()")
	if name.length() > SHORT_NAME:
		name = name.left(SHORT_NAME - 1) + "~"
	return "%s·%d" % [name, em.rank]

static func _loadout_row(lo: Loadout, i: int) -> String:
	if i >= lo.exploits.size() or lo.exploits[i].equipped().is_empty():
		return " %d —" % (i + 1)
	var mods := PackedStringArray()
	for em in lo.exploits[i].equipped():
		mods.append(_short(em))
	return " %d %s" % [i + 1, " ".join(mods)]

func _party_column() -> String:
	var lines := [_paint("PARTY", HEAD)]
	for s in SessionRules.MAX_PLAYERS:
		var profile: Dictionary = _run._session.profile(s)
		if profile.is_empty() or _run.slot_state[s] == _run.SlotState.ABSENT:
			continue
		var name := String(profile.get("name", ""))
		if name == "":
			name = "slot %d" % s
		name = name.left(14)
		if s == _run.local_slot:
			name += " (you)"
		# slot_hue is HDR (components above 1) for world glow; text wants it in range.
		var hue: Color = _run.slot_hue(s)
		var peak := maxf(1.0, maxf(hue.r, maxf(hue.g, hue.b)))
		var state := "LIVE" if _run.slot_state[s] == _run.SlotState.LIVE else _paint("DEAD", DOWN)
		lines.append("%s / %s / %s" % [
			_paint(_escape(name), Color(hue.r / peak, hue.g / peak, hue.b / peak)),
			_run.program_name(s), state])
		var lo: Loadout = _run.loadouts[s]
		for i in Loadout.MAX_EXPLOITS:
			lines.append(_loadout_row(lo, i))
		var dps := 0.0
		var kills := 0
		var flips := 0
		for e in _run.exploit_report(s):
			dps += float(e["dps"])
			kills += int(e["kills"])
			flips += int(e["flips"])
		lines.append(_paint(" %s dps  %s kills  %s flips" % [
			_rate(dps), _num(kills), _num(flips)], MUTED))
		lines.append("")
	return "\n".join(lines)
