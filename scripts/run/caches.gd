class_name ArenaCaches extends RefCounted

## Pure per-subnet destructible data caches, ground pickups, and miniboss/courier
## loot chests.
##
## PURE: no scene tree, no globals, no engine singletons beyond RefCounted /
## RandomNumberGenerator, and no libm transcendentals. Every top-level `var` is
## a fixed-size flat primitive array or integer count so STATE_FIELDS /
## test_manifest can carry and hash it directly without custom codecs.

enum DropKind { REPAIR, MAGNET, EMP, SALVAGE }

const MAX_CACHES := 12
const MAX_PICKUPS := 24
const MAX_CHESTS := 8

const CACHE_RADIUS := 18.0
const PICKUP_RADIUS := 28.0
const PICKUP_LIFE := 45.0
const CHEST_RADIUS := 32.0

var cache_pos: PackedVector2Array
var cache_hp: PackedFloat32Array
var cache_max_hp: PackedFloat32Array
var cache_alive: PackedByteArray
var cache_drop: PackedByteArray
var cache_count: int = 0

var pickup_pos: PackedVector2Array
var pickup_kind: PackedByteArray
var pickup_life: PackedFloat32Array
var pickup_alive: PackedByteArray
var pickup_count: int = 0

var chest_pos: PackedVector2Array
var chest_subnet: PackedInt32Array
var chest_alive: PackedByteArray
var chest_count: int = 0

func _init() -> void:
	reset()

func reset() -> void:
	cache_pos = PackedVector2Array()
	cache_pos.resize(MAX_CACHES)
	cache_hp = PackedFloat32Array()
	cache_hp.resize(MAX_CACHES)
	cache_max_hp = PackedFloat32Array()
	cache_max_hp.resize(MAX_CACHES)
	cache_alive = PackedByteArray()
	cache_alive.resize(MAX_CACHES)
	cache_drop = PackedByteArray()
	cache_drop.resize(MAX_CACHES)
	cache_count = 0

	pickup_pos = PackedVector2Array()
	pickup_pos.resize(MAX_PICKUPS)
	pickup_kind = PackedByteArray()
	pickup_kind.resize(MAX_PICKUPS)
	pickup_life = PackedFloat32Array()
	pickup_life.resize(MAX_PICKUPS)
	pickup_alive = PackedByteArray()
	pickup_alive.resize(MAX_PICKUPS)
	pickup_count = 0

	chest_pos = PackedVector2Array()
	chest_pos.resize(MAX_CHESTS)
	chest_subnet = PackedInt32Array()
	chest_subnet.resize(MAX_CHESTS)
	chest_alive = PackedByteArray()
	chest_alive.resize(MAX_CHESTS)
	chest_count = 0

## Populate up to MAX_CACHES destructible caches using `placer.call(rng) -> Vector2`.
## Drop weights: 30% REPAIR, 25% MAGNET, 25% EMP, 20% SALVAGE.
func populate(count: int, base_hp: float, placer: Callable,
		rng: RandomNumberGenerator) -> void:
	for i in MAX_CACHES:
		cache_pos[i] = Vector2.ZERO
		cache_hp[i] = 0.0
		cache_max_hp[i] = 0.0
		cache_alive[i] = 0
		cache_drop[i] = DropKind.REPAIR
	cache_count = 0
	if rng == null or not placer.is_valid():
		return
	var n := clampi(count, 0, MAX_CACHES)
	var hp := base_hp if (is_finite(base_hp) and base_hp > 0.0) else 1.0
	for i in n:
		var p: Vector2 = placer.call(rng)
		cache_pos[i] = p if p.is_finite() else Vector2.ZERO
		cache_hp[i] = hp
		cache_max_hp[i] = hp
		cache_alive[i] = 1
		var u := rng.randf()
		if u < 0.30:
			cache_drop[i] = DropKind.REPAIR
		elif u < 0.55:
			cache_drop[i] = DropKind.MAGNET
		elif u < 0.80:
			cache_drop[i] = DropKind.EMP
		else:
			cache_drop[i] = DropKind.SALVAGE
	cache_count = n

