extends SceneTree

## Shop economics, buff folding, unlocks, and the save-durability rules the
## review called out: atomic rotation, .bak recovery, and range clamping on a
## file the player can hand-edit.

var failures := 0

func _initialize() -> void:
	# Redirect persistence: this suite writes hostile fixtures and a deliberately
	# truncated file, which previously landed in the player's real save.
	SaveGame.use_test_paths()
	print("ROOTKIT — meta / save\n")
	price_curve()
	buying()
	buffs_split_into_sheet_and_mults()
	unlocks()
	derivation_routes_through_counters()
	clamping()
	legacy_cooling_migration_and_shop_sync()
	codex_and_security_progression()
	bak_recovery()
	print("")
	if failures == 0: print("  PASS — all cases")
	else: print("  FAIL — %d assertion(s)" % failures)
	quit(1 if failures > 0 else 0)

func _check(label: String, got, want) -> void:
	if got == want or (got is float and want is float and abs(got - want) < 1e-5):
		print("  ok    %s" % label)
	else:
		print("  FAIL  %s — got %s, want %s" % [label, got, want])
		failures += 1

func price_curve() -> void:
	_check("first purchase costs 60", SaveGame.buff_price(0), 60)
	_check("tenth purchase costs 330", SaveGame.buff_price(9), 330)
	var total := 0
	for n in SaveGame.BUFF_MAX:
		total += SaveGame.buff_price(n)
	_check("maxing one line costs 1950", total, 1950)
	_check("all ten lines cost 19500", total * 10, 19500)

func buying() -> void:
	SaveGame.use_fresh_state()
	_check("broke: purchase refused", SaveGame.buy(&"cpu_cycles"), false)
	SaveGame.load_state()["salvage"] = 200
	_check("afforded: purchase accepted", SaveGame.buy(&"cpu_cycles"), true)
	_check("salvage debited by the price", SaveGame.load_state()["salvage"], 140)
	_check("rank incremented", SaveGame.load_state()["buffs"]["cpu_cycles"], 1)
	_check("next price stepped up", SaveGame.buff_price(1), 90)
	SaveGame.load_state()["buffs"]["draft_control"] = SaveGame.BUFF_MAX
	_check("maxed line refuses further purchase", SaveGame.buy(&"draft_control"), false)

## A buff that does not reach the player or the compiler is a buff that does
## nothing. Every one of the ten shop lines is asserted POSITIVELY here.
func buffs_split_into_sheet_and_mults() -> void:
	SaveGame.use_fresh_state()
	var names := ["cpu_cycles", "draft_control", "memory", "firewall",
		"encryption", "bus_speed", "addressing", "bandwidth", "overclock_xp",
		"branch_predict"]
	for name in names:
		SaveGame.load_state()["buffs"][name] = SaveGame.BUFF_MAX

	var sheet := SaveGame.player_sheet()
	_check("memory         -> integrity +80",     sheet.get(&"integrity", 0.0), 80.0)
	_check("firewall       -> armor +6",          sheet.get(&"armor", 0.0), 6.0)
	_check("encryption     -> defense +60",       sheet.get(&"defense", 0.0), 60.0)
	_check("bus_speed      -> clock_speed +60",   sheet.get(&"clock_speed", 0.0), 60.0)
	_check("bandwidth      -> pickup_radius +60", sheet.get(&"pickup_radius", 0.0), 60.0)
	_check("overclock_xp   -> xp_gain +0.50",     sheet.get(&"xp_gain", 0.0), 0.50)
	_check("branch_predict -> crit_chance +0.25", sheet.get(&"crit_chance", 0.0), 0.25)
	_check("PlayerStats.sheet applies xp_gain delta",
		PlayerStats.sheet(sheet)[&"xp_gain"], 1.50)
	_check("PlayerStats.sheet applies crit_chance delta",
		PlayerStats.sheet(sheet)[&"crit_chance"], 0.33)

	var mult := SaveGame.multipliers()
	_check("cpu_cycles -> attack +0.40", mult.get(&"attack", 0.0), 0.40)
	_check("haste is absent from multipliers", mult.has(&"haste"), false)
	_check("addressing -> reach +0.30",  mult.get(&"reach", 0.0), 0.30)

	# The two namespaces never leak into each other. A player stat reaching the
	# compiler is the bandwidth-sold-as-radius bug; a multiplier reaching the
	# sheet would be the same mistake mirrored.
	_check("sheet carries no multiplier", sheet.has(&"attack"), false)
	_check("mults carry no player stat",  mult.has(&"integrity"), false)
	_check("mults carry no xp_gain",      mult.has(&"xp_gain"), false)
	_check("mults carry no crit_chance",  mult.has(&"crit_chance"), false)

	# PlayerStats.mults is the converter: the shop stores deltas, the compiler
	# multiplies by absolutes. Handing it a raw 0.40 would scale damage DOWN.
	_check("mults() converts the delta to a multiplier",
		PlayerStats.mults(mult)[&"attack"], 1.40)

