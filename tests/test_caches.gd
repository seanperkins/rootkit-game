extends SceneTree

## Pure unit tests for ArenaCaches: enums, constants, deterministic cache
## population & drop weights, cache damage/radius breaks, pickup caps/aging/
## reuse/collection, chest caps/collection, serialization round-trip, and
## hostile validate_state/from_dict rejection.

const EXPECTED_CHECKS := 195

var failures := 0
var checks := 0

func _initialize() -> void:
	print("ROOTKIT — arena caches\n")
	enums_and_constants()
	populate_determinism_and_weights()
	cache_damage_and_radius()
	pickups_lifecycle_caps_and_collection()
	chests_lifecycle_and_collection()
	serialization_and_hostile_validation()
	print("")
	if checks != EXPECTED_CHECKS:
		print("  FAIL — ran %d checks, expected %d (a function aborted early)"
			% [checks, EXPECTED_CHECKS])
		failures += 1
	if failures == 0: print("  PASS — all cases")
	else: print("  FAIL — %d assertion(s)" % failures)
	quit(1 if failures > 0 else 0)

func _check(label: String, got, want) -> void:
	checks += 1
	if got == want or (got is float and want is float and abs(got - want) < 1e-5):
		print("  ok    %s" % label)
	else:
		print("  FAIL  %s — got %s, want %s" % [label, got, want])
		failures += 1

func _rng(seed_val: int) -> RandomNumberGenerator:
	var r := RandomNumberGenerator.new()
	r.seed = seed_val
	return r

func _grid_placer(rng: RandomNumberGenerator) -> Vector2:
	return Vector2(rng.randf_range(-400.0, 400.0), rng.randf_range(-400.0, 400.0))

func enums_and_constants() -> void:
	_check("DropKind.REPAIR", ArenaCaches.DropKind.REPAIR, 0)
	_check("DropKind.MAGNET", ArenaCaches.DropKind.MAGNET, 1)
	_check("DropKind.EMP", ArenaCaches.DropKind.EMP, 2)
	_check("DropKind.SALVAGE", ArenaCaches.DropKind.SALVAGE, 3)
	_check("MAX_CACHES", ArenaCaches.MAX_CACHES, 12)
	_check("MAX_PICKUPS", ArenaCaches.MAX_PICKUPS, 24)
	_check("MAX_CHESTS", ArenaCaches.MAX_CHESTS, 8)
	_check("CACHE_RADIUS", ArenaCaches.CACHE_RADIUS, 18.0)
	_check("PICKUP_RADIUS", ArenaCaches.PICKUP_RADIUS, 28.0)
	_check("PICKUP_LIFE", ArenaCaches.PICKUP_LIFE, 45.0)
	_check("CHEST_RADIUS", ArenaCaches.CHEST_RADIUS, 32.0)

	var c := ArenaCaches.new()
	_check("cache_pos sized to MAX_CACHES", c.cache_pos.size(), ArenaCaches.MAX_CACHES)
	_check("cache_hp sized to MAX_CACHES", c.cache_hp.size(), ArenaCaches.MAX_CACHES)
	_check("cache_max_hp sized to MAX_CACHES", c.cache_max_hp.size(), ArenaCaches.MAX_CACHES)
	_check("cache_alive sized to MAX_CACHES", c.cache_alive.size(), ArenaCaches.MAX_CACHES)
	_check("cache_drop sized to MAX_CACHES", c.cache_drop.size(), ArenaCaches.MAX_CACHES)
	_check("cache_count starts 0", c.cache_count, 0)
	_check("pickup_pos sized to MAX_PICKUPS", c.pickup_pos.size(), ArenaCaches.MAX_PICKUPS)
	_check("pickup_kind sized to MAX_PICKUPS", c.pickup_kind.size(), ArenaCaches.MAX_PICKUPS)
	_check("pickup_life sized to MAX_PICKUPS", c.pickup_life.size(), ArenaCaches.MAX_PICKUPS)
	_check("pickup_alive sized to MAX_PICKUPS", c.pickup_alive.size(), ArenaCaches.MAX_PICKUPS)
	_check("pickup_count starts 0", c.pickup_count, 0)
	_check("chest_pos sized to MAX_CHESTS", c.chest_pos.size(), ArenaCaches.MAX_CHESTS)
	_check("chest_subnet sized to MAX_CHESTS", c.chest_subnet.size(), ArenaCaches.MAX_CHESTS)
	_check("chest_alive sized to MAX_CHESTS", c.chest_alive.size(), ArenaCaches.MAX_CHESTS)
	_check("chest_count starts 0", c.chest_count, 0)

