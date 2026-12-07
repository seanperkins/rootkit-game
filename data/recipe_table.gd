class_name RecipeTable extends RefCounted

## The twenty recipes, and the fused modules they produce.
##
## A recipe is three EXACT module ids. Nothing is matched by kind or tag: a
## fusion is a specific thing you assembled, and the recipe panel can name it.
##
## Fused modules are VECTORs. That is load-bearing — Compiler._fold freezes a
## vector's cooldown and travel against rank and grows its radius at a quarter
## rate, and a fused module wants all three. It also means they may not carry
## cadence_mult, so each one's trigger cadence is baked into its cooldown, and
## every one must clear MIN_COOLDOWN / MIN_CADENCE_FRACTION = 0.41667.
##
## Every vector, every trigger and every payload appears at least once, so no
## card is ever a dead end for a player hunting recipes.
##
## DAMAGE IS DERIVED, NOT CHOSEN. Fusion consumes three MAXED modules and returns
## a rank-1 one, so each fused module's damage is set so its rank-1 output at
## least matches the triple it eats — otherwise fusing is a downgrade and the
## correct play is never to fuse. The triple's rate is measured with its cadence
## floored at its VECTOR's base cooldown: an event trigger compounds a large
## cadence bonus (on_hit at rank 5 is 0.62^5) but cannot sustainably out-fire its
## own events, so the uncapped figure is theoretical rather than real. Six
## recipes already cleared parity and were left alone.
## tests/test_fusion.gd pins the property; re-derive rather than eyeballing.
##
## The weapons pass rehomed seven recipes onto stronger base vectors and
## re-derived their damage under the rule above; five recipes now sit on
## broadcast, so five fused modules each out-fire a rank-5 broadcast-plus-
## trigger. That is the intended cost of one vector per kind.

const S := Module.Slot
const V := Module.VectorKind
const T := Module.TriggerKind
const G := Module.Targeting

class Recipe extends RefCounted:
	var vector_id: StringName
	var trigger_id: StringName
	var payload_id: StringName
	var fused: Module
	func _init(v: StringName, t: StringName, p: StringName, f: Module) -> void:
		vector_id = v
		trigger_id = t
		payload_id = p
		fused = f

static func _f(id: StringName, name: String, stats: Dictionary,
		vk: int, tk: int, tg: int = G.NEAREST, tags: Array = []) -> Module:
	var m := Module.make(id, name, S.VECTOR, stats, tags, vk, tk)
	m.targeting = tg
	m.is_fused = true
	return m

## Built once. match_exploit is called per row, matched_recipes per exploit and
## near_miss per exploit per recipe, so rebuilding twenty Module resources per
## call put a hundred-odd allocations behind one block payout.
static var _all: Array = []

static func all() -> Array:
	if _all.is_empty():
		_all = _build()
	return _all

