extends SceneTree

## The session descriptor and its derivations, the way lockstep needs them: a
## descriptor validates to the same bytes on every peer regardless of roster
## order, and each player's starting build is a pure, peer-independent function
## of their counters. If two peers disagreed on either, the run would desync on
## frame one.

var failures := 0
var finished := {}

const CASES := ["descriptor_is_peer_independent", "derivation_follows_counters",
	"validation_rejects_the_hostile", "counters_are_sanitised",
	"solo_descriptor_is_offline", "program_table_registries_and_sheet",
	"descriptor_turbo_security_and_session_rules",
	"spawn_director_events_turbo_and_courier"]

func _initialize() -> void:
	print("ROOTKIT — session descriptor derivation\n")
	SaveGame.use_fresh_state()
	descriptor_is_peer_independent()
	derivation_follows_counters()
	validation_rejects_the_hostile()
	counters_are_sanitised()
	solo_descriptor_is_offline()
	program_table_registries_and_sheet()
	descriptor_turbo_security_and_session_rules()
	spawn_director_events_turbo_and_courier()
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

func _check_true(label: String, got: bool) -> void:
	_check(label, got, true)

func _profile(slot: int, name: String, buffs: Dictionary, kills: int,
		flips: int) -> Dictionary:
	return {"slot": slot, "name": name,
		"counters": {"buffs": buffs, "kills": kills, "flips": flips}}

## The two builds this suite exchanges: a damage-heavy veteran and a fresh
## corruption player, with different buffs, kills, and flips.
func _row_a() -> Dictionary:
	return _profile(0, "veteran", {"cpu_cycles": 4, "memory": 3, "bus_speed": 2},
		500, 20)

func _row_b() -> Dictionary:
	return _profile(1, "rookie", {"cooling": 2, "addressing": 5}, 60, 55)

func _raw(roster: Array) -> Dictionary:
	return {"protocol": SessionRules.PROTOCOL, "session_id": 7, "seed": 20260830,
		"delay": SessionRules.DEFAULT_DELAY,
		"choice_timeout": SessionRules.CHOICE_TIMEOUT_TICKS, "roster": roster}

## Two peers receive the roster in opposite orders and still validate to byte-
## identical descriptors — the ordering the wire happened to use cannot change a
## single byte, or the seed and every build would diverge.
func descriptor_is_peer_independent() -> void:
	var host := NetworkSession.validate_descriptor(_raw([_row_a(), _row_b()]))
	var client := NetworkSession.validate_descriptor(_raw([_row_b(), _row_a()]))
	_check_true("both descriptors validate", not host.is_empty()
		and not client.is_empty())
	_check("descriptors are byte-identical regardless of roster order",
		host == client, true)
	_check("the roster is in stable slot order",
		host["roster"][0]["slot"] < host["roster"][1]["slot"], true)
	# The two peers, each bound to their own slot, hold the same descriptor.
	var s0 := NetworkSession.create(host, 0, NetworkSession.Role.HOST)
	var s1 := NetworkSession.create(client, 1, NetworkSession.Role.CLIENT)
	_check("peer zero sees the veteran at its slot",
		s0.profile(0)["name"], "veteran")
	_check("peer one sees the same veteran at slot zero",
		s1.profile(0)["name"], "veteran")
	finished["descriptor_is_peer_independent"] = true