## Apply `amount` damage to cache `index`. Returns true when the cache breaks
## on this call (marking it dead and spawning its drop pickup).
func damage_cache(index: int, amount: float) -> bool:
	if index < 0 or index >= cache_count or index >= MAX_CACHES:
		return false
	if cache_alive[index] == 0:
		return false
	if not is_finite(amount) or amount <= 0.0:
		return false
	cache_hp[index] -= amount
	if cache_hp[index] <= 0.0:
		cache_hp[index] = 0.0
		cache_alive[index] = 0
		spawn_pickup(cache_pos[index], int(cache_drop[index]))
		return true
	return false

## Damage all live caches within `radius + CACHE_RADIUS` of `center`, returning
## the indices that broke on this call in ascending slot order.
func damage_in_radius(center: Vector2, radius: float, amount: float) -> PackedInt32Array:
	var broken := PackedInt32Array()
	if not center.is_finite() or not is_finite(radius) or not is_finite(amount) or amount <= 0.0:
		return broken
	var reach := radius + CACHE_RADIUS
	if reach < 0.0:
		return broken
	var reach_sq := reach * reach
	var n := mini(cache_count, MAX_CACHES)
	for i in n:
		if cache_alive[i] == 0:
			continue
		if center.distance_squared_to(cache_pos[i]) <= reach_sq:
			if damage_cache(i, amount):
				broken.append(i)
	return broken

## Spawn a ground pickup in the first dead slot (< MAX_PICKUPS), updating the
## `pickup_count` high-water mark. Returns the slot index or -1 if full/invalid.
func spawn_pickup(pos: Vector2, kind: int) -> int:
	if not pos.is_finite() or kind < 0 or kind >= DropKind.size():
		return -1
	for i in MAX_PICKUPS:
		if pickup_alive[i] == 0:
			pickup_pos[i] = pos
			pickup_kind[i] = kind
			pickup_life[i] = PICKUP_LIFE
			pickup_alive[i] = 1
			if i + 1 > pickup_count:
				pickup_count = i + 1
			return i
	return -1

## Age all live pickups by `dt` seconds and expire any whose life reaches <= 0.
func step_pickups(dt: float) -> void:
	if not is_finite(dt) or dt <= 0.0:
		return
	var n := mini(pickup_count, MAX_PICKUPS)
	for i in n:
		if pickup_alive[i] == 0:
			continue
		pickup_life[i] -= dt
		if pickup_life[i] <= 0.0:
			pickup_life[i] = 0.0
			pickup_alive[i] = 0

## Collect all live pickups within `maxf(pickup_radius, PICKUP_RADIUS)` of
## `player_pos`, marking them dead and returning their DropKind values in slot order.
func collect_near(player_pos: Vector2, pickup_radius: float) -> PackedInt32Array:
	var collected := PackedInt32Array()
	if not player_pos.is_finite():
		return collected
	var reach := PICKUP_RADIUS if not is_finite(pickup_radius) else maxf(pickup_radius, PICKUP_RADIUS)
	var reach_sq := reach * reach
	var n := mini(pickup_count, MAX_PICKUPS)
	for i in n:
		if pickup_alive[i] == 0:
			continue
		if player_pos.distance_squared_to(pickup_pos[i]) <= reach_sq:
			pickup_alive[i] = 0
			pickup_life[i] = 0.0
			collected.append(int(pickup_kind[i]))
	return collected

## Spawn a loot chest in the first dead slot (< MAX_CHESTS), updating the
## `chest_count` high-water mark. Returns the slot index or -1 if full/invalid.
func spawn_chest(pos: Vector2, subnet: int) -> int:
	if not pos.is_finite():
		return -1
	for i in MAX_CHESTS:
		if chest_alive[i] == 0:
			chest_pos[i] = pos
			chest_subnet[i] = maxi(1, subnet)
			chest_alive[i] = 1
			if i + 1 > chest_count:
				chest_count = i + 1
			return i
	return -1