static func _build() -> Array:
	return [
		Recipe.new(&"packet", &"on_kill", &"race_condition",
			_f(&"hollow_point", "hollow_point()",
				{&"damage": 62.0, &"projectile_speed": 640.0, &"cooldown": 0.55,
				 &"travel": 900.0, &"pierce": 2.0}, V.PACKET, T.ON_KILL)),
		Recipe.new(&"broadcast", &"interval", &"overclock",
			_f(&"pulse_train", "pulse_train()",
				{&"damage": 22.5, &"radius": 150.0, &"cooldown": 0.55},
				V.BROADCAST, T.INTERVAL)),
		Recipe.new(&"chain", &"on_hit", &"heap_spray",
			_f(&"arp_storm", "arp_storm()",
				{&"damage": 26.0, &"chain_count": 8.0, &"radius": 200.0,
				 &"cooldown": 0.62}, V.CHAIN, T.ON_HIT, G.FARTHEST)),
		Recipe.new(&"beam", &"interval", &"buffer_overflow",
			_f(&"railgun", "railgun()",
				{&"damage": 61.0, &"pierce": 8.0, &"radius": 420.0,
				 &"cooldown": 0.65}, V.BEAM, T.INTERVAL)),
		Recipe.new(&"spike", &"on_kill", &"fork_bomb",
			_f(&"stack_smash", "stack_smash()",
				{&"damage": 93.5, &"radius": 210.0, &"cooldown": 0.70,
				 &"execute_below": 0.18}, V.CONE, T.ON_KILL)),
		Recipe.new(&"broadcast", &"interval", &"tarpit",
			_f(&"dragnet", "dragnet()",
				{&"damage": 26.0, &"radius": 380.0, &"cooldown": 1.0,
				 &"slow_amount": 0.60, &"slow_duration": 2.5},
				V.BROADCAST, T.INTERVAL, G.NEAREST, [&"slow"])),
		Recipe.new(&"packet", &"on_kill", &"bitmask",
			_f(&"zero_day", "zero_day()",
				{&"damage": 118.5, &"projectile_speed": 900.0, &"cooldown": 1.05,
				 &"travel": 1600.0, &"pierce": 6.0, &"homing": 2.6},
				V.PACKET, T.ON_KILL, G.STRONGEST)),
		Recipe.new(&"landmine", &"interval", &"corrupt",
			_f(&"logic_bomb", "logic_bomb()",
				{&"damage": 59.5, &"corruption": 26.5, &"radius": 190.0,
				 &"cooldown": 1.3}, V.MINE, T.INTERVAL, G.NEAREST,
				[&"aoe", &"corruption"])),
		Recipe.new(&"chain", &"on_flip", &"worm",
			_f(&"botnet_cascade", "botnet_cascade()",
				{&"damage": 20.0, &"corruption": 14.5, &"chain_count": 10.0,
				 &"radius": 220.0, &"cooldown": 0.55}, V.CHAIN, T.ON_FLIP,
				G.NEAREST, [&"corruption"])),
		Recipe.new(&"bounce", &"on_hit", &"harden",
			_f(&"bulkhead", "bulkhead()",
				{&"damage": 14.0, &"radius": 230.0, &"cooldown": 0.80,
				 &"knockback": 420.0, &"ward_armor": 3.0, &"ward_duration": 2.5},
				V.PULSE, T.ON_HIT)),
		Recipe.new(&"mirror", &"interval", &"nice",
			_f(&"aegis", "aegis()",
				{&"damage": 18.5, &"radius": 110.0, &"cooldown": 1.6,
				 &"orbit_count": 8.0, &"pierce": 3.0, &"ward_clock_speed": 20.0,
				 &"ward_duration": 1.6}, V.ORBIT, T.INTERVAL)),
		Recipe.new(&"broadcast", &"interval", &"keylog",
			_f(&"tar_siphon", "tar_siphon()",
				{&"damage": 23.5, &"radius": 300.0, &"cooldown": 0.9,
				 &"slow_amount": 0.65, &"slow_duration": 2.5, &"lifesteal": 0.9},
				V.BROADCAST, T.INTERVAL, G.NEAREST, [&"slow"])),
		Recipe.new(&"bounce", &"on_damage_taken", &"sandbox",
			_f(&"panic_room", "panic_room()",
				{&"damage": 51.5, &"radius": 280.0, &"cooldown": 0.9,
				 &"knockback": 620.0, &"ward_defense": 26.0,
				 &"ward_duration": 3.0, &"burst": 4.0},
				V.PULSE, T.ON_DAMAGE_TAKEN)),
		Recipe.new(&"broadcast", &"on_kill", &"checksum",
			_f(&"redundancy", "redundancy()",
				{&"damage": 41.0, &"radius": 130.0, &"cooldown": 0.85,
				 &"shield": 60.0, &"botnet_cap": 6.0, &"botnet_lifetime": 14.0,
				 &"botnet_damage_ratio": 0.6}, V.BROADCAST, T.ON_KILL)),
		# 0.42 against a 0.41667 floor — a 0.8% margin, and the one number in
		# this table a balance tweak can break silently. Pinned by name in
		# tests/test_fusion.gd so an edit trips a check, not the validator.
		Recipe.new(&"packet", &"on_hit", &"overclock",
			_f(&"syn_flood", "syn_flood()",
				{&"damage": 47.5, &"projectile_speed": 560.0, &"cooldown": 0.42,
				 &"travel": 520.0, &"split_count": 3.0}, V.PACKET, T.ON_HIT)),
		Recipe.new(&"packet", &"interval", &"fork_bomb",
			_f(&"frag_packet", "frag_packet()",
				{&"damage": 69.0, &"projectile_speed": 480.0, &"cooldown": 0.55,
				 &"travel": 620.0, &"blast_radius": 110.0}, V.PACKET, T.INTERVAL,
				G.NEAREST, [&"aoe"])),
		Recipe.new(&"chain", &"interval", &"botnet_expand",
			_f(&"hivemind", "hivemind()",
				{&"damage": 24.5, &"chain_count": 5.0, &"radius": 200.0,
				 &"cooldown": 0.70, &"botnet_cap": 8.0, &"botnet_lifetime": 18.0,
				 &"botnet_damage_ratio": 0.7}, V.CHAIN, T.INTERVAL)),
		Recipe.new(&"broadcast", &"on_low_integrity", &"sandbox",
			_f(&"last_resort", "last_resort()",
				{&"damage": 84.0, &"radius": 460.0, &"cooldown": 1.2,
				 &"burst": 6.0, &"ward_defense": 30.0, &"ward_duration": 4.0},
				V.BROADCAST, T.ON_LOW_INTEGRITY)),
		Recipe.new(&"beam", &"on_level_up", &"buffer_overflow",
			_f(&"core_dump", "core_dump()",
				{&"damage": 84.5, &"pierce": 10.0, &"radius": 460.0,
				 &"cooldown": 0.9, &"burst": 12.0}, V.BEAM, T.ON_LEVEL_UP)),
		Recipe.new(&"landmine", &"on_kill", &"bitmask",
			_f(&"minefield", "minefield()",
				{&"damage": 53.5, &"radius": 170.0, &"cooldown": 0.85,
				 &"split_count": 3.0, &"pierce": 2.0}, V.MINE, T.ON_KILL,
				G.NEAREST, [&"aoe"])),
	]

