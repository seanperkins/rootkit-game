extends SceneTree

## The per-subnet world palettes: three distinct looks, the first one unchanged
## from before there were any, and none of them bright enough to swallow what
## stands on it.

var failures := 0
var finished := {}

const CASES := ["three_subnets_look_different", "out_of_range_subnets_clamp",
	"subnet_one_is_the_classic_look", "floor_faces_and_edges_keep_their_order",
	"entities_stand_out_from_every_floor", "standing_wireframes_never_pass_for_gold",
	"zone_borders_keep_their_identity",
	"renderers_wear_the_current_subnet"]

const KEYS := ["ground", "line", "edge", "glow", "face_near", "face_side", "rib",
	"circuit_hue", "wall_body", "wall_hues", "prop_top", "prop_near", "prop_side",
	"prop_edge", "gate_top", "gate_edge", "chunk_top", "chunk_near", "chunk_side",
	"chunk_edge", "frame_mix", "env_bg", "walkway"]

const ZONE_PANELS := preload("res://scripts/run/zone_panels.gd")

func _initialize() -> void:
	SaveGame.use_test_paths()
	print("ROOTKIT — subnet palettes\n")
	three_subnets_look_different()
	out_of_range_subnets_clamp()
	subnet_one_is_the_classic_look()
	floor_faces_and_edges_keep_their_order()
	entities_stand_out_from_every_floor()
	standing_wireframes_never_pass_for_gold()
	zone_borders_keep_their_identity()
	await renderers_wear_the_current_subnet()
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

## Silent on success: the per-colour sweeps would otherwise bury the verdict.
func _require(label: String, ok: bool) -> void:
	if not ok:
		print("  FAIL  %s" % label)
		failures += 1

func _distance(a: Color, b: Color) -> float:
	return Vector3(a.r, a.g, a.b).distance_to(Vector3(b.r, b.g, b.b))

## WCAG contrast ratio. HDR channels are clamped to what an SDR screen shows.
func _contrast(a: Color, b: Color) -> float:
	var la := a.clamp().srgb_to_linear().get_luminance()
	var lb := b.clamp().srgb_to_linear().get_luminance()
	return (maxf(la, lb) + 0.05) / (minf(la, lb) + 0.05)

func three_subnets_look_different() -> void:
	for n in [1, 2, 3]:
		var pal := SubnetPalette.for_subnet(n)
		var missing := KEYS.filter(func(k): return not pal.has(k))
		_check("subnet %d has every key" % n, missing, [])
		_check("subnet %d has one body and hue per wall kind" % n,
			[pal.wall_body.size(), pal.wall_hues.size()], [3, 3])
	for pair in [[1, 2], [1, 3], [2, 3]]:
		var a := SubnetPalette.for_subnet(pair[0])
		var b := SubnetPalette.for_subnet(pair[1])
		# Dark masses sit close together in RGB by nature, so their bar is lower.
		for key in ["edge", "rib", "circuit_hue", "prop_edge"]:
			_require("subnets %s differ on %s" % [pair, key], _distance(a[key], b[key]) > 0.2)
		for key in ["ground", "face_near", "prop_near", "walkway"]:
			_require("subnets %s differ on %s" % [pair, key], _distance(a[key], b[key]) > 0.025)
		_require("subnets %s differ on env_bg" % [pair], _distance(a.env_bg, b.env_bg) > 0.015)
	finished["three_subnets_look_different"] = true

func out_of_range_subnets_clamp() -> void:
	for n in [0, -5, -9223372036854775807]:
		_check("subnet %d takes the first palette" % n,
			is_same(SubnetPalette.for_subnet(n), SubnetPalette.for_subnet(1)), true)
	for n in [4, 99, 9223372036854775807]:
		_check("subnet %d takes the last palette" % n,
			is_same(SubnetPalette.for_subnet(n), SubnetPalette.for_subnet(3)), true)
	_check("a lookup hands out the one shared entry, not a copy",
		is_same(SubnetPalette.for_subnet(2), SubnetPalette.for_subnet(2)), true)
	_check("which nobody can write to", SubnetPalette.for_subnet(2).is_read_only(), true)
	finished["out_of_range_subnets_clamp"] = true