## Collect the first live chest within CHEST_RADIUS of `player_pos`, marking it
## dead and returning its subnet tier (or 0 if none is within range).
func collect_chest_near(player_pos: Vector2) -> int:
	if not player_pos.is_finite():
		return 0
	var reach_sq := CHEST_RADIUS * CHEST_RADIUS
	var n := mini(chest_count, MAX_CHESTS)
	for i in n:
		if chest_alive[i] == 0:
			continue
		if player_pos.distance_squared_to(chest_pos[i]) <= reach_sq:
			var tier := chest_subnet[i]
			chest_alive[i] = 0
			return tier
	return 0

## Hostile-safe pre-write validation of a serialized ArenaCaches dictionary.
## Checks exact types, fixed array capacities, finite coordinates/floats, count
## bounds, DropKind enum bounds, HP/life invariants, subnet >= 0, and alive flags.
static func validate_state(raw: Dictionary) -> bool:
	var c_count = raw.get("cache_count", null)
	if typeof(c_count) != TYPE_INT or c_count < 0 or c_count > MAX_CACHES:
		return false
	var p_count = raw.get("pickup_count", null)
	if typeof(p_count) != TYPE_INT or p_count < 0 or p_count > MAX_PICKUPS:
		return false
	var ch_count = raw.get("chest_count", null)
	if typeof(ch_count) != TYPE_INT or ch_count < 0 or ch_count > MAX_CHESTS:
		return false

	var c_pos = raw.get("cache_pos", null)
	var c_hp = raw.get("cache_hp", null)
	var c_max = raw.get("cache_max_hp", null)
	var c_alive = raw.get("cache_alive", null)
	var c_drop = raw.get("cache_drop", null)
	if typeof(c_pos) != TYPE_PACKED_VECTOR2_ARRAY \
			or typeof(c_hp) != TYPE_PACKED_FLOAT32_ARRAY \
			or typeof(c_max) != TYPE_PACKED_FLOAT32_ARRAY \
			or typeof(c_alive) != TYPE_PACKED_BYTE_ARRAY \
			or typeof(c_drop) != TYPE_PACKED_BYTE_ARRAY:
		return false
	if (c_pos as PackedVector2Array).size() != MAX_CACHES \
			or (c_hp as PackedFloat32Array).size() != MAX_CACHES \
			or (c_max as PackedFloat32Array).size() != MAX_CACHES \
			or (c_alive as PackedByteArray).size() != MAX_CACHES \
			or (c_drop as PackedByteArray).size() != MAX_CACHES:
		return false
	for i in MAX_CACHES:
		if not (c_pos as PackedVector2Array)[i].is_finite():
			return false
		var hp: float = (c_hp as PackedFloat32Array)[i]
		var mhp: float = (c_max as PackedFloat32Array)[i]
		if not is_finite(hp) or not is_finite(mhp) or hp < 0.0 or mhp < 0.0 or hp > mhp:
			return false
		var alive: int = (c_alive as PackedByteArray)[i]
		if alive != 0 and alive != 1:
			return false
		if i >= int(c_count) and alive != 0:
			return false
		var drop: int = (c_drop as PackedByteArray)[i]
		if drop < 0 or drop >= DropKind.size():
			return false

	var p_pos = raw.get("pickup_pos", null)
	var p_kind = raw.get("pickup_kind", null)
	var p_life = raw.get("pickup_life", null)
	var p_alive = raw.get("pickup_alive", null)
	if typeof(p_pos) != TYPE_PACKED_VECTOR2_ARRAY \
			or typeof(p_kind) != TYPE_PACKED_BYTE_ARRAY \
			or typeof(p_life) != TYPE_PACKED_FLOAT32_ARRAY \
			or typeof(p_alive) != TYPE_PACKED_BYTE_ARRAY:
		return false
	if (p_pos as PackedVector2Array).size() != MAX_PICKUPS \
			or (p_kind as PackedByteArray).size() != MAX_PICKUPS \
			or (p_life as PackedFloat32Array).size() != MAX_PICKUPS \
			or (p_alive as PackedByteArray).size() != MAX_PICKUPS:
		return false
	for i in MAX_PICKUPS:
		if not (p_pos as PackedVector2Array)[i].is_finite():
			return false
		var kind: int = (p_kind as PackedByteArray)[i]
		if kind < 0 or kind >= DropKind.size():
			return false
		var life: float = (p_life as PackedFloat32Array)[i]
		if not is_finite(life) or life < 0.0 or life > PICKUP_LIFE:
			return false
		var alive: int = (p_alive as PackedByteArray)[i]
		if alive != 0 and alive != 1:
			return false
		if i >= int(p_count) and alive != 0:
			return false

	var ch_pos = raw.get("chest_pos", null)
	var ch_sub = raw.get("chest_subnet", null)
	var ch_alive = raw.get("chest_alive", null)
	if typeof(ch_pos) != TYPE_PACKED_VECTOR2_ARRAY \
			or typeof(ch_sub) != TYPE_PACKED_INT32_ARRAY \
			or typeof(ch_alive) != TYPE_PACKED_BYTE_ARRAY:
		return false
	if (ch_pos as PackedVector2Array).size() != MAX_CHESTS \
			or (ch_sub as PackedInt32Array).size() != MAX_CHESTS \
			or (ch_alive as PackedByteArray).size() != MAX_CHESTS:
		return false
	for i in MAX_CHESTS:
		if not (ch_pos as PackedVector2Array)[i].is_finite():
			return false
		if (ch_sub as PackedInt32Array)[i] < 0:
			return false
		var alive: int = (ch_alive as PackedByteArray)[i]
		if alive != 0 and alive != 1:
			return false
		if i >= int(ch_count) and alive != 0:
			return false

	return true

