class_name WireframeRadar extends Control

## Corner radar: the current arena in the same isometric orientation as the
## world. Walls are projected once per terrain; each frame draws that cache
## plus live blips. Presentation only: reads the run, writes nothing back.

# Preloaded, not named: a class_name added since the last import is unknown to
# a headless run.
const Pips := preload("res://scripts/ui/edge_pips.gd")

const SIZE := Vector2(164, 104)
const PAD := 6.0
## World units per wall bin: three terrain cells, a little over a radar pixel.
const WALL_BIN := 96.0
## Terrain cells between collapse samples, and seconds between re-samples.
const VOID_STRIDE := 6
const VOID_REFRESH := 0.2

const BG := Color(0.016, 0.031, 0.027, 0.82)
const BORDER := Color(0.20, 0.42, 0.45, 0.85)
const OUTLINE := Color(0.32, 0.58, 0.45, 0.9)
const WALL := Color(0.38, 0.66, 0.55, 0.65)
const VOID := Color(0.9, 0.18, 0.16, 0.6)
const PAD_OFFLINE := Color(0.2, 0.42, 0.5)
const CAPTURED := Color(0.3, 1.0, 0.65)

var run: Node2D
var enabled := true
## Radar-space segment pairs.
var wall_segments := PackedVector2Array()
var void_segments := PackedVector2Array()
var outlines: Array[PackedVector2Array] = []
## How many times the terrain cache has been built.
var rebuilds := 0
var _terrain: Terrain
var _room := false
var _bounds := Rect2()
var _scale := 1.0
var _shift := Vector2.ZERO
var _void_age := VOID_REFRESH
var _time := 0.0

static func pref_enabled() -> bool:
	var v = SaveGame.prefs().get("show_radar", 1.0)
	return float(v) >= 0.5 if (v is float or v is int) else true

func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	custom_minimum_size = SIZE
	# Bottom right, just above the build dock.
	set_anchors_preset(Control.PRESET_BOTTOM_RIGHT)
	offset_left = -16.0 - SIZE.x
	offset_right = -16.0
	offset_top = -111.0 - SIZE.y
	offset_bottom = -111.0

func bind(r: Node2D) -> void:
	run = r
	_terrain = null
	set_enabled(pref_enabled())

func set_enabled(on: bool) -> void:
	enabled = on
	visible = on
	if on:
		_void_age = VOID_REFRESH
		refresh()
		queue_redraw()

func _process(dt: float) -> void:
	if not enabled:
		return
	_time += minf(dt, 0.1)
	_void_age += minf(dt, 0.1)
	refresh()
	queue_redraw()

## Bring the caches up to date with the run's terrain.
func refresh() -> void:
	if run == null or run.terrain == null:
		return
	if run.terrain != _terrain or run.terrain.room_unlocked != _room:
		_rebuild()
	if _void_age >= VOID_REFRESH:
		_void_age = 0.0
		_sample_void()

func project(world: Vector2) -> Vector2:
	return _shift + Pips.iso(world) * _scale

func _quad(r: Rect2) -> PackedVector2Array:
	return PackedVector2Array([Pips.iso(r.position), Pips.iso(Vector2(r.end.x, r.position.y)),
		Pips.iso(r.end), Pips.iso(Vector2(r.position.x, r.end.y))])

func _rebuild() -> void:
	_terrain = run.terrain
	_room = _terrain.room_unlocked
	rebuilds += 1
	_void_age = VOID_REFRESH
	var arena := _terrain.arena()
	var areas: Array[Rect2] = [arena]
	if _room:
		areas.append(_terrain.room_rect)
	_bounds = arena
	var box := Rect2(Pips.iso(arena.position), Vector2.ZERO)
	for area in areas:
		_bounds = _bounds.merge(area)
		for corner in _quad(area):
			box = box.expand(corner)
	_scale = minf((SIZE.x - PAD * 2.0) / box.size.x, (SIZE.y - PAD * 2.0) / box.size.y)
	_shift = SIZE * 0.5 - box.get_center() * _scale
	outlines.clear()
	for area in areas:
		var line := PackedVector2Array()
		for corner in _quad(area):
			line.append(_shift + corner * _scale)
		line.append(line[0])
		outlines.append(line)
	_rebuild_walls(arena)