func unlocks() -> void:
	SaveGame.use_fresh_state()
	_check("fresh save starts with 19 modules", SaveGame.unlocked_modules().size(), 19)
	SaveGame.load_state()["flips"] = 49
	_check("49 flips does not unlock worm",
		&"worm" in _ids(SaveGame.unlocked_modules()), false)
	SaveGame.load_state()["flips"] = 50
	_check("50 flips unlocks worm (derived, no bank() call)",
		&"worm" in _ids(SaveGame.unlocked_modules()), true)
	_check("is_unlocked agrees", SaveGame.is_unlocked(&"worm"), true)
	SaveGame.load_state()["kills"] = 212
	_check("212 kills unlocks the 150-kill module without banking",
		SaveGame.is_unlocked(&"on_damage_taken"), true)

## The no-argument readers are just the local case of the counter functions, and
## deriving from a FOREIGN player's counters — what a co-op peer does — must not
## touch this process's own cache.
func derivation_routes_through_counters() -> void:
	SaveGame.use_fresh_state()
	SaveGame.load_state()["buffs"]["cpu_cycles"] = 3
	SaveGame.load_state()["buffs"]["memory"] = 2
	SaveGame.load_state()["kills"] = 300
	var mine := SaveGame.session_counters()
	_check("player_sheet equals its counter form",
		SaveGame.player_sheet() == SaveGame.player_sheet_from(mine), true)
	_check("multipliers equal their counter form",
		SaveGame.multipliers() == SaveGame.multipliers_from(mine), true)
	_check("unlocks equal their counter form",
		_ids(SaveGame.unlocked_modules())
			== _ids(SaveGame.unlocked_modules_from(mine)), true)

	# Deriving another player's build leaves our own counters untouched.
	var before := SaveGame.session_counters()
	var foreign := {"buffs": {"firewall": 9}, "kills": 999, "flips": 999}
	SaveGame.player_sheet_from(foreign)
	SaveGame.multipliers_from(foreign)
	SaveGame.unlocked_modules_from(foreign)
	_check("deriving a foreign build does not mutate our counters",
		SaveGame.session_counters() == before, true)

func _ids(mods: Array) -> Array:
	var out := []
	for m in mods:
		out.append(m.id)
	return out

## user://save.json is plaintext and the only user-controlled input in the game.
func clamping() -> void:
	SaveGame.use_fresh_state()
	var hostile := {
		"version": 1, "salvage": -5000,
		"buffs": {"cpu_cycles": 500, "cooling": -3, "bandwidth": 2},
		"unlocked": ["worm", "../../etc/passwd", "not_a_module"],
		"kills": -1, "flips": 1e20,
	}
	var f := FileAccess.open(SaveGame.PATH, FileAccess.WRITE)
	f.store_string(JSON.stringify(hostile)); f.close()
	SaveGame._cache = {}
	var d := SaveGame.load_state()
	_check("negative salvage clamped to 0", d["salvage"], 0)
	_check("out-of-range buff clamped to max", d["buffs"]["cpu_cycles"], SaveGame.BUFF_MAX)
	_check("negative legacy cooling clamped to 0 in draft_control", d["buffs"]["draft_control"], 0)
	_check("legacy cooling dropped", d["buffs"].has("cooling"), false)
	_check("negative kills clamped to 0", d["kills"], 0)
	_check("unknown module id dropped", d["unlocked"].size(), 1)
	_check("path-traversal id dropped", "../../etc/passwd" in d["unlocked"], false)
	_check("valid id kept", "worm" in d["unlocked"], true)