func populate_determinism_and_weights() -> void:
	var a := ArenaCaches.new()
	var b := ArenaCaches.new()
	a.populate(10, 75.0, _grid_placer, _rng(20261203))
	b.populate(10, 75.0, _grid_placer, _rng(20261203))
	_check("populate sets cache_count to 10", a.cache_count, 10)
	_check("populate positions are deterministic", a.cache_pos, b.cache_pos)
	_check("populate drop kinds are deterministic", a.cache_drop, b.cache_drop)
	_check("slot 0 alive with base_hp", a.cache_alive[0] == 1 and a.cache_hp[0] == 75.0 and a.cache_max_hp[0] == 75.0, true)
	_check("slot 9 alive", a.cache_alive[9], 1)
	_check("slot 10 remains dead", a.cache_alive[10], 0)

	# Cap clamp and clearing stale slots on re-populate.
	a.populate(99, 50.0, _grid_placer, _rng(7))
	_check("populate clamps above MAX_CACHES", a.cache_count, ArenaCaches.MAX_CACHES)
	_check("slot MAX_CACHES-1 alive", a.cache_alive[ArenaCaches.MAX_CACHES - 1], 1)
	a.spawn_pickup(Vector2(10, 20), ArenaCaches.DropKind.EMP)
	a.spawn_chest(Vector2(30, 40), 2)
	a.populate(3, 40.0, _grid_placer, _rng(8))
	_check("re-populate updates cache_count down to 3", a.cache_count, 3)
	_check("re-populate clears old slot 3", a.cache_alive[3], 0)
	_check("re-populate keeps existing pickups intact", a.pickup_alive[0], 1)
	_check("re-populate keeps existing chests intact", a.chest_alive[0], 1)

	# Zero / negative count clears cache pool.
	a.populate(0, 40.0, _grid_placer, _rng(9))
	_check("populate(0) sets cache_count to 0", a.cache_count, 0)
	a.populate(-4, 40.0, _grid_placer, _rng(10))
	_check("populate(-4) sets cache_count to 0", a.cache_count, 0)

	# Drop weight distribution over 2400 deterministic caches.
	var counts := [0, 0, 0, 0]
	var rng := _rng(987654)
	var dist := ArenaCaches.new()
	for _batch in 200:
		dist.populate(ArenaCaches.MAX_CACHES, 10.0, _grid_placer, rng)
		for i in dist.cache_count:
			counts[int(dist.cache_drop[i])] += 1
	_check("REPAIR frequency near 30% (620..820 / 2400)", counts[0] >= 620 and counts[0] <= 820, true)
	_check("MAGNET frequency near 25% (500..700 / 2400)", counts[1] >= 500 and counts[1] <= 700, true)
	_check("EMP frequency near 25% (500..700 / 2400)", counts[2] >= 500 and counts[2] <= 700, true)
	_check("SALVAGE frequency near 20% (380..580 / 2400)", counts[3] >= 380 and counts[3] <= 580, true)

	# reset() wipes all three pools.
	a.reset()
	_check("reset clears cache_count", a.cache_count, 0)
	_check("reset clears pickup_count", a.pickup_count, 0)
	_check("reset clears chest_count", a.chest_count, 0)
	_check("reset clears pickup_alive[0]", a.pickup_alive[0], 0)
	_check("reset clears chest_alive[0]", a.chest_alive[0], 0)

