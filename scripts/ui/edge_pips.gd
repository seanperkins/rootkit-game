class_name EdgePips extends Control

## Screen-edge arrows toward objectives and teammates the camera cannot see.
## Presentation only: reads the run every frame and writes nothing back.

enum Kind { TELEPORTER, BOSS, SPIRE, COURIER, CHEST, OPS, PLAYER }

## run.gd's projection constant. The static helper has no run to ask, so the
## copy is pinned against run.to_iso by test_tactical_hud.
const ISO_K := 0.82
const MAX_PIPS := 8
const MARGIN := 30.0
const PIP_RADIUS := 12.0
const LABEL_SIZE := 11

const TELEPORT_CYAN := Color(0.35, 1.55, 1.8)
const TELEPORT_GOLD := Color(1.7, 1.35, 0.4)
const BOSS_RED := Color(1.7, 0.4, 0.4)
const SPIRE_BLUE := Color(0.3, 0.8, 1.0)
const COURIER_GOLD := Color(1.6, 1.35, 0.25)
const CHEST_AMBER := Color(1.0, 0.62, 0.2)
const OPS_PURPLE := Color(0.85, 0.5, 1.4)
const OPS_CYAN := Color(0.3, 0.9, 0.95)
const DOWNED_RED := Color(1.8, 0.25, 0.25)
const BACKING := Color(0.01, 0.025, 0.03, 0.82)

var run: Node2D
## What _draw renders this frame, highest priority first:
## {kind, pos, angle, dist_m, color, downed, visible}.
var pips: Array = []
var _time := 0.0

static func iso(p: Vector2) -> Vector2:
	return Vector2((p.x - p.y) * ISO_K, (p.x + p.y) * ISO_K * 0.5)

static func uniso(s: Vector2) -> Vector2:
	var a := s.x / ISO_K
	var b := s.y / (ISO_K * 0.5)
	return Vector2((b + a) * 0.5, (b - a) * 0.5)

## Where the arrow for `world_pos` belongs on a screen of size half_vp * 2
## centred on view_center_iso. `visible` is true only when the target is off
## that screen; `pos` is then on the border inset by `margin`, along the ray
## from the centre, so the arrow still points at the target.
static func compute_edge_pip(world_pos: Vector2, view_center_iso: Vector2,
		half_vp: Vector2, margin: float, zoom: Vector2) -> Dictionary:
	var out := {"visible": false, "pos": half_vp, "angle": 0.0, "dist_m": 0}
	if not world_pos.is_finite() or not view_center_iso.is_finite():
		return out
	var scale_by := Vector2(zoom.x if zoom.x > 0.0 else 1.0, zoom.y if zoom.y > 0.0 else 1.0)
	var off := (iso(world_pos) - view_center_iso) * scale_by
	out["dist_m"] = int(uniso(view_center_iso).distance_to(world_pos))
	out["angle"] = atan2(off.y, off.x)
	if absf(off.x) <= half_vp.x and absf(off.y) <= half_vp.y:
		out["pos"] = half_vp + off
		return out
	var inner := Vector2(maxf(half_vp.x - margin, 1.0), maxf(half_vp.y - margin, 1.0))
	var t := INF
	if off.x != 0.0:
		t = inner.x / absf(off.x)
	if off.y != 0.0:
		t = minf(t, inner.y / absf(off.y))
	out["pos"] = half_vp + off * t
	out["visible"] = true
	return out

## Screen areas ui.gd's HUD (and the radar) already own. Order matters: the
## dock is resolved before the radar that sits on top of it.
static func keep_out(vp: Vector2) -> Array[Rect2]:
	return [
		Rect2(0, 0, 344, 304),                            # integrity + objective
		Rect2(vp.x * 0.5 - 176, 0, 352, 130),             # clock
		Rect2(vp.x - 298, 0, 298, 140),                   # tally
		Rect2(0, vp.y - 124, vp.x, 124),                  # build dock + its label
		Rect2(vp.x - 186, vp.y - 221, 186, 111),          # radar
	]

## Slide a pip vertically, toward mid-screen, out from under the HUD.
static func clear_of_hud(pos: Vector2, vp: Vector2) -> Vector2:
	for r in keep_out(vp):
		if r.grow(PIP_RADIUS).has_point(pos):
			pos.y = r.end.y + PIP_RADIUS if r.get_center().y < vp.y * 0.5 \
				else r.position.y - PIP_RADIUS
	return pos

# ------------------------------------------------- what is worth pointing at ---
# Shared with WireframeRadar so the two can never disagree.

static func boss_fight(r: Node2D) -> bool:
	return r.director.boss_spawned and r.phase == r.Phase.FIGHTING

## The boss (the worm's HEAD, not each segment), or INF when there is none.
static func boss_pos(r: Node2D) -> Vector2:
	if boss_fight(r):
		var e: Population = r.enemies
		for i in e.count:
			if e.state[i] == Population.ALIVE and e.type_index[i] == r._boss_row \
					and (r.subnet != 2 or r._worm_seg[i] == 0):
				return e.pos[i]
	return Vector2(INF, INF)

## The same gate run.gd draws the terminal under. State 0 is not placed yet,
## and its ops_pos is whatever the last subnet left there.
static func ops_active(r: Node2D) -> bool:
	return r.ops_state == 1 and r.phase == r.Phase.FIGHTING and not r.director.boss_spawned

static func teleporter_live(r: Node2D) -> bool:
	return r.terrain.has_gate() and r.phase == r.Phase.CLEARED