## Every derived starting fact is a pure function of a slot's counters, so both
## peers compute the same sheet, multipliers, unlocks, and compiled build for a
## given slot — and the two slots, with different counters, differ.
func derivation_follows_counters() -> void:
	var desc := NetworkSession.validate_descriptor(_raw([_row_a(), _row_b()]))
	var c0: Dictionary = desc["roster"][0]["counters"]
	var c1: Dictionary = desc["roster"][1]["counters"]

	_check("slot zero sheet derives identically twice",
		SaveGame.player_sheet_from(c0) == SaveGame.player_sheet_from(c0), true)
	_check("the two slots derive different sheets",
		SaveGame.player_sheet_from(c0) == SaveGame.player_sheet_from(c1), false)
	_check("slot zero multipliers are deterministic",
		SaveGame.multipliers_from(c0) == SaveGame.multipliers_from(c0), true)

	# The veteran's 500 kills / 20 flips unlock a different module set than the
	# rookie's 60 / 55, and both derive by id so the comparison is order-safe.
	var u0 := _unlock_ids(SaveGame.unlocked_modules_from(c0))
	var u1 := _unlock_ids(SaveGame.unlocked_modules_from(c1))
	_check("unlock ids derive identically twice",
		u0 == _unlock_ids(SaveGame.unlocked_modules_from(c0)), true)
	_check("the two slots unlock different modules", u0 == u1, false)

	_check_true("compiled starting builds match for slot zero",
		_loadouts_equal(_compile_start(c0), _compile_start(c0)))
	_check_true("compiled starting builds match for slot one",
		_loadouts_equal(_compile_start(c1), _compile_start(c1)))
	_check("the two slots compile to different builds",
		_loadouts_equal(_compile_start(c0), _compile_start(c1)), false)
	finished["derivation_follows_counters"] = true

func _unlock_ids(mods: Array) -> Array:
	var ids := []
	for m in mods:
		ids.append(String(m.id))
	ids.sort()
	return ids

func _compile_start(counters: Dictionary) -> Array:
	var table := ModuleTable.by_id()
	var lo := Loadout.new()
	lo.start(table[&"packet"])
	lo.mult = PlayerStats.mults(SaveGame.multipliers_from(counters))
	return lo.compile_all()

func _loadouts_equal(a: Array, b: Array) -> bool:
	if a.size() != b.size():
		return false
	for i in a.size():
		if not a[i].equals(b[i]):
			return false
	return true

## Everything a hostile peer could send is refused, not clamped: a descriptor
## that differs by one byte between peers desyncs the whole run, so the safe
## outcome for malformed input is an empty descriptor.
func validation_rejects_the_hostile() -> void:
	_check("a non-dictionary is rejected",
		NetworkSession.validate_descriptor("nope").is_empty(), true)
	var bad_proto := _raw([_row_a()]); bad_proto["protocol"] = 99
	_check("a wrong protocol is rejected",
		NetworkSession.validate_descriptor(bad_proto).is_empty(), true)
	var bad_seed := _raw([_row_a()]); bad_seed["seed"] = INF
	_check("a non-finite seed is rejected",
		NetworkSession.validate_descriptor(bad_seed).is_empty(), true)
	var dup := _raw([_row_a(), _profile(0, "clash", {}, 0, 0)])
	_check("duplicate slots are rejected",
		NetworkSession.validate_descriptor(dup).is_empty(), true)
	var over := _raw([_profile(0, "", {}, 0, 0), _profile(1, "", {}, 0, 0),
		_profile(2, "", {}, 0, 0), _profile(3, "", {}, 0, 0),
		_profile(0, "fifth", {}, 0, 0)])
	over["roster"] = over["roster"]  # five rows, one over the cap
	_check("a roster over the player cap is rejected",
		NetworkSession.validate_descriptor(over).is_empty(), true)
	var long_name := _raw([_profile(0, "x".repeat(SessionRules.NAME_MAX + 1),
		{}, 0, 0)])
	_check("an overlong name is rejected",
		NetworkSession.validate_descriptor(long_name).is_empty(), true)
	var bad_slot := _raw([_profile(9, "oob", {}, 0, 0)])
	_check("an out-of-range slot is rejected",
		NetworkSession.validate_descriptor(bad_slot).is_empty(), true)

	# An unknown top-level field does not fail the handshake, but must not enter
	# the canonical descriptor — otherwise one peer's junk would break the byte
	# comparison against a peer that never sent it.
	var junky := _raw([_row_a()]); junky["evil"] = 123
	var cleaned := NetworkSession.validate_descriptor(junky)
	_check_true("an unknown field does not reject", not cleaned.is_empty())
	_check("the unknown field is dropped", cleaned.has("evil"), false)
	finished["validation_rejects_the_hostile"] = true