func cache_damage_and_radius() -> void:
	var c := ArenaCaches.new()
	var coords := [Vector2(0, 0), Vector2(100, 0), Vector2(118, 0), Vector2(119, 0)]
	var idx_box := [0]
	var fixed_placer := func(_r: RandomNumberGenerator) -> Vector2:
		var p: Vector2 = coords[idx_box[0]]
		idx_box[0] += 1
		return p
	c.populate(4, 100.0, fixed_placer, _rng(123))
	var drop0: int = int(c.cache_drop[0])

	# Invalid damage calls.
	_check("damage_cache(-1) returns false", c.damage_cache(-1, 50.0), false)
	_check("damage_cache(4) out of count returns false", c.damage_cache(4, 50.0), false)
	_check("damage_cache(0, 0) returns false", c.damage_cache(0, 0.0), false)
	_check("damage_cache(0, -10) returns false", c.damage_cache(0, -10.0), false)
	_check("damage_cache(0, NAN) returns false", c.damage_cache(0, NAN), false)
	_check("cache 0 HP unchanged after invalid calls", c.cache_hp[0], 100.0)

	# Partial then lethal overkill damage.
	_check("partial damage returns false", c.damage_cache(0, 40.0), false)
	_check("partial damage subtracts HP", c.cache_hp[0], 60.0)
	_check("partial damage spawns no pickup", c.pickup_count, 0)
	_check("lethal damage returns true", c.damage_cache(0, 85.0), true)
	_check("broken cache HP clamped to 0.0", c.cache_hp[0], 0.0)
	_check("broken cache marked dead", c.cache_alive[0], 0)
	_check("broken cache spawned 1 pickup", c.pickup_count, 1)
	_check("spawned pickup matches cache position", c.pickup_pos[0], Vector2(0, 0))
	_check("spawned pickup matches cache drop kind", int(c.pickup_kind[0]), drop0)
	_check("spawned pickup has full PICKUP_LIFE", c.pickup_life[0], ArenaCaches.PICKUP_LIFE)
	_check("damaging already-dead cache returns false", c.damage_cache(0, 50.0), false)
	_check("already-dead cache spawns no extra pickup", c.pickup_count, 1)

	# Radius damage: center=(0,0), radius=100 -> effective reach=118.0.
	# Slot 0 is dead, slot 1 (100,0) in range, slot 2 (118,0) on boundary, slot 3 (119,0) outside.
	var broken_partial := c.damage_in_radius(Vector2.ZERO, 100.0, 60.0)
	_check("non-lethal damage_in_radius returns empty", broken_partial.size(), 0)
	_check("slot 1 damaged to 40", c.cache_hp[1], 40.0)
	_check("slot 2 damaged to 40 on exact boundary", c.cache_hp[2], 40.0)
	_check("slot 3 untouched outside boundary", c.cache_hp[3], 100.0)

	var broken := c.damage_in_radius(Vector2.ZERO, 100.0, 40.0)
	_check("lethal damage_in_radius breaks [1, 2]", broken, PackedInt32Array([1, 2]))
	_check("two more pickups spawned (total 3)", c.pickup_count, 3)
	_check("slot 3 still alive", c.cache_alive[3], 1)

	# Breaking a cache when pickup pool is full still breaks cleanly.
	while c.spawn_pickup(Vector2(500, 500), ArenaCaches.DropKind.SALVAGE) >= 0:
		pass
	_check("pickup pool filled to MAX_PICKUPS", c.pickup_count, ArenaCaches.MAX_PICKUPS)
	_check("cache 3 still breaks when pickup pool is full", c.damage_cache(3, 100.0), true)
	_check("cache 3 marked dead despite full pickup pool", c.cache_alive[3], 0)