## The recipe a row matches exactly, or null. A row missing any of the three
## matches nothing — an incomplete row is not a partial fusion.
static func match_exploit(ex: Exploit) -> Recipe:
	if ex.head_is_fused() or ex.vector == null or ex.trigger == null:
		return null
	var p: EquippedModule = ex.payloads[0]
	if p == null:
		return null
	for r in all():
		if r.vector_id == ex.vector.module.id \
				and r.trigger_id == ex.trigger.module.id \
				and r.payload_id == p.module.id:
			return r
	return null

static func by_fused_id() -> Dictionary:
	var d := {}
	for r in all():
		d[r.fused.id] = r
	return d

## The module id a row is a SINGLE module short of, or &"" when it is short of
## none or of more than one. This lives here rather than in run.gd because it is
## a question about recipes, and the arena has no business knowing a recipe's
## shape or an exploit's slots.
static func near_miss(ex: Exploit) -> StringName:
	if ex.head_is_fused():
		return &""
	for r in all():
		var want: StringName = &""
		var misses := 0
		for pair in [[ex.vector, r.vector_id], [ex.trigger, r.trigger_id],
				[ex.payloads[0], r.payload_id]]:
			var em: EquippedModule = pair[0]
			if em == null or em.module.id != pair[1]:
				misses += 1
				want = pair[1]
		if misses == 1:
			return want
	return &""

static var _module_names: Dictionary = {}

static func _module_name(id: StringName) -> String:
	if _module_names.is_empty():
		for m in ModuleTable.all():
			_module_names[m.id] = m.display_name
	return _module_names.get(id, String(id))