## Received counters are sanitised the way the save file is: unknown buff names
## dropped, ranks and totals clamped, non-finite refused.
func counters_are_sanitised() -> void:
	var raw := {"buffs": {"cpu_cycles": 999, "not_a_buff": 5}, "kills": -40,
		"flips": 3, "extra": "junk"}
	var c := SaveGame.sanitise_session_counters(raw)
	_check("an over-cap buff clamps to the max",
		c["buffs"]["cpu_cycles"], SaveGame.BUFF_MAX)
	_check("an unknown buff name is dropped",
		c["buffs"].has("not_a_buff"), false)
	_check("negative kills clamp to zero", c["kills"], 0)
	_check("a legal flip total survives", c["flips"], 3)
	_check("an unknown field is dropped", c.has("extra"), false)
	var nonsense := SaveGame.sanitise_session_counters("not even a dict")
	_check("non-dictionary counters become the empty baseline",
		int(nonsense["kills"]), 0)
	finished["counters_are_sanitised"] = true

## The offline descriptor is a valid one-slot session with no delay and no
## timeout — this peer's own record is always present, and no one else can stall
## an offer.
func solo_descriptor_is_offline() -> void:
	var desc := NetworkSession.validate_descriptor(
		NetworkSession.solo_descriptor(_profile(0, "me", {"memory": 2}, 10, 1),
			20260830))
	_check_true("the solo descriptor validates", not desc.is_empty())
	_check("it has exactly one roster row", desc["roster"].size(), 1)
	_check("solo runs at zero input delay", desc["delay"], 0)
	_check("solo offers never time out", desc["choice_timeout"], 0)
	finished["solo_descriptor_is_offline"] = true

## ProgramTable parallel registries stay aligned, helpers resolve every program
## and fall back safely, and apply_sheet applies Operator's +0.10 xp_gain.
func program_table_registries_and_sheet() -> void:
	var n := ProgramTable.IDS.size()
	_check("SKILL_NAMES matches IDS count", ProgramTable.SKILL_NAMES.size(), n)
	_check("SKILL_COOLDOWNS matches IDS count", ProgramTable.SKILL_COOLDOWNS.size(), n)
	_check("SKILL_DETAILS matches IDS count", ProgramTable.SKILL_DETAILS.size(), n)
	_check("PASSIVE_DETAILS matches IDS count", ProgramTable.PASSIVE_DETAILS.size(), n)
	_check("DETAILS matches IDS count", ProgramTable.DETAILS.size(), n)
	_check("operator skill name", ProgramTable.skill_name("operator"), "OVERCLOCK")
	_check("ghost skill name", ProgramTable.skill_name("ghost"), "PHASE BLINK")
	_check("bulwark skill name", ProgramTable.skill_name("bulwark"), "KINETIC SLAM")
	_check("virus skill name", ProgramTable.skill_name("virus"), "CORRUPT PULSE")
	_check("unknown skill name falls back to operator", ProgramTable.skill_name("bogus"), "OVERCLOCK")
	_check("operator cooldown", ProgramTable.skill_cooldown("operator"), 8.0)
	_check("ghost cooldown", ProgramTable.skill_cooldown("ghost"), 4.5)
	_check("bulwark cooldown", ProgramTable.skill_cooldown("bulwark"), 7.0)
	_check("virus cooldown", ProgramTable.skill_cooldown("virus"), 7.5)
	_check("unknown cooldown falls back to operator", ProgramTable.skill_cooldown("bogus"), 8.0)
	var op_sheet := PlayerStats.BASE.duplicate()
	ProgramTable.apply_sheet(op_sheet, "operator")
	_check_true("operator apply_sheet adds +0.10 xp_gain",
		absf(float(op_sheet[&"xp_gain"]) - (float(PlayerStats.BASE[&"xp_gain"]) + 0.10)) < 1e-5)
	var ghost_sheet := PlayerStats.BASE.duplicate()
	ProgramTable.apply_sheet(ghost_sheet, "ghost")
	_check_true("ghost apply_sheet leaves xp_gain at baseline",
		absf(float(ghost_sheet[&"xp_gain"]) - float(PlayerStats.BASE[&"xp_gain"])) < 1e-5)
	finished["program_table_registries_and_sheet"] = true