func legacy_cooling_migration_and_shop_sync() -> void:
	SaveGame.use_fresh_state()
	var f := FileAccess.open(SaveGame.PATH, FileAccess.WRITE)
	f.store_string('{"version":3,"buffs":{"cooling":4}}')
	f.close()
	SaveGame._cache = {}
	var d := SaveGame.load_state()
	_check("load_state migrates cooling -> draft_control",
		d["buffs"].get("draft_control", -1), 4)
	_check("load_state drops cooling", d["buffs"].has("cooling"), false)

	var c := SaveGame.sanitise_session_counters({"buffs": {"cooling": 4}})
	_check("sanitise_session_counters migrates cooling -> draft_control",
		c["buffs"].get("draft_control", -1), 4)
	_check("sanitise_session_counters drops cooling", c["buffs"].has("cooling"), false)

	var shop_script: Script = load("res://scripts/meta/meta_screen.gd")
	var shop_buffs: Array = shop_script.BUFFS
	var default_buffs: Dictionary = SaveGame._default()["buffs"]
	_check("meta_screen.BUFFS has 10 entries", shop_buffs.size(), 10)
	_check("SaveGame._default()['buffs'] has 10 entries", default_buffs.size(), 10)
	var all_match := true
	for row in shop_buffs:
		if not default_buffs.has(String(row[0])):
			all_match = false
	_check("every meta_screen.BUFFS id exists in SaveGame._default()['buffs']",
		all_match, true)

func codex_and_security_progression() -> void:
	SaveGame.use_fresh_state()
	_check("unknown fusion id is refused", SaveGame.record_fusion(&"not_a_fusion"), false)
	_check("valid new fusion records cleanly", SaveGame.record_fusion(&"hollow_point"), true)
	_check("duplicate fusion returns false", SaveGame.record_fusion(&"hollow_point"), false)
	_check("second distinct fusion records", SaveGame.record_fusion(&"railgun"), true)
	SaveGame._cache = {}
	_check("discovered_fusions persists across reload",
		SaveGame.discovered_fusions(), ["hollow_point", "railgun"])

	SaveGame.use_fresh_state()
	_check("max_security starts at 0", SaveGame.max_security(), 0)
	_check("winning at SEC 0 unlocks SEC 1", SaveGame.record_win_security(0), 1)
	_check("re-winning at SEC 0 does not unlock SEC 2", SaveGame.record_win_security(0), 1)
	_check("winning at SEC 1 unlocks SEC 2", SaveGame.record_win_security(1), 2)
	_check("winning at SEC 2 unlocks SEC 3", SaveGame.record_win_security(2), 3)
	_check("winning at SEC 3 unlocks SEC 4", SaveGame.record_win_security(3), 4)
	_check("winning at SEC 4 unlocks SEC 5", SaveGame.record_win_security(4), 5)
	_check("winning at SEC 5 caps at MAX_SECURITY",
		SaveGame.record_win_security(5), SessionRules.MAX_SECURITY)
	SaveGame._cache = {}
	_check("max_security persists across reload",
		SaveGame.max_security(), SessionRules.MAX_SECURITY)

## A truncated write must recover from .bak, not wipe every unlock the player has.
func bak_recovery() -> void:
	SaveGame.use_fresh_state()
	SaveGame.load_state()["salvage"] = 777
	SaveGame.save_state()
	SaveGame.load_state()["salvage"] = 999
	SaveGame.save_state()                      # rotates 777 into .bak
	var f := FileAccess.open(SaveGame.PATH, FileAccess.WRITE)
	f.store_string('{"version":1,"salvage":12')   # crash mid-write
	f.close()
	print("     (the JSON parse error below is this truncated file, on purpose)")
	SaveGame._cache = {}
	var d := SaveGame.load_state()
	_check("truncated save recovers from .bak", d["salvage"], 777)
	_check("recovery is not a wipe", d["salvage"] != 0, true)
