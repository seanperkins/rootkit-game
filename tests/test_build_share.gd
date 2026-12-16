extends SceneTree

## BuildShare pure codec, archetype classifier, damage-share bars, and
## end-of-run summary integration.

var failures := 0
var finished := {}
var T := ModuleTable.by_id()
var R := RecipeTable.by_fused_id()

const CASES := [
	"round_trip_empty_build",
	"round_trip_single_vector_and_bare",
	"round_trip_multi_vector_and_fusions",
	"rejects_invalid_and_corrupted_codes",
	"archetype_classification_profiles",
	"damage_breakdown_shares_and_zero_edge_case",
	"end_screen_displays_archetype_share_bars_and_copy_code",
]

func _initialize() -> void:
	print("ROOTKIT — build share\n")
	SaveGame.use_test_paths()
	SaveGame.use_fresh_state()
	round_trip_empty_build()
	round_trip_single_vector_and_bare()
	round_trip_multi_vector_and_fusions()
	rejects_invalid_and_corrupted_codes()
	archetype_classification_profiles()
	damage_breakdown_shares_and_zero_edge_case()
	await end_screen_displays_archetype_share_bars_and_copy_code()
	print("")
	for c in CASES:
		if not finished.has(c):
			print("  FAIL  case '%s' never finished — it aborted part way" % c)
			failures += 1
	if failures == 0:
		print("  PASS — all cases")
	else:
		print("  FAIL — %d assertion(s)" % failures)
	quit(1 if failures > 0 else 0)

func _check(label: String, got, want) -> void:
	if got == want:
		print("  ok    %s" % label)
	else:
		print("  FAIL  %s — got %s, want %s" % [label, got, want])
		failures += 1

func _make_row(vid: StringName, vrank: int, tid: StringName = &"", trank: int = 0,
		pid: StringName = &"", prank: int = 0, fused: bool = false) -> Dictionary:
	return {
		"vector": vid,
		"vector_rank": vrank,
		"trigger": tid,
		"trigger_rank": trank,
		"payload": pid,
		"payload_rank": prank,
		"fused": fused,
	}

func round_trip_empty_build() -> void:
	var summary := BuildShare.summarize_loadout(Loadout.new(), 20260830, "operator", 0, false)
	var code := BuildShare.encode(summary)
	_check("empty code uses RK1 prefix", code.begins_with("RK1-"), true)
	_check("empty code is deterministic", BuildShare.encode(summary), code)
	var dec := BuildShare.decode(code)
	_check("empty code decodes ok", dec["ok"], true)
	_check("empty seed round-trips", dec["seed"], 20260830)
	_check("empty program round-trips", dec["program"], "operator")
	_check("empty sec round-trips", dec["sec"], 0)
	_check("empty turbo round-trips", dec["turbo"], false)
	_check("empty exploits round-trip", dec["exploits"], [])
	finished["round_trip_empty_build"] = true

func round_trip_single_vector_and_bare() -> void:
	var lo := Loadout.new()
	var ex := Exploit.new()
	ex.place(T[&"packet"])
	ex.vector.rank = 3
	lo.exploits.append(ex)
	var bare_summary := BuildShare.summarize_loadout(lo, 0xCAFEBABE, "ghost", 2, true)
	var bare_code := BuildShare.encode(bare_summary)
	var bare_dec := BuildShare.decode(bare_code)
	_check("bare single vector decodes ok", bare_dec["ok"], true)
	_check("bare seed hex round-trips", bare_dec["seed"], 0xCAFEBABE)
	_check("bare program round-trips", bare_dec["program"], "ghost")
	_check("bare sec round-trips", bare_dec["sec"], 2)
	_check("bare turbo round-trips", bare_dec["turbo"], true)
	_check("bare exploit list matches", bare_dec["exploits"], bare_summary["exploits"])

	var full_summary := {
		"seed": 42,
		"program": "virus",
		"sec": 5,
		"turbo": false,
		"exploits": [_make_row(&"chain", 4, &"on_flip", 2, &"worm", 5, false)],
	}
	var full_code := BuildShare.encode(full_summary)
	var full_dec := BuildShare.decode(full_code)
	_check("full single exploit decodes ok", full_dec["ok"], true)
	_check("full single exploit matches losslessly", full_dec["exploits"], full_summary["exploits"])
	finished["round_trip_single_vector_and_bare"] = true