func pickups_lifecycle_caps_and_collection() -> void:
	var c := ArenaCaches.new()
	_check("spawn_pickup rejects invalid kind -1", c.spawn_pickup(Vector2.ZERO, -1), -1)
	_check("spawn_pickup rejects invalid kind 4", c.spawn_pickup(Vector2.ZERO, 4), -1)
	_check("spawn_pickup rejects NaN pos", c.spawn_pickup(Vector2(NAN, 0.0), 0), -1)

	# Fill to MAX_PICKUPS.
	var last_slot := -1
	for i in ArenaCaches.MAX_PICKUPS:
		last_slot = c.spawn_pickup(Vector2(i * 100.0, 0.0), i % 4)
	_check("last spawned pickup slot is MAX_PICKUPS - 1", last_slot, ArenaCaches.MAX_PICKUPS - 1)
	_check("pickup_count equals MAX_PICKUPS", c.pickup_count, ArenaCaches.MAX_PICKUPS)
	_check("spawn_pickup returns -1 when full", c.spawn_pickup(Vector2.ZERO, 0), -1)

	# Step pickups: non-positive/NaN dt ignored; normal dt decrements.
	c.step_pickups(0.0)
	c.step_pickups(-5.0)
	c.step_pickups(NAN)
	_check("invalid dt does not age pickups", c.pickup_life[0], ArenaCaches.PICKUP_LIFE)
	c.step_pickups(10.0)
	_check("step_pickups ages life by 10s", c.pickup_life[0], ArenaCaches.PICKUP_LIFE - 10.0)

	# Expire slot 2 early, then reuse dead slot.
	c.pickup_life[2] = 0.5
	c.step_pickups(1.0)
	_check("expired pickup marked dead", c.pickup_alive[2], 0)
	_check("expired pickup life clamped to 0.0", c.pickup_life[2], 0.0)
	_check("other pickup still alive", c.pickup_alive[0], 1)
	var reused := c.spawn_pickup(Vector2(10.0, 0.0), ArenaCaches.DropKind.EMP)
	_check("spawn_pickup reuses dead slot 2", reused, 2)
	_check("reused slot gets full PICKUP_LIFE", c.pickup_life[2], ArenaCaches.PICKUP_LIFE)

	# Collection radius floor (PICKUP_RADIUS = 28.0) and index ordering.
	c.reset()
	c.spawn_pickup(Vector2(0.0, 0.0), ArenaCaches.DropKind.SALVAGE)     # slot 0, dist 0
	c.spawn_pickup(Vector2(28.0, 0.0), ArenaCaches.DropKind.REPAIR)     # slot 1, dist 28 (boundary)
	c.spawn_pickup(Vector2(28.5, 0.0), ArenaCaches.DropKind.MAGNET)     # slot 2, dist 28.5 (outside 28)
	c.spawn_pickup(Vector2(60.0, 0.0), ArenaCaches.DropKind.EMP)        # slot 3, dist 60
	var got_small := c.collect_near(Vector2.ZERO, 5.0)
	_check("collect_near floors radius at PICKUP_RADIUS and preserves slot order",
		got_small, PackedInt32Array([ArenaCaches.DropKind.SALVAGE, ArenaCaches.DropKind.REPAIR]))
	_check("collected slot 0 marked dead", c.pickup_alive[0], 0)
	_check("collected slot 1 marked dead", c.pickup_alive[1], 0)
	_check("out-of-range slot 2 stays alive", c.pickup_alive[2], 1)
	_check("second collect_near at same spot returns empty",
		c.collect_near(Vector2.ZERO, 5.0), PackedInt32Array())
	var got_wide := c.collect_near(Vector2.ZERO, 60.0)
	_check("larger pickup_radius collects remaining slots in order",
		got_wide, PackedInt32Array([ArenaCaches.DropKind.MAGNET, ArenaCaches.DropKind.EMP]))
	# Slot reuse after collection preserves high-water mark.
	_check("high-water pickup_count remains 4", c.pickup_count, 4)
	_check("next spawn reuses slot 0", c.spawn_pickup(Vector2(5, 5), ArenaCaches.DropKind.REPAIR), 0)
	_check("pickup_count still 4 after reuse", c.pickup_count, 4)

func chests_lifecycle_and_collection() -> void:
	var c := ArenaCaches.new()
	_check("spawn_chest rejects NaN pos", c.spawn_chest(Vector2(0.0, INF), 1), -1)
	var s0 := c.spawn_chest(Vector2(0.0, 0.0), 0)
	_check("spawn_chest slot 0", s0, 0)
	_check("spawn_chest floors subnet <= 0 to 1", c.chest_subnet[0], 1)

	for i in range(1, ArenaCaches.MAX_CHESTS):
		c.spawn_chest(Vector2(i * 100.0, 0.0), i + 1)
	_check("chest_count reaches MAX_CHESTS", c.chest_count, ArenaCaches.MAX_CHESTS)
	_check("spawn_chest returns -1 when full", c.spawn_chest(Vector2.ZERO, 3), -1)

	# Out of range returns 0.
	_check("collect_chest_near outside CHEST_RADIUS returns 0",
		c.collect_chest_near(Vector2(33.0, 0.0)), 0)
	# Exact boundary collects slot 0.
	_check("collect_chest_near at CHEST_RADIUS collects slot 0",
		c.collect_chest_near(Vector2(ArenaCaches.CHEST_RADIUS, 0.0)), 1)
	_check("slot 0 marked dead", c.chest_alive[0], 0)
	_check("repeating collect_chest_near returns 0",
		c.collect_chest_near(Vector2.ZERO), 0)
	# Reuse slot 0 at same spot as slot 1 (100, 0) to verify first-match-only collection.
	_check("spawn_chest reuses dead slot 0", c.spawn_chest(Vector2(100.0, 0.0), 5), 0)
	_check("overlapping chests: first collect returns slot 0 tier (5)",
		c.collect_chest_near(Vector2(100.0, 0.0)), 5)
	_check("overlapping chests: slot 1 still alive", c.chest_alive[1], 1)
	_check("overlapping chests: second collect returns slot 1 tier (2)",
		c.collect_chest_near(Vector2(100.0, 0.0)), 2)
	_check("overlapping chests: third collect returns 0",
		c.collect_chest_near(Vector2(100.0, 0.0)), 0)