func descriptor_turbo_security_and_session_rules() -> void:
	# Omitted turbo and security_level default cleanly for backwards compat.
	var base := NetworkSession.validate_descriptor(_raw([_row_a()]))
	_check("omitted turbo defaults to false", base["turbo"], false)
	_check("omitted security_level defaults to 0", base["security_level"], 0)

	# Valid explicit values pass.
	var ok_raw := _raw([_row_a()])
	ok_raw["turbo"] = true
	ok_raw["security_level"] = SessionRules.MAX_SECURITY
	var ok := NetworkSession.validate_descriptor(ok_raw)
	_check("explicit turbo true validates", ok.get("turbo", false), true)
	_check("explicit max security_level validates",
		ok.get("security_level", -1), SessionRules.MAX_SECURITY)

	# Hostile turbo types are rejected.
	for bad_t in [1, "true", null, 1.0, []]:
		var r := _raw([_row_a()])
		r["turbo"] = bad_t
		_check("non-bool turbo %s is rejected" % str(bad_t),
			NetworkSession.validate_descriptor(r).is_empty(), true)

	# Hostile or out-of-range security_level values are rejected.
	for bad_s in [-1, SessionRules.MAX_SECURITY + 1, 1.5, "2", null, true, INF]:
		var r := _raw([_row_a()])
		r["security_level"] = bad_s
		_check("bad security_level %s is rejected" % str(bad_s),
			NetworkSession.validate_descriptor(r).is_empty(), true)

	# SessionRules Turbo & Security Level constants / pure helpers.
	_check("TURBO_SUBNET_SECONDS is 180", SessionRules.TURBO_SUBNET_SECONDS, 180.0)
	_check("TURBO_RATE_MULT is 1.35", SessionRules.TURBO_RATE_MULT, 1.35)
	_check("TURBO_XP_BONUS is 8", SessionRules.TURBO_XP_BONUS, 8)
	_check("TURBO_MINIBOSS_TIMES", SessionRules.TURBO_MINIBOSS_TIMES, [45.0, 90.0, 130.0, 160.0])
	_check("MAX_SECURITY is 5", SessionRules.MAX_SECURITY, 5)
	var hp_want := [1.0, 1.15, 1.15, 1.25, 1.25, 1.35]
	var rate_want := [1.0, 1.0, 1.15, 1.15, 1.20, 1.30]
	var spd_want := [1.0, 1.0, 1.06, 1.06, 1.10, 1.14]
	var boss_want := [1.0, 1.0, 1.0, 1.25, 1.25, 1.40]
	var dmg_want := [1.0, 1.0, 1.0, 1.0, 1.20, 1.30]
	var salv_want := [1.0, 1.20, 1.40, 1.60, 1.85, 2.25]
	for lvl in range(0, 6):
		_check("sec %d hp_mult" % lvl, SessionRules.security_hp_mult(lvl), hp_want[lvl])
		_check("sec %d rate_mult" % lvl, SessionRules.security_rate_mult(lvl), rate_want[lvl])
		_check("sec %d speed_mult" % lvl, SessionRules.security_speed_mult(lvl), spd_want[lvl])
		_check("sec %d boss_hp_mult" % lvl, SessionRules.security_boss_hp_mult(lvl), boss_want[lvl])
		_check("sec %d dmg_mult" % lvl, SessionRules.security_dmg_mult(lvl), dmg_want[lvl])
		_check("sec %d salvage_mult" % lvl, SessionRules.security_salvage_mult(lvl), salv_want[lvl])
	_check("sec 3 collapse_seconds is 75", SessionRules.security_collapse_seconds(3), 75.0)
	_check("sec 4 collapse_seconds is 60", SessionRules.security_collapse_seconds(4), 60.0)
	_check("sec 2 miniboss_advance is 0", SessionRules.security_miniboss_advance(2), 0.0)
	_check("sec 3 miniboss_advance is 10", SessionRules.security_miniboss_advance(3), 10.0)
	_check("sec 4 cache_count is 10", SessionRules.security_cache_count(4), 10)
	_check("sec 5 cache_count is 6", SessionRules.security_cache_count(5), 6)
	_check("out-of-range negative security clamps to 0",
		SessionRules.security_hp_mult(-5), 1.0)
	_check("out-of-range high security clamps to MAX_SECURITY",
		SessionRules.security_salvage_mult(99), 2.25)
	finished["descriptor_turbo_security_and_session_rules"] = true