func round_trip_multi_vector_and_fusions() -> void:
	var lo := Loadout.new()
	var ex0 := Exploit.new()
	ex0.place(T[&"packet"])
	ex0.vector.rank = 2
	ex0.place(T[&"interval"])
	ex0.trigger.rank = 4
	ex0.place(T[&"fork_bomb"])
	ex0.payloads[0].rank = 3
	lo.exploits.append(ex0)

	var ex1 := Exploit.new()
	ex1.place(R[&"railgun"].fused)
	ex1.vector.rank = 2
	lo.exploits.append(ex1)

	var ex2 := Exploit.new()
	ex2.place(R[&"frag_packet"].fused)
	ex2.vector.rank = 4
	ex2.place(T[&"buffer_overflow"])
	ex2.payloads[0].rank = 5
	lo.exploits.append(ex2)

	var ex3 := Exploit.new()
	ex3.place(T[&"bounce"])
	ex3.vector.rank = 1
	lo.exploits.append(ex3)

	var ex4 := Exploit.new()
	ex4.place(R[&"botnet_cascade"].fused)
	ex4.vector.rank = 3
	lo.exploits.append(ex4)

	var summary := BuildShare.summarize_loadout(lo, 0x10203040, "bulwark", 3, true)
	var code := BuildShare.encode(summary)
	var dec := BuildShare.decode(code)
	_check("multi-vector + fusion decodes ok", dec["ok"], true)
	_check("5 exploits round-trip losslessly", dec["exploits"], summary["exploits"])
	_check("re-encoding decoded build is identical", BuildShare.encode(dec), code)
	var lower_dec := BuildShare.decode("  " + code.to_lower() + "\n")
	_check("lowercase padded code decodes identically", lower_dec["ok"] and lower_dec["exploits"] == summary["exploits"], true)
	finished["round_trip_multi_vector_and_fusions"] = true

func rejects_invalid_and_corrupted_codes() -> void:
	var valid := BuildShare.encode({
		"seed": 12345,
		"program": "operator",
		"sec": 1,
		"turbo": false,
		"exploits": [_make_row(&"packet", 2, &"interval", 1, &"corrupt", 3, false)],
	})
	# Flip a character inside the build payload without updating checksum.
	var flipped := valid.substr(0, valid.length() - 4) + ("9" if valid.substr(valid.length() - 4, 1) != "9" else "8") + valid.substr(valid.length() - 3)
	# Craft structurally invalid bodies WITH valid checksums so structural validation is exercised too.
	var bad_bodies := [
		"RK2-1-O0-NONE",
		"RK1-ZZZZ-O0-NONE",
		"RK1-1-X0-NONE",
		"RK1-1-O9-NONE",
		"RK1-1-O0X-NONE",
		"RK1-1-O0-FF1",
		"RK1-1-O0-041",
		"RK1-1-O0-010",
		"RK1-1-O0-F001T041",
		"RK1-1-O0-011JUNK",
		"RK1-1-O0-011.001.021.031.0B1.0C1",
	]
	var bad_codes: Array = ["", "   ", "NOT-A-CODE", "RK1-1-O0-NONE", valid + "-EXTRA", flipped, valid.substr(0, valid.length() - 2) + "GG"]
	for b in bad_bodies:
		bad_codes.append("%s-%s" % [b, BuildShare._crc8_hex(b)])
	var all_rejected := true
	for c in bad_codes:
		var r := BuildShare.decode(c)
		if r.get("ok", true) != false or String(r.get("error", "")).is_empty():
			print("    unexpectedly accepted: %s -> %s" % [c, r])
			all_rejected = false
	_check("all %d invalid/corrupted codes rejected cleanly" % bad_codes.size(), all_rejected, true)
	finished["rejects_invalid_and_corrupted_codes"] = true