func _rejects(live: ArenaCaches, snap_before: Dictionary, label: String, bad: Dictionary) -> void:
	_check("validate_state rejects %s" % label, ArenaCaches.validate_state(bad), false)
	_check("from_dict rejects %s" % label, live.from_dict(bad), false)
	_check("from_dict leaves live untouched on %s" % label, live.to_dict(), snap_before)

func serialization_and_hostile_validation() -> void:
	var src := ArenaCaches.new()
	src.populate(6, 90.0, _grid_placer, _rng(4242))
	src.damage_cache(0, 30.0)
	src.damage_cache(1, 90.0)
	src.step_pickups(12.5)
	src.spawn_chest(Vector2(-120.0, 80.0), 3)
	src.spawn_chest(Vector2(200.0, -50.0), 4)
	src.collect_chest_near(Vector2(-120.0, 80.0))

	var d := src.to_dict()
	var wire: Dictionary = bytes_to_var(var_to_bytes(d))
	_check("valid serialized dict passes validate_state", ArenaCaches.validate_state(wire), true)

	var dst := ArenaCaches.new()
	_check("from_dict accepts valid wire dict", dst.from_dict(wire), true)
	_check("round-trip dictionary matches exactly", dst.to_dict(), d)

	# Mutating exported dict does not alias src or dst.
	(d["cache_hp"] as PackedFloat32Array)[0] = 0.0
	(wire["cache_hp"] as PackedFloat32Array)[0] = 0.0
	_check("to_dict returns isolated copy", src.cache_hp[0], 60.0)
	_check("from_dict stores isolated copy", dst.cache_hp[0], 60.0)

	# Hostile payload rejections (must fail validate_state & from_dict without mutating dst).
	var good := dst.to_dict()
	_rejects(dst, good, "empty dict", {})

	var missing := good.duplicate(true)
	missing.erase("chest_subnet")
	_rejects(dst, good, "missing key", missing)

	var bad_type := good.duplicate(true)
	bad_type["cache_count"] = "6"
	_rejects(dst, good, "string cache_count", bad_type)

	var neg_count := good.duplicate(true)
	neg_count["pickup_count"] = -1
	_rejects(dst, good, "negative pickup_count", neg_count)

	var over_count := good.duplicate(true)
	over_count["chest_count"] = ArenaCaches.MAX_CHESTS + 1
	_rejects(dst, good, "over-cap chest_count", over_count)

	var wrong_arr := good.duplicate(true)
	wrong_arr["cache_pos"] = [Vector2.ZERO]
	_rejects(dst, good, "Array instead of PackedVector2Array", wrong_arr)

	var short_arr := good.duplicate(true)
	var sp := (short_arr["pickup_life"] as PackedFloat32Array).duplicate()
	sp.resize(ArenaCaches.MAX_PICKUPS - 1)
	short_arr["pickup_life"] = sp
	_rejects(dst, good, "short pickup_life array", short_arr)

	var nan_pos := good.duplicate(true)
	var np := (nan_pos["cache_pos"] as PackedVector2Array).duplicate()
	np[0] = Vector2(NAN, 10.0)
	nan_pos["cache_pos"] = np
	_rejects(dst, good, "NaN cache_pos", nan_pos)

	var inf_pos := good.duplicate(true)
	var ip := (inf_pos["chest_pos"] as PackedVector2Array).duplicate()
	ip[0] = Vector2(0.0, INF)
	inf_pos["chest_pos"] = ip
	_rejects(dst, good, "INF chest_pos", inf_pos)

	var hp_over_max := good.duplicate(true)
	var chp := (hp_over_max["cache_hp"] as PackedFloat32Array).duplicate()
	chp[0] = 91.0
	hp_over_max["cache_hp"] = chp
	_rejects(dst, good, "cache_hp > cache_max_hp", hp_over_max)

	var neg_hp := good.duplicate(true)
	var nhp := (neg_hp["cache_hp"] as PackedFloat32Array).duplicate()
	nhp[0] = -1.0
	neg_hp["cache_hp"] = nhp
	_rejects(dst, good, "negative cache_hp", neg_hp)

	var bad_drop := good.duplicate(true)
	var bd := (bad_drop["cache_drop"] as PackedByteArray).duplicate()
	bd[0] = 4
	bad_drop["cache_drop"] = bd
	_rejects(dst, good, "out-of-range cache_drop", bad_drop)

	var bad_kind := good.duplicate(true)
	var bk := (bad_kind["pickup_kind"] as PackedByteArray).duplicate()
	bk[0] = 99
	bad_kind["pickup_kind"] = bk
	_rejects(dst, good, "out-of-range pickup_kind", bad_kind)

	var over_life := good.duplicate(true)
	var ol := (over_life["pickup_life"] as PackedFloat32Array).duplicate()
	ol[0] = ArenaCaches.PICKUP_LIFE + 0.5
	over_life["pickup_life"] = ol
	_rejects(dst, good, "pickup_life > PICKUP_LIFE", over_life)

	var neg_life := good.duplicate(true)
	var nl := (neg_life["pickup_life"] as PackedFloat32Array).duplicate()
	nl[0] = -0.1
	neg_life["pickup_life"] = nl
	_rejects(dst, good, "negative pickup_life", neg_life)

	var neg_sub := good.duplicate(true)
	var ns := (neg_sub["chest_subnet"] as PackedInt32Array).duplicate()
	ns[0] = -1
	neg_sub["chest_subnet"] = ns
	_rejects(dst, good, "negative chest_subnet", neg_sub)

	var bad_alive := good.duplicate(true)
	var ba := (bad_alive["cache_alive"] as PackedByteArray).duplicate()
	ba[0] = 2
	bad_alive["cache_alive"] = ba
	_rejects(dst, good, "cache_alive == 2", bad_alive)

	var past_count := good.duplicate(true)
	var pc := (past_count["chest_alive"] as PackedByteArray).duplicate()
	pc[ArenaCaches.MAX_CHESTS - 1] = 1
	past_count["chest_alive"] = pc
	_rejects(dst, good, "chest_alive == 1 past chest_count", past_count)

	var nan_hp := good.duplicate(true)
	var nnhp := (nan_hp["cache_hp"] as PackedFloat32Array).duplicate()
	nnhp[0] = NAN
	nan_hp["cache_hp"] = nnhp
	_rejects(dst, good, "NaN cache_hp", nan_hp)

	var inf_mhp := good.duplicate(true)
	var imhp := (inf_mhp["cache_max_hp"] as PackedFloat32Array).duplicate()
	imhp[0] = INF
	inf_mhp["cache_max_hp"] = imhp
	_rejects(dst, good, "INF cache_max_hp", inf_mhp)

	var nan_life := good.duplicate(true)
	var nnl := (nan_life["pickup_life"] as PackedFloat32Array).duplicate()
	nnl[0] = NAN
	nan_life["pickup_life"] = nnl
	_rejects(dst, good, "NaN pickup_life", nan_life)

	var inf_ppos := good.duplicate(true)
	var ipp := (inf_ppos["pickup_pos"] as PackedVector2Array).duplicate()
	ipp[0] = Vector2(-INF, 0.0)
	inf_ppos["pickup_pos"] = ipp
	_rejects(dst, good, "-INF pickup_pos", inf_ppos)

	var bad_palive := good.duplicate(true)
	var bpa := (bad_palive["pickup_alive"] as PackedByteArray).duplicate()
	bpa[0] = 2
	bad_palive["pickup_alive"] = bpa
	_rejects(dst, good, "pickup_alive == 2", bad_palive)

	var bad_chalive := good.duplicate(true)
	var bca := (bad_chalive["chest_alive"] as PackedByteArray).duplicate()
	bca[0] = 2
	bad_chalive["chest_alive"] = bca
	_rejects(dst, good, "chest_alive == 2", bad_chalive)

	var cache_past := good.duplicate(true)
	var cpa := (cache_past["cache_alive"] as PackedByteArray).duplicate()
	cpa[ArenaCaches.MAX_CACHES - 1] = 1
	cache_past["cache_alive"] = cpa
	_rejects(dst, good, "cache_alive == 1 past cache_count", cache_past)

	# Instance call to validate_state also works cleanly.
	_check("instance validate_state accepts valid dict", dst.validate_state(good), true)
	_check("instance validate_state rejects empty dict", dst.validate_state({}), false)