## Fusion progress for `lo`: one entry per recipe with at least one constituent
## held, ordered READY, CLOSE, STARTED, then most owned, then table order. A
## recipe whose fused head is already held is left out.
##
## `owned_count` counts constituents held ANYWHERE. Fusion needs one row to hold
## all three, so 3/3 split across rows or under rank is CLOSE, not READY. READY
## is exactly Loadout.can_fuse, so the radar never promises a fusion the game
## would refuse. `discovered` is SaveGame.discovered_fusions().
static func radar_entries(lo: Loadout, discovered: Array) -> Array:
	var out := []
	if lo == null:
		return out
	var known := {}
	for id in discovered:
		known[str(id)] = true
	# Three statuses by up to three owned. Filling buckets in table order gives
	# a total order with no comparator (sort_custom is not stable).
	var buckets := [[], [], [], [], [], [], [], [], []]
	for r in all():
		if lo.holds(r.fused.id) >= 0:
			continue
		var owned := 0
		var missing := []
		for id in [r.vector_id, r.trigger_id, r.payload_id]:
			if lo.holds(id) >= 0:
				owned += 1
			else:
				missing.append(_module_name(id))
		if owned == 0:
			continue
		var ready_row := -1
		if owned == 3:
			for row in lo.exploits.size():
				if lo.can_fuse(row, r.fused):
					ready_row = row
					break
		var band := 0 if ready_row >= 0 else (1 if owned >= 2 else 2)
		var seen: bool = known.has(String(r.fused.id))
		buckets[band * 3 + 3 - owned].append({
			&"recipe": r,
			&"status": ["READY", "CLOSE", "STARTED"][band],
			&"owned_count": owned,
			&"total_count": 3,
			&"ready_row": ready_row,
			&"discovered": seen,
			&"missing_names": missing,
			&"display_name": r.fused.display_name if seen else "???",
		})
	for bucket in buckets:
		out.append_array(bucket)
	return out

## Pure, deterministic table-order recipe badge lookup for a candidate card `m`
## placed/ranked with `rank_delta` on `lo`. Priority: ready > completes > progress.
static func card_badge(lo: Loadout, m: Module, rank_delta: int = 1) -> Dictionary:
	if lo == null or m == null or m.is_fused:
		return {}
	var delta := maxi(1, rank_delta)
	var targets: Array = lo.legal_targets(m)
	if targets.is_empty():
		return {}
	var best_completes: Dictionary = {}
	var best_progress: Dictionary = {}
	for r in all():
		if m.id != r.vector_id and m.id != r.trigger_id and m.id != r.payload_id:
			continue
		if lo.holds(r.fused.id) >= 0:
			continue
		var want := [r.vector_id, r.trigger_id, r.payload_id]
		for t in targets:
			var row: int = t.exploit
			if row < 0 or row >= lo.exploits.size():
				continue
			var ex: Exploit = lo.exploits[row]
			if ex.head_is_fused():
				continue
			var before_matches := 0
			var after_matches := 0
			var after_ready := true
			for sl in Exploit.SLOT_COUNT:
				var cur: EquippedModule = ex.at(sl)
				var want_id: StringName = want[sl]
				if cur != null and cur.module.id == want_id:
					before_matches += 1
				var after_id: StringName = &""
				var after_rank := 0
				if sl == t.slot:
					after_id = m.id
					if cur != null and cur.module.id == m.id:
						after_rank = mini(cur.rank + delta, m.max_rank)
					else:
						after_rank = mini(delta, m.max_rank)
				elif cur != null:
					after_id = cur.module.id
					after_rank = cur.rank
				if after_id == want_id:
					after_matches += 1
					if after_rank < Exploit.FUSION_MIN_RANK:
						after_ready = false
				else:
					after_ready = false
			if after_matches == 3 and after_ready:
				return {&"kind": &"ready", &"fused": r.fused.display_name, &"row": row}
			if best_completes.is_empty() and before_matches < 3 and after_matches == 3:
				best_completes = {&"kind": &"completes", &"fused": r.fused.display_name, &"row": row}
			elif best_progress.is_empty() and before_matches == 1 and after_matches == 2:
				best_progress = {&"kind": &"progress", &"count": 2, &"fused": r.fused.display_name, &"row": row}
	if not best_completes.is_empty():
		return best_completes
	return best_progress