func archetype_classification_profiles() -> void:
	var empty_arch := BuildShare.classify_archetype({"exploits": []}, [])
	_check("empty build classifies as CLEAN EXPLOIT", empty_arch, BuildShare.ARCH_CLEAN)

	var starter := {
		"program": "operator", "sec": 0, "turbo": false,
		"exploits": [_make_row(&"packet", 1, &"interval", 1)],
	}
	_check("starter build classifies as CLEAN EXPLOIT",
		BuildShare.classify_archetype(starter, BuildShare.damage_breakdown([{"name": "packet()", "damage": 120.0}])),
		BuildShare.ARCH_CLEAN)

	var fusion_build := {
		"program": "operator", "sec": 1, "turbo": false,
		"exploits": [
			_make_row(&"railgun", 2, &"", 0, &"", 0, true),
			_make_row(&"frag_packet", 2, &"", 0, &"", 0, true),
		],
	}
	_check("double fusion classifies as FUSION ARCHITECT",
		BuildShare.classify_archetype(fusion_build, []), BuildShare.ARCH_FUSION)

	var swarm_build := {
		"program": "virus", "sec": 1, "turbo": false,
		"exploits": [
			_make_row(&"chain", 3, &"on_flip", 3, &"worm", 3),
			_make_row(&"broadcast", 2, &"interval", 2, &"botnet_expand", 2),
		],
	}
	_check("corruption/botnet build classifies as ZERO-DAY SWARMLORD",
		BuildShare.classify_archetype(swarm_build, BuildShare.damage_breakdown([{"name": "chain()", "damage": 400.0, "flips": 18}])),
		BuildShare.ARCH_SWARMLORD)

	var flip_driven := {
		"program": "operator", "sec": 0, "turbo": false,
		"exploits": [_make_row(&"broadcast", 2, &"interval", 2, &"corrupt", 2)],
	}
	_check("high flip telemetry drives ZERO-DAY SWARMLORD",
		BuildShare.classify_archetype(flip_driven, BuildShare.damage_breakdown([{"name": "broadcast()", "damage": 300.0, "flips": 14}])),
		BuildShare.ARCH_SWARMLORD)

	var tank_build := {
		"program": "bulwark", "sec": 2, "turbo": false,
		"exploits": [
			_make_row(&"bounce", 3, &"interval", 2, &"harden", 3),
			_make_row(&"mirror", 3, &"on_damage_taken", 2, &"checksum", 3),
		],
	}
	_check("defensive ward/shield build classifies as IRON FIREWALL",
		BuildShare.classify_archetype(tank_build, []), BuildShare.ARCH_FIREWALL)

	var fork_build := {
		"program": "ghost", "sec": 1, "turbo": false,
		"exploits": [
			_make_row(&"spike", 3, &"on_kill", 2, &"fork_bomb", 3),
			_make_row(&"landmine", 2, &"interval", 2, &"heap_spray", 2),
		],
	}
	_check("AoE fork-bomb build classifies as PHANTOM FORK-BOMB",
		BuildShare.classify_archetype(fork_build, []), BuildShare.ARCH_FORK_BOMB)

	var glass_build := {
		"program": "operator", "sec": 3, "turbo": false,
		"exploits": [
			_make_row(&"packet", 4, &"on_kill", 3, &"buffer_overflow", 3),
			_make_row(&"beam", 3, &"interval", 2, &"bitmask", 2),
		],
	}
	_check("high-offense zero-defense build classifies as GLASS CANNON ROOTKIT",
		BuildShare.classify_archetype(glass_build, []), BuildShare.ARCH_GLASS_CANNON)

	var overclock_build := {
		"program": "operator", "sec": 0, "turbo": true,
		"exploits": [
			_make_row(&"broadcast", 2, &"on_hit", 2, &"overclock", 2),
		],
	}
	_check("overclock cadence build classifies as KERNEL OVERCLOCK",
		BuildShare.classify_archetype(overclock_build, []), BuildShare.ARCH_OVERCLOCK)
	finished["archetype_classification_profiles"] = true