## The literals backdrop.gd, props.gd and run.gd's _draw_chunk carried before
## palettes existed.
func subnet_one_is_the_classic_look() -> void:
	var classic := {
		"ground": Color(0.22 * 0.040, 0.62 * 0.040, 0.44 * 0.050),
		"line": Color(0.07, 0.18, 0.17, 0.60), "edge": Color(0.35, 1.00, 0.75, 0.9),
		"glow": Color(0.12, 0.45, 0.34, 0.35), "face_near": Color(0.035, 0.125, 0.100),
		"face_side": Color(0.018, 0.070, 0.058), "rib": Color(0.20, 0.62, 0.48, 0.75),
		"circuit_hue": Color(0.22, 0.62, 0.44),
		"prop_top": Color(0.08, 0.20, 0.17), "prop_near": Color(0.045, 0.13, 0.11),
		"prop_side": Color(0.025, 0.08, 0.07), "prop_edge": Color(0.30, 0.72, 0.55),
		"gate_top": Color(0.07, 0.17, 0.15), "gate_edge": Color(0.30, 0.50, 0.44),
		"chunk_top": Color(0.20, 0.09, 0.10), "chunk_near": Color(0.13, 0.05, 0.06),
		"chunk_side": Color(0.08, 0.03, 0.04), "chunk_edge": Color(1.1, 0.30, 0.28),
		# run.gd's environment background and walkway floor literals.
		"env_bg": Color(0.016, 0.031, 0.027), "walkway": Color(0.035, 0.085, 0.075),
	}
	var pal := SubnetPalette.for_subnet(1)
	for key in classic:
		_require("classic %s: got %s, want %s" % [key, pal[key], classic[key]],
			pal[key].is_equal_approx(classic[key]))
	var hues := [Color(0.40, 0.95, 0.70), Color(0.40, 0.80, 0.94), Color(0.65, 0.76, 0.94)]
	_check("classic wall bodies", pal.wall_body, hues)
	_check("classic wall hues", pal.wall_hues, hues)
	_check("classic zone borders are untinted", pal.frame_mix, 0.0)
	finished["subnet_one_is_the_classic_look"] = true

func floor_faces_and_edges_keep_their_order() -> void:
	var classic_circuit: float = SubnetPalette.for_subnet(1).circuit_hue.get_luminance()
	for n in [1, 2, 3]:
		var pal := SubnetPalette.for_subnet(n)
		var tag := "subnet %d: " % n
		_require(tag + "the floor is dark", pal.ground.get_luminance() < 0.05)
		for key in ["env_bg", "walkway"]:
			var c: Color = pal[key]
			_require(tag + key + " is not HDR", maxf(c.r, maxf(c.g, c.b)) <= 1.0)
		_require(tag + "the backdrop void is dark", pal.env_bg.get_luminance() < 0.05)
		_require(tag + "the walkway is lighter than the void",
			pal.walkway.get_luminance() > pal.env_bg.get_luminance())
		_require(tag + "the edge is bright",
			pal.edge.get_luminance() > 4.0 * pal.face_near.get_luminance())
		_require(tag + "the ribs are bright",
			pal.rib.get_luminance() > 4.0 * pal.face_near.get_luminance())
		for family in ["face", "prop", "chunk"]:
			_require(tag + family + " near face is lighter than the side face",
				pal[family + "_near"].get_luminance() > pal[family + "_side"].get_luminance())
		for family in ["prop", "chunk"]:
			_require(tag + family + " top is lighter than the near face",
				pal[family + "_top"].get_luminance() > pal[family + "_near"].get_luminance())
			_require(tag + family + " edge outshines the top",
				pal[family + "_edge"].get_luminance() > 2.0 * pal[family + "_top"].get_luminance())
		for kind in 3:
			_require(tag + "wall %d wireframe outshines its lid" % kind,
				(pal.wall_hues[kind] * 0.78).get_luminance()
				> (pal.wall_body[kind] * 0.72).get_luminance())
		_require(tag + "the circuitry is no louder than the classic one",
			pal.circuit_hue.get_luminance() <= classic_circuit + 0.001)
	finished["floor_faces_and_edges_keep_their_order"] = true

func entities_stand_out_from_every_floor() -> void:
	var colours := {}
	for row in EnemyTable.all():
		colours[row.id] = row.color
	_check("every enemy colour is swept", colours.size(), EnemyTable.all().size())
	# run.gd's renderer constants: corruption, the three shard tiers, hostile fire.
	colours[&"corruption"] = Color(1.5, 0.25, 1.5)
	colours[&"shard_green"] = Color(0.45, 1.5, 0.95)
	colours[&"shard_cyan"] = Color(0.35, 1.85, 2.2)
	colours[&"shard_gold"] = Color(2.1, 1.65, 0.35)
	colours[&"hostile"] = Color(2.0, 0.45, 0.4)
	for n in [1, 2, 3]:
		var pal := SubnetPalette.for_subnet(n)
		for id in colours:
			for floor_key in ["ground", "env_bg", "walkway"]:
				_require("subnet %d: %s reads against %s" % [n, id, floor_key],
					_contrast(colours[id], pal[floor_key]) >= 4.5)
			# The shader runs the traces at about half strength between pulses.
			_require("subnet %d: %s reads over the circuitry" % [n, id],
				_contrast(colours[id], pal.circuit_hue * 0.5) >= 2.5)
	finished["entities_stand_out_from_every_floor"] = true