# ------------------------------------------------------------------- node ---

func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

func bind(r: Node2D) -> void:
	run = r
	queue_redraw()

func _process(dt: float) -> void:
	_time += minf(dt, 0.1)
	var had := not pips.is_empty()
	refresh()
	if had or not pips.is_empty():
		queue_redraw()

## Rebuild `pips`: off-screen targets only, priority order, at most MAX_PIPS.
func refresh() -> void:
	pips.clear()
	if run == null or run.terrain == null or run._camera == null or not run.alive or run.won:
		return
	var half := size * 0.5
	if half.x <= MARGIN or half.y <= MARGIN:
		return
	var centre: Vector2 = run._camera.global_position
	var zoom: Vector2 = run._camera.zoom
	var from: Vector2 = run.player_render_pos[run.view_slot]
	for target in _targets(from):
		var at: Vector2 = target["at"]
		var pip := compute_edge_pip(at, centre, half, MARGIN, zoom)
		if not pip["visible"]:
			continue
		# From the player, not the shaken camera: the label matches the HUD's.
		pip["dist_m"] = int(from.distance_to(at))
		pip["pos"] = clear_of_hud(pip["pos"], size)
		pip["kind"] = target["kind"]
		pip["color"] = target["color"]
		pip["downed"] = target["downed"]
		pips.append(pip)
		if pips.size() >= MAX_PIPS:
			return

func _targets(from: Vector2) -> Array:
	var out := []
	if teleporter_live(run):
		_add(out, Kind.TELEPORTER, run.terrain.teleporter_pos(), TELEPORT_CYAN)
	var boss := boss_pos(run)
	if boss.is_finite():
		_add(out, Kind.BOSS, boss, BOSS_RED)
	if run.subnet == 1 and boss_fight(run):
		var spires := []
		for k in mini(run.terrain.spire_points.size(), run._spire_captured.size()):
			if run._spire_captured[k] == 0:
				spires.append(run.terrain.spire_points[k])
		_add_nearest(out, Kind.SPIRE, spires, from, SPIRE_BLUE)
	var courier: Vector2 = run.active_courier_pos()
	if courier.is_finite():
		_add(out, Kind.COURIER, courier, COURIER_GOLD)
	var chests := []
	for i in mini(run.caches.chest_count, ArenaCaches.MAX_CHESTS):
		if run.caches.chest_alive[i] != 0:
			chests.append(run.caches.chest_pos[i])
	_add_nearest(out, Kind.CHEST, chests, from, CHEST_AMBER)
	if ops_active(run):
		_add(out, Kind.OPS, run.ops_pos, OPS_PURPLE)
	for s in SessionRules.MAX_PLAYERS:
		if s == run.local_slot or s == run.view_slot:
			continue
		if run.slot_state[s] == run.SlotState.LIVE:
			_add(out, Kind.PLAYER, run.player_render_pos[s], run.slot_hue(s))
		elif run.slot_state[s] == run.SlotState.DEAD:
			_add(out, Kind.PLAYER, run.player_pos[s], DOWNED_RED, true)
	return out

func _add(out: Array, kind: int, at: Vector2, color: Color, downed := false) -> void:
	out.append({"kind": kind, "at": at, "color": color, "downed": downed})

func _add_nearest(out: Array, kind: int, points: Array, from: Vector2, color: Color) -> void:
	points.sort_custom(func(a: Vector2, b: Vector2) -> bool:
		return from.distance_squared_to(a) < from.distance_squared_to(b))
	for p in points:
		_add(out, kind, p, color)

func _draw() -> void:
	var font := TerminalStyle.mono_font()
	# Back to front, so the highest priority pip lands on top.
	for i in range(pips.size() - 1, -1, -1):
		var pip: Dictionary = pips[i]
		var at: Vector2 = pip["pos"]
		var dir := Vector2(cos(pip["angle"]), sin(pip["angle"]))
		var side := Vector2(-dir.y, dir.x)
		var color: Color = pip["color"]
		var grow := 1.0
		if pip["kind"] == Kind.TELEPORTER:
			var beat := 0.5 + 0.5 * sin(_time * 6.0)
			color = TELEPORT_CYAN.lerp(TELEPORT_GOLD, beat)
			grow = 1.1 + 0.25 * beat
		elif pip["kind"] == Kind.OPS:
			color = OPS_PURPLE.lerp(OPS_CYAN, 0.5 + 0.5 * sin(_time * 2.0))
		elif pip["downed"]:
			color.a = 0.35 + 0.65 * (0.5 + 0.5 * sin(_time * 7.0))
		draw_circle(at, PIP_RADIUS * grow, BACKING)
		draw_colored_polygon(PackedVector2Array([
			at + dir * 11.0 * grow,
			at + (side * 8.0 - dir * 7.0) * grow,
			at - dir * 3.0 * grow,
			at + (side * -8.0 - dir * 7.0) * grow]), color)
		var text := "%dm" % pip["dist_m"]
		var width := font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, LABEL_SIZE).x
		var label := at - dir * (22.0 + width * 0.5 * absf(dir.x))
		draw_rect(Rect2(label - Vector2(width * 0.5 + 2.0, 7.0), Vector2(width + 4.0, 14.0)), BACKING)
		draw_string(font, label + Vector2(-width * 0.5, 4.0), text,
			HORIZONTAL_ALIGNMENT_LEFT, -1, LABEL_SIZE, color)