func damage_breakdown_shares_and_zero_edge_case() -> void:
	_check("empty report yields empty breakdown", BuildShare.damage_breakdown([]), [])

	var zero_rows := BuildShare.damage_breakdown([
		{"name": "spike()", "damage": 0.0},
		{"name": "beam()", "damage": 0.0},
		{"name": "packet()", "damage": -5.0},
	])
	_check("zero-damage sorts alphabetically on tie",
		[zero_rows[0]["vector_name"], zero_rows[1]["vector_name"], zero_rows[2]["vector_name"]],
		["beam()", "packet()", "spike()"])
	var zero_sum := 0
	for r in zero_rows:
		zero_sum += int(r["pct"])
	_check("zero-damage percentages sum to 0 without div-by-zero", zero_sum, 0)
	_check("zero-damage renders empty ASCII bar", zero_rows[0]["ascii_bar"], "[░░░░░░░░░░] 0%")

	var split62 := BuildShare.damage_breakdown([
		{"name": "chain()", "damage": 380.0},
		{"name": "packet()", "damage": 620.0},
	])
	_check("breakdown sorts descending by damage", split62[0]["vector_name"], "packet()")
	_check("62% row formats exact ASCII bar", split62[0]["ascii_bar"], "[██████░░░░] 62%")
	_check("38% row formats exact ASCII bar", split62[1]["ascii_bar"], "[████░░░░░░] 38%")
	_check("two-way percentages sum to 100", int(split62[0]["pct"]) + int(split62[1]["pct"]), 100)

	var thirds := BuildShare.damage_breakdown([
		{"name": "spike()", "damage": 100.0},
		{"name": "beam()", "damage": 100.0},
		{"name": "chain()", "damage": 100.0},
	])
	var third_sum := int(thirds[0]["pct"]) + int(thirds[1]["pct"]) + int(thirds[2]["pct"])
	_check("three-way equal split sums cleanly to 100", third_sum, 100)
	_check("largest remainder tie-breaks deterministically",
		[thirds[0]["pct"], thirds[1]["pct"], thirds[2]["pct"]], [34, 33, 33])
	finished["damage_breakdown_shares_and_zero_edge_case"] = true

func end_screen_displays_archetype_share_bars_and_copy_code() -> void:
	SaveGame.use_fresh_state()
	var r: Node2D = load("res://scenes/run.tscn").instantiate()
	root.add_child(r)
	await process_frame
	r.set_physics_process(false)
	var ui: CanvasLayer = null
	for c in r.get_children():
		if c is CanvasLayer and c.has_method("bind"):
			ui = c
			break
	var ls: int = r.local_slot
	var lo: Loadout = r.loadouts[ls]
	lo.exploits.clear()
	var ex0 := Exploit.new()
	ex0.place(R[&"railgun"].fused)
	ex0.vector.rank = 2
	lo.exploits.append(ex0)
	var ex1 := Exploit.new()
	ex1.place(R[&"frag_packet"].fused)
	ex1.vector.rank = 1
	lo.exploits.append(ex1)
	r._recompile()
	r._exploit_dmg[r._gid(ls, 0)] = 620.0
	r._exploit_dmg[r._gid(ls, 1)] = 380.0
	r.director.elapsed = 100.0

	r.emit_signal("run_ended", true, 750)
	var etext: Label = ui._end.get_node("Text")
	var t: String = etext.text
	var code := ""
	for line in t.split("\n"):
		var s := line.strip_edges()
		if s.begins_with("build code"):
			code = s.substr("build code".length()).strip_edges()
			break
	_check("end screen displays classified archetype", t.contains(BuildShare.ARCH_FUSION), true)
	_check("end screen displays RK1 build share code", code.begins_with("RK1-"), true)
	_check("end screen displays per-vector share bar", t.contains("[██████░░░░] 62%"), true)
	var dec := BuildShare.decode(code)
	_check("end screen share code decodes cleanly", dec["ok"] and dec["exploits"].size() == 2, true)
	var copy_btn: Button = ui._end.get_node("CopyCode")
	_check("copy code button exists on end screen", copy_btn != null and copy_btn.visible, true)
	if DisplayServer.has_feature(DisplayServer.FEATURE_CLIPBOARD):
		_check("copy code button enabled when clipboard is available", copy_btn.disabled, false)
		copy_btn.pressed.emit()
		_check("clipboard receives exact build share code", DisplayServer.clipboard_get(), code)
		_check("clicking copy code confirms COPIED", copy_btn.text, "COPIED")
	else:
		_check("copy code button disabled without clipboard support", copy_btn.disabled, true)
		_check("copy code button labels missing clipboard", copy_btn.text, "NO CLIPBOARD")
		ui._copy_build_code()
		_check("copy handler never fakes COPIED without clipboard", copy_btn.text, "NO CLIPBOARD")

	var original_size := root.size
	root.size = Vector2i(1280, 720)
	for _frame in 4:
		await process_frame
	var viewport: Rect2 = ui._end.get_global_rect()
	_check("copy button fits inside 1280x720", viewport.encloses(copy_btn.get_global_rect()), true)
	_check("copy button does not overlap Disconnect",
		not copy_btn.get_global_rect().intersects(ui._end_button.get_global_rect()), true)
	root.size = original_size
	r.free()
	await process_frame
	finished["end_screen_displays_archetype_share_bars_and_copy_code"] = true