## Snapshot all state as isolated primitive copies.
func to_dict() -> Dictionary:
	return {
		"cache_pos": cache_pos.duplicate(),
		"cache_hp": cache_hp.duplicate(),
		"cache_max_hp": cache_max_hp.duplicate(),
		"cache_alive": cache_alive.duplicate(),
		"cache_drop": cache_drop.duplicate(),
		"cache_count": cache_count,
		"pickup_pos": pickup_pos.duplicate(),
		"pickup_kind": pickup_kind.duplicate(),
		"pickup_life": pickup_life.duplicate(),
		"pickup_alive": pickup_alive.duplicate(),
		"pickup_count": pickup_count,
		"chest_pos": chest_pos.duplicate(),
		"chest_subnet": chest_subnet.duplicate(),
		"chest_alive": chest_alive.duplicate(),
		"chest_count": chest_count,
	}

## Transactionally restore from a serialized dictionary. Returns false and leaves
## this instance untouched on any validation failure.
func from_dict(raw: Dictionary) -> bool:
	if not validate_state(raw):
		return false
	cache_pos = (raw["cache_pos"] as PackedVector2Array).duplicate()
	cache_hp = (raw["cache_hp"] as PackedFloat32Array).duplicate()
	cache_max_hp = (raw["cache_max_hp"] as PackedFloat32Array).duplicate()
	cache_alive = (raw["cache_alive"] as PackedByteArray).duplicate()
	cache_drop = (raw["cache_drop"] as PackedByteArray).duplicate()
	cache_count = int(raw["cache_count"])
	pickup_pos = (raw["pickup_pos"] as PackedVector2Array).duplicate()
	pickup_kind = (raw["pickup_kind"] as PackedByteArray).duplicate()
	pickup_life = (raw["pickup_life"] as PackedFloat32Array).duplicate()
	pickup_alive = (raw["pickup_alive"] as PackedByteArray).duplicate()
	pickup_count = int(raw["pickup_count"])
	chest_pos = (raw["chest_pos"] as PackedVector2Array).duplicate()
	chest_subnet = (raw["chest_subnet"] as PackedInt32Array).duplicate()
	chest_alive = (raw["chest_alive"] as PackedByteArray).duplicate()
	chest_count = int(raw["chest_count"])
	return true