func spawn_director_events_turbo_and_courier() -> void:
	# EnemyTable data_courier at row 15 without shifting bosses.
	var rows := EnemyTable.all()
	_check("data_courier is appended at row 15", EnemyTable.index_of(&"data_courier"), 15)
	var courier = rows[15]
	_check("data_courier behaviour is COURIER", courier.behaviour, EnemyTable.Behaviour.COURIER)
	_check("data_courier integrity is 45", courier.integrity, 45.0)
	_check("data_courier speed is 145", courier.speed, 145.0)
	_check("data_courier contact_damage is 0", courier.contact_damage, 0.0)
	_check("data_courier shard_value is 10", courier.shard_value, 10)
	_check("subnet 1 boss unchanged", rows[EnemyTable.boss_index(1)].id, &"sentinel_array")
	_check("subnet 2 boss unchanged", rows[EnemyTable.boss_index(2)].id, &"worm_exe_segment")
	_check("subnet 3 boss unchanged", rows[EnemyTable.boss_index(3)].id, &"root_cause")

	# Standard mode SpawnDirector.step_events
	var d := SpawnDirector.new()
	d.elapsed = 64.9
	_check("standard: no events before 65s", d.step_events(false).size(), 0)
	d.elapsed = 65.0
	_check("standard: RING fires at 65s", Array(d.step_events(false)), [SpawnDirector.EventKind.RING])
	_check("standard: RING fires once", d.step_events(false).size(), 0)
	d.elapsed = 110.0
	_check("standard: COURIER fires at 110s",
		Array(d.step_events(false)), [SpawnDirector.EventKind.COURIER])
	d.elapsed = 155.0
	_check("standard: STAMPEDE fires at 155s",
		Array(d.step_events(false)), [SpawnDirector.EventKind.STAMPEDE])
	_check("standard: boss does not spawn at 180s", d.should_spawn_boss(false), false)
	d.elapsed = 180.0
	_check("standard: still no boss at 180s", d.should_spawn_boss(false), false)
	d.elapsed = 300.0
	_check("standard: boss spawns at 300s", d.should_spawn_boss(false), true)

	# Reset rearms all event flags.
	d.reset()
	_check("reset clears ring_done", d.ring_done, false)
	_check("reset clears courier_done", d.courier_done, false)
	_check("reset clears stampede_done", d.stampede_done, false)

	# Jumped-past clock fires nothing.
	d.elapsed = 999.0
	_check("jumped clock fires no set-piece events", d.step_events(false).size(), 0)

	# Turbo mode SpawnDirector events, minibosses, and boss timing.
	d.reset()
	d.elapsed = 39.9
	_check("turbo: no events before 40s", d.step_events(true).size(), 0)
	d.elapsed = 40.0
	_check("turbo: RING fires at 40s", Array(d.step_events(true)), [SpawnDirector.EventKind.RING])
	d.elapsed = 65.0
	_check("turbo: COURIER fires at 65s",
		Array(d.step_events(true)), [SpawnDirector.EventKind.COURIER])
	d.elapsed = 95.0
	_check("turbo: STAMPEDE fires at 95s",
		Array(d.step_events(true)), [SpawnDirector.EventKind.STAMPEDE])
	d.elapsed = 179.9
	_check("turbo: no boss before 180s", d.should_spawn_boss(true), false)
	d.elapsed = 180.0
	_check("turbo: boss spawns at 180s", d.should_spawn_boss(true), true)

	var dt_dir := SpawnDirector.new()
	var turbo_mbs := []
	var t := 0.0
	while t < SessionRules.TURBO_SUBNET_SECONDS:
		for idx in dt_dir.due_minibosses(1.0 / 60.0, 0.0, true):
			turbo_mbs.append(roundi(dt_dir.elapsed))
		dt_dir.elapsed += 1.0 / 60.0
		t += 1.0 / 60.0
	_check("turbo spawns 4 minibosses at 45/90/130/160", turbo_mbs, [45, 90, 130, 160])
	finished["spawn_director_events_turbo_and_courier"] = true