## Walls, rails and gate posts draw OVER the entities, so their lines must not
## share a look with what is read as gold: apart in hue, or plainly paler.
func standing_wireframes_never_pass_for_gold() -> void:
	var golds := {"capture block": Color(1.6, 1.15, 0.35), "tier-2 shard": Color(2.1, 1.65, 0.35)}
	for row in EnemyTable.all():
		if row.id in [&"sentinel", &"data_courier"]:
			golds[String(row.id)] = row.color
	_check("four golds to stay clear of", golds.size(), 4)
	for n in [1, 2, 3]:
		var pal := SubnetPalette.for_subnet(n)
		var lines: Array = pal.wall_hues + [pal.prop_edge, pal.gate_edge]
		for line: Color in lines:
			for gold in golds:
				var other: Color = golds[gold]
				var turn := absf(line.h - other.h)
				var degrees := minf(turn, 1.0 - turn) * 360.0
				_require("subnet %d: line %s passes for the %s" % [n, line, gold],
					degrees >= 20.0 or other.s - line.s >= 0.3)
	finished["standing_wireframes_never_pass_for_gold"] = true

func zone_borders_keep_their_identity() -> void:
	for n in [1, 2, 3]:
		var pal := SubnetPalette.for_subnet(n)
		for own in ZONE_PANELS.HUES.size():
			var framed := SubnetPalette.frame_tint(pal, ZONE_PANELS.HUES[own])
			for other in ZONE_PANELS.HUES.size():
				if other != own:
					_require("subnet %d: zone %d's border is not mistakable for zone %d" % [n, own, other],
						_distance(framed, ZONE_PANELS.HUES[own])
						< 0.5 * _distance(framed, ZONE_PANELS.HUES[other]))
	finished["zone_borders_keep_their_identity"] = true

func renderers_wear_the_current_subnet() -> void:
	SaveGame.use_fresh_state()
	var r: Node2D = load("res://scenes/run.tscn").instantiate()
	r.external_drive = true
	root.add_child(r)
	await process_frame
	var backdrop: Node2D = r.get_node("Backdrop")
	var props: Node2D = r.get_node("Props")
	var panels: Node2D = r.get_node("ZonePanels")
	var draws := {}
	for layer in [backdrop, props, panels]:
		layer.draw.connect(func(): draws[layer.name] = int(draws.get(layer.name, 0)) + 1)
	var before: int = 0
	_check("a new run opens on subnet 1's backdrop",
		r._world_env.background_color, SubnetPalette.for_subnet(1).env_bg)
	for n in [2, 3, 1]:
		r.terrain = r._make_subnet_terrain(n, -1)
		r.player_pos[r.view_slot] = r.terrain.arena().get_center()
		before = r._state_hash()
		draws.clear()
		await process_frame
		await process_frame
		for layer in [backdrop, props, panels]:
			_require("subnet %d: %s redrew" % [n, layer.name], draws.get(layer.name, 0) > 0)
		var pal := SubnetPalette.for_subnet(n)
		_check("subnet %d: props hold its palette" % n, is_same(props._pal, pal), true)
		_check("subnet %d: zone panels hold its palette" % n, is_same(panels._pal, pal), true)
		_check("subnet %d: the backdrop void takes its colour" % n,
			r._world_env.background_color, pal.env_bg)
		var walls := 0
		for entry in r.terrain.rects:
			if entry[1] != Terrain.Kind.WALL:
				continue
			walls += 1
			var v = props._wall_visual(entry[0])
			var kind := absi(hash(entry[0])) % 3
			_require("subnet %d: wall wireframe comes from the palette" % n,
				v.hue == pal.wall_hues[kind])
			_require("subnet %d: wall faces come from the palette" % n,
				v.near_color.is_equal_approx(pal.wall_body[kind] * 0.38))
			_require("subnet %d: wall near face is lighter than the side" % n,
				v.near_color.get_luminance() > v.side_color.get_luminance())
		_check("subnet %d has walls to check" % n, walls > 0, true)
		_check("subnet %d: drawing leaves the simulation alone" % n, r._state_hash(), before)
	r.free()
	await process_frame
	finished["renderers_wear_the_current_subnet"] = true