## Bin the wall rects, then join neighbouring bins into one segment per run. A
## small wall marks the bin under its centre; a slab marks every bin it covers.
func _rebuild_walls(arena: Rect2) -> void:
	var cols := int(ceil(arena.size.x / WALL_BIN))
	var rows := int(ceil(arena.size.y / WALL_BIN))
	var bins := PackedByteArray()
	bins.resize(cols * rows)
	for entry in _terrain.rects:
		if entry[1] != Terrain.Kind.WALL:
			continue
		var r: Rect2 = (entry[0] as Rect2).intersection(arena)
		if not r.has_area():
			continue
		var from := ((r.position - arena.position) / WALL_BIN).floor()
		var to := ((r.end - arena.position) / WALL_BIN).floor()
		for y in range(int(from.y), mini(int(to.y) + 1, rows)):
			for x in range(int(from.x), mini(int(to.x) + 1, cols)):
				if r.has_point(arena.position + Vector2(x + 0.5, y + 0.5) * WALL_BIN):
					bins[y * cols + x] = 1
		var mid := ((r.get_center() - arena.position) / WALL_BIN).floor()
		bins[clampi(int(mid.y), 0, rows - 1) * cols + clampi(int(mid.x), 0, cols - 1)] = 1
	wall_segments = PackedVector2Array()
	for y in rows:
		var start := -1
		for x in cols + 1:
			var filled := x < cols and bins[y * cols + x] != 0
			if filled and start < 0:
				start = x
			elif not filled and start >= 0:
				var wy := arena.position.y + (y + 0.5) * WALL_BIN
				wall_segments.append(project(Vector2(arena.position.x + start * WALL_BIN, wy)))
				wall_segments.append(project(Vector2(
					minf(arena.position.x + x * WALL_BIN, arena.end.x), wy)))
				start = -1

## A coarse picture of the ground the collapse has taken, as runs.
func _sample_void() -> void:
	void_segments = PackedVector2Array()
	var voided := _terrain.voided
	if run.phase != run.Phase.CLEARED or voided.is_empty():
		return
	var origin := _terrain.origin
	var lo := Vector2i(((_bounds.position - origin) / Terrain.CELL).floor())
	var hi := Vector2i(((_bounds.end - origin) / Terrain.CELL).floor())
	lo = lo.clamp(Vector2i.ZERO, Vector2i(_terrain.w, _terrain.h))
	hi = hi.clamp(Vector2i.ZERO, Vector2i(_terrain.w, _terrain.h))
	var half := VOID_STRIDE / 2
	for cy in range(lo.y + half, hi.y, VOID_STRIDE):
		var start := -1
		var cx := lo.x
		while true:
			var gone := cx < hi.x and voided[cy * _terrain.w + mini(cx + half, hi.x - 1)] != 0
			if gone and start < 0:
				start = cx
			elif not gone and start >= 0:
				var wy := origin.y + (cy + 0.5) * Terrain.CELL
				void_segments.append(project(Vector2(origin.x + start * Terrain.CELL, wy)))
				void_segments.append(project(Vector2(origin.x + mini(cx, hi.x) * Terrain.CELL, wy)))
				start = -1
			if cx >= hi.x:
				break
			cx += VOID_STRIDE

## Live markers in radar space: {kind, pos, color, downed, local, captured}.
## Drawn in order, so players come last and sit on top.
func blips() -> Array:
	var out := []
	if run == null or _terrain == null:
		return out
	if _terrain.has_gate():
		_blip(out, Pips.Kind.TELEPORTER, _terrain.teleporter_pos(),
			Pips.TELEPORT_CYAN if Pips.teleporter_live(run) else PAD_OFFLINE)
	for i in mini(run.caches.chest_count, ArenaCaches.MAX_CHESTS):
		if run.caches.chest_alive[i] != 0:
			_blip(out, Pips.Kind.CHEST, run.caches.chest_pos[i], Pips.CHEST_AMBER)
	if Pips.ops_active(run):
		_blip(out, Pips.Kind.OPS, run.ops_pos, Pips.OPS_PURPLE)
	if run.subnet == 1 and Pips.boss_fight(run):
		for k in mini(_terrain.spire_points.size(), run._spire_captured.size()):
			var taken: bool = run._spire_captured[k] != 0
			_blip(out, Pips.Kind.SPIRE, _terrain.spire_points[k],
				CAPTURED if taken else Pips.SPIRE_BLUE)
			out[-1]["captured"] = taken
	var boss: Vector2 = Pips.boss_pos(run)
	if boss.is_finite():
		_blip(out, Pips.Kind.BOSS, boss, Pips.BOSS_RED)
	# The local slot goes last so a stacked party never hides it.
	for k in range(1, SessionRules.MAX_PLAYERS + 1):
		var s: int = (run.local_slot + k) % SessionRules.MAX_PLAYERS
		var state: int = run.slot_state[s]
		if state != run.SlotState.LIVE and state != run.SlotState.DEAD:
			continue
		var downed: bool = state == run.SlotState.DEAD
		_blip(out, Pips.Kind.PLAYER, run.player_pos[s] if downed else run.player_render_pos[s],
			Pips.DOWNED_RED if downed else run.slot_hue(s))
		out[-1]["downed"] = downed
		out[-1]["local"] = s == run.local_slot
	return out

func _blip(out: Array, kind: int, world: Vector2, color: Color) -> void:
	out.append({"kind": kind, "pos": project(world).clamp(Vector2(3, 3), SIZE - Vector2(3, 3)),
		"color": color, "downed": false, "local": false, "captured": false})

func _draw() -> void:
	if run == null or _terrain == null:
		return
	draw_rect(Rect2(Vector2.ZERO, SIZE), BG)
	if void_segments.size() >= 2:
		draw_multiline(void_segments, VOID, 2.0)
	if wall_segments.size() >= 2:
		draw_multiline(wall_segments, WALL, 1.5)
	for line in outlines:
		draw_polyline(line, OUTLINE, 1.0)
	draw_rect(Rect2(Vector2(0.5, 0.5), SIZE - Vector2.ONE), BORDER, false, 1.0)
	draw_line(Vector2.ZERO, Vector2(24, 0), OUTLINE, 2.0)
	draw_line(SIZE - Vector2(24, 0), SIZE, OUTLINE, 2.0)
	var beat := 0.5 + 0.5 * sin(_time * 6.0)
	for blip in blips():
		var p: Vector2 = blip["pos"]
		var color: Color = blip["color"]
		match blip["kind"]:
			Pips.Kind.TELEPORTER:
				var r := 4.0
				if Pips.teleporter_live(run):
					color = Pips.TELEPORT_CYAN.lerp(Pips.TELEPORT_GOLD, beat)
					r = 4.0 + 1.5 * beat
				draw_polyline(PackedVector2Array([p + Vector2(0, -r), p + Vector2(r, 0),
					p + Vector2(0, r), p + Vector2(-r, 0), p + Vector2(0, -r)]), color, 1.5)
			Pips.Kind.CHEST:
				draw_rect(Rect2(p - Vector2(2, 2), Vector2(4, 4)), color)
			Pips.Kind.OPS:
				draw_rect(Rect2(p - Vector2(3, 3), Vector2(6, 6)), color, false, 1.5)
			Pips.Kind.SPIRE:
				var tri := PackedVector2Array([p + Vector2(0, -4), p + Vector2(3.5, 2.5), p + Vector2(-3.5, 2.5)])
				draw_colored_polygon(tri, color)
			Pips.Kind.BOSS:
				draw_circle(p, 3.0 + beat, color)
			Pips.Kind.PLAYER:
				if blip["downed"]:
					color.a = 0.35 + 0.65 * beat
				draw_circle(p, 3.0 if blip["local"] else 2.0, color)
				if blip["local"]:
					draw_arc(p, 5.0, 0.0, TAU, 16, Color.WHITE, 1.0)
