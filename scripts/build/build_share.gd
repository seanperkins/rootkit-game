class_name BuildShare extends RefCounted

## Pure build share-code codec, deterministic run archetype classifier, and
## per-vector damage-share breakdown. Zero scene-tree, node, or libm calls.

const VERSION := 1
const PREFIX := "RK1"
const MAX_CODE_LENGTH := 128
const MAX_FINITE_DAMAGE := 1.0e308
const PROGRAM_CODES := ["O", "G", "B", "V"]
const HEX_DIGITS := "0123456789ABCDEF"

const ARCH_SWARMLORD := "ZERO-DAY SWARMLORD"
const ARCH_OVERCLOCK := "KERNEL OVERCLOCK"
const ARCH_FORK_BOMB := "PHANTOM FORK-BOMB"
const ARCH_GLASS_CANNON := "GLASS CANNON ROOTKIT"
const ARCH_FUSION := "FUSION ARCHITECT"
const ARCH_FIREWALL := "IRON FIREWALL"
const ARCH_CLEAN := "CLEAN EXPLOIT"

const BOTNET_IDS := [
	&"corrupt", &"worm", &"botnet_expand", &"on_flip",
	&"logic_bomb", &"botnet_cascade", &"hivemind", &"redundancy",
]
const DEFENSE_IDS := [
	&"bounce", &"mirror", &"harden", &"sandbox", &"nice", &"checksum",
	&"tarpit", &"keylog", &"bulkhead", &"aegis", &"panic_room",
	&"dragnet", &"tar_siphon", &"last_resort",
]
const AOE_FORK_IDS := [
	&"fork_bomb", &"landmine", &"broadcast", &"spike", &"heap_spray",
	&"frag_packet", &"stack_smash", &"minefield",
]
const FORK_SIGNATURE_IDS := [
	&"fork_bomb", &"landmine", &"heap_spray",
	&"frag_packet", &"stack_smash", &"minefield",
]
const OVERCLOCK_IDS := [
	&"overclock", &"race_condition", &"on_hit", &"pulse_train", &"syn_flood",
]
const OFFENSE_IDS := [
	&"buffer_overflow", &"bitmask", &"packet", &"beam", &"on_kill",
	&"hollow_point", &"railgun", &"zero_day", &"core_dump",
]

static var _modules_cache: Array = []
static var _module_idx_cache: Dictionary = {}
static var _recipes_cache: Array = []
static var _recipe_idx_cache: Dictionary = {}
static var _display_to_id_cache: Dictionary = {}

static func _ensure_tables() -> void:
	if not _modules_cache.is_empty():
		return
	_modules_cache = ModuleTable.all()
	for i in _modules_cache.size():
		var m: Module = _modules_cache[i]
		_module_idx_cache[m.id] = i
		_display_to_id_cache[m.display_name] = m.id
	_recipes_cache = RecipeTable.all()
	for i in _recipes_cache.size():
		var r = _recipes_cache[i]
		_recipe_idx_cache[r.fused.id] = i
		_display_to_id_cache[r.fused.display_name] = r.fused.id

## Extract a canonical build summary dictionary from a live Loadout.
static func summarize_loadout(lo: Loadout, seed_val: int = 0,
		program_id: String = "operator", sec: int = 0,
		turbo: bool = false) -> Dictionary:
	var rows: Array = []
	if lo != null:
		var count := mini(lo.exploits.size(), Loadout.MAX_EXPLOITS)
		for i in count:
			var ex: Exploit = lo.exploits[i]
			if ex == null or ex.vector == null or ex.vector.module == null:
				continue
			var fused: bool = ex.head_is_fused()
			var vid: StringName = ex.vector.module.id
			var vrank: int = clampi(ex.vector.rank, 1, ex.vector.module.max_rank)
			var tid: StringName = &""
			var trank := 0
			if not fused and ex.trigger != null and ex.trigger.module != null:
				tid = ex.trigger.module.id
				trank = clampi(ex.trigger.rank, 1, ex.trigger.module.max_rank)
			var pid: StringName = &""
			var prank := 0
			if ex.payloads.size() > 0 and ex.payloads[0] != null and ex.payloads[0].module != null:
				pid = ex.payloads[0].module.id
				prank = clampi(ex.payloads[0].rank, 1, ex.payloads[0].module.max_rank)
			rows.append({
				"vector": vid,
				"vector_rank": vrank,
				"trigger": tid,
				"trigger_rank": trank,
				"payload": pid,
				"payload_rank": prank,
				"fused": fused,
			})
	return {
		"version": VERSION,
		"seed": seed_val & 0xFFFFFFFF,
		"program": ProgramTable.clean(program_id),
		"sec": clampi(sec, 0, SessionRules.MAX_SECURITY),
		"turbo": turbo,
		"exploits": rows,
	}

## Encode a build summary dictionary into a compact, checksummed RK1 share code.
static func encode(build_summary: Dictionary) -> String:
	_ensure_tables()
	var seed_val: int = _as_int(build_summary.get("seed", 0), 0) & 0xFFFFFFFF
	var program: String = ProgramTable.clean(_as_str(build_summary.get("program", "operator"), "operator"))
	var sec: int = clampi(_as_int(build_summary.get("sec", 0), 0), 0, SessionRules.MAX_SECURITY)
	var turbo: bool = _as_bool(build_summary.get("turbo", false), false)
	var seed_hex := "%X" % seed_val
	var prog_code: String = PROGRAM_CODES[ProgramTable.index(program)]
	var meta := "%s%d%s" % [prog_code, sec, "T" if turbo else ""]

	var encoded_rows: PackedStringArray = PackedStringArray()
	var exploits: Array = _as_array(build_summary.get("exploits", []))
	for i in mini(exploits.size(), Loadout.MAX_EXPLOITS):
		var row = exploits[i]
		if not (row is Dictionary):
			continue
		var token := _encode_exploit_row(row)
		if not token.is_empty():
			encoded_rows.append(token)
	var build_part := "NONE" if encoded_rows.is_empty() else ".".join(encoded_rows)
	var body := "%s-%s-%s-%s" % [PREFIX, seed_hex, meta, build_part]
	return "%s-%s" % [body, _crc8_hex(body)]

static func _encode_exploit_row(row: Dictionary) -> String:
	var vid := StringName(_as_str(row.get("vector", ""), ""))
	if vid == &"":
		return ""
	var vrank := clampi(_as_int(row.get("vector_rank", 1), 1), 1, 9)
	var fused := false
	var out := ""
	if _recipe_idx_cache.has(vid):
		var r_idx: int = _recipe_idx_cache[vid]
		var max_r: int = _recipes_cache[r_idx].fused.max_rank
		vrank = clampi(vrank, 1, max_r)
		out = "F%02X%d" % [r_idx, vrank]
		fused = true
	elif _module_idx_cache.has(vid):
		var m_idx: int = _module_idx_cache[vid]
		var m: Module = _modules_cache[m_idx]
		if m.slot != Module.Slot.VECTOR:
			return ""
		vrank = clampi(vrank, 1, m.max_rank)
		out = "%02X%d" % [m_idx, vrank]
	else:
		return ""

	if not fused:
		var tid := StringName(_as_str(row.get("trigger", ""), ""))
		if tid != &"" and _module_idx_cache.has(tid):
			var t_idx: int = _module_idx_cache[tid]
			var tm: Module = _modules_cache[t_idx]
			if tm.slot == Module.Slot.TRIGGER:
				var trank := clampi(_as_int(row.get("trigger_rank", 1), 1), 1, tm.max_rank)
				out += "T%02X%d" % [t_idx, trank]

	var pid := StringName(_as_str(row.get("payload", ""), ""))
	if pid != &"" and _module_idx_cache.has(pid):
		var p_idx: int = _module_idx_cache[pid]
		var pm: Module = _modules_cache[p_idx]
		if pm.slot == Module.Slot.PAYLOAD:
			var prank := clampi(_as_int(row.get("payload_rank", 1), 1), 1, pm.max_rank)
			out += "P%02X%d" % [p_idx, prank]
	return out

## Decode and validate an RK1 share code. Returns {"ok": true, ...} or {"ok": false, "error": ...}.
static func decode(code: String) -> Dictionary:
	_ensure_tables()
	if code.length() > MAX_CODE_LENGTH:
		return _err("code too long")
	var clean := code.strip_edges().to_upper()
	if clean.is_empty():
		return _err("empty code")
	var parts := clean.split("-", true)
	if parts.size() != 5:
		return _err("invalid format")
	var prefix: String = parts[0]
	var seed_hex: String = parts[1]
	var meta: String = parts[2]
	var build_part: String = parts[3]
	var chk: String = parts[4]
	if prefix != PREFIX:
		return _err("unsupported prefix")
	if chk.length() != 2 or not _is_hex(chk):
		return _err("invalid checksum format")
	var body := "%s-%s-%s-%s" % [prefix, seed_hex, meta, build_part]
	if _crc8_hex(body) != chk:
		return _err("checksum mismatch")
	if seed_hex.is_empty() or seed_hex.length() > 8 or not _is_hex(seed_hex):
		return _err("invalid seed")
	var seed_val := _parse_hex(seed_hex)

	if meta.length() < 2 or meta.length() > 3:
		return _err("invalid metadata")
	var prog_idx := PROGRAM_CODES.find(meta.substr(0, 1))
	if prog_idx < 0:
		return _err("invalid program code")
	var sec_char := meta.substr(1, 1)
	if sec_char < "0" or sec_char > "9":
		return _err("invalid security level")
	var sec := int(sec_char)
	if sec > SessionRules.MAX_SECURITY:
		return _err("security level out of range")
	var turbo := false
	if meta.length() == 3:
		if meta.substr(2, 1) != "T":
			return _err("invalid mode flag")
		turbo = true

	var exploits: Array = []
	if build_part != "NONE":
		if build_part.is_empty():
			return _err("empty build section")
		var tokens := build_part.split(".", true)
		if tokens.size() > Loadout.MAX_EXPLOITS:
			return _err("too many exploits")
		var seen_ids: Dictionary = {}
		for tok in tokens:
			var parsed := _decode_exploit_token(tok)
			if not parsed.get("ok", false):
				return _err(String(parsed.get("error", "invalid exploit")))
			var row: Dictionary = parsed["row"]
			for mid in [row["vector"], row["trigger"], row["payload"]]:
				if mid == &"":
					continue
				if seen_ids.has(mid):
					return _err("duplicate module id")
				seen_ids[mid] = true
			exploits.append(row)

	return {
		"ok": true,
		"error": "",
		"version": VERSION,
		"seed": seed_val,
		"program": ProgramTable.IDS[prog_idx],
		"sec": sec,
		"turbo": turbo,
		"exploits": exploits,
	}

static func _decode_exploit_token(tok: String) -> Dictionary:
	if tok.is_empty():
		return _err("empty exploit token")
	var pos := 0
	var fused := false
	var vid: StringName = &""
	var vrank := 0
	if tok.begins_with("F"):
		if tok.length() < 4:
			return _err("truncated fused token")
		var hex_id := tok.substr(1, 2)
		var rank_s := tok.substr(3, 1)
		if not _is_hex(hex_id) or not _is_digit(rank_s):
			return _err("malformed fused token")
		var r_idx := _parse_hex(hex_id)
		if r_idx < 0 or r_idx >= _recipes_cache.size():
			return _err("unknown fused recipe")
		var fm: Module = _recipes_cache[r_idx].fused
		vrank = int(rank_s)
		if vrank < 1 or vrank > fm.max_rank:
			return _err("invalid fused rank")
		vid = fm.id
		fused = true
		pos = 4
	else:
		if tok.length() < 3:
			return _err("truncated vector token")
		var hex_id := tok.substr(0, 2)
		var rank_s := tok.substr(2, 1)
		if not _is_hex(hex_id) or not _is_digit(rank_s):
			return _err("malformed vector token")
		var m_idx := _parse_hex(hex_id)
		if m_idx < 0 or m_idx >= _modules_cache.size():
			return _err("unknown vector module")
		var vm: Module = _modules_cache[m_idx]
		if vm.slot != Module.Slot.VECTOR:
			return _err("module is not a vector")
		vrank = int(rank_s)
		if vrank < 1 or vrank > vm.max_rank:
			return _err("invalid vector rank")
		vid = vm.id
		pos = 3

	var tid: StringName = &""
	var trank := 0
	if pos < tok.length() and tok.substr(pos, 1) == "T":
		if fused:
			return _err("fused exploit cannot hold trigger")
		if pos + 4 > tok.length():
			return _err("truncated trigger token")
		var t_hex := tok.substr(pos + 1, 2)
		var t_rank_s := tok.substr(pos + 3, 1)
		if not _is_hex(t_hex) or not _is_digit(t_rank_s):
			return _err("malformed trigger token")
		var t_idx := _parse_hex(t_hex)
		if t_idx < 0 or t_idx >= _modules_cache.size():
			return _err("unknown trigger module")
		var tm: Module = _modules_cache[t_idx]
		if tm.slot != Module.Slot.TRIGGER:
			return _err("module is not a trigger")
		trank = int(t_rank_s)
		if trank < 1 or trank > tm.max_rank:
			return _err("invalid trigger rank")
		tid = tm.id
		pos += 4

	var pid: StringName = &""
	var prank := 0
	if pos < tok.length() and tok.substr(pos, 1) == "P":
		if pos + 4 > tok.length():
			return _err("truncated payload token")
		var p_hex := tok.substr(pos + 1, 2)
		var p_rank_s := tok.substr(pos + 3, 1)
		if not _is_hex(p_hex) or not _is_digit(p_rank_s):
			return _err("malformed payload token")
		var p_idx := _parse_hex(p_hex)
		if p_idx < 0 or p_idx >= _modules_cache.size():
			return _err("unknown payload module")
		var pm: Module = _modules_cache[p_idx]
		if pm.slot != Module.Slot.PAYLOAD:
			return _err("module is not a payload")
		prank = int(p_rank_s)
		if prank < 1 or prank > pm.max_rank:
			return _err("invalid payload rank")
		pid = pm.id
		pos += 4

	if pos != tok.length():
		return _err("trailing characters in exploit token")

	return {
		"ok": true,
		"row": {
			"vector": vid,
			"vector_rank": vrank,
			"trigger": tid,
			"trigger_rank": trank,
			"payload": pid,
			"payload_rank": prank,
			"fused": fused,
		},
	}

## Sorted per-vector damage-share rows with largest-remainder percentages summing
## to 100% (or all 0% when total damage is zero) and ASCII bars `[██████░░░░] 62%`.
static func damage_breakdown(report: Array, bar_width: int = 10) -> Array:
	var w := maxi(1, bar_width)
	var max_raw := 0.0
	for entry in report:
		if entry is Dictionary:
			var d := _as_float(entry.get("damage", 0.0), 0.0)
			if d > max_raw:
				max_raw = d

	var by_name: Dictionary = {}
	var scaled_by_name: Dictionary = {}
	for entry in report:
		if not (entry is Dictionary):
			continue
		var vname := _as_str(entry.get("vector_name", ""), "")
		if vname.is_empty():
			vname = _as_str(entry.get("name", "?"), "?")
		var raw_dmg := _as_float(entry.get("damage", 0.0), 0.0)
		var dmg := raw_dmg if raw_dmg > 0.0 else 0.0
		var raw_dps := _as_float(entry.get("dps", 0.0), 0.0)
		var dps := raw_dps if raw_dps > 0.0 else 0.0
		var rank := _as_int(entry.get("rank", 1), 1)
		var kills := maxi(0, _as_int(entry.get("kills", 0), 0))
		var flips := maxi(0, _as_int(entry.get("flips", 0), 0))
		var contrib := (dmg / max_raw) if max_raw > 0.0 else 0.0
		if by_name.has(vname):
			var acc: Dictionary = by_name[vname]
			var merged_dmg := float(acc["damage"]) + dmg
			acc["damage"] = merged_dmg if is_finite(merged_dmg) else MAX_FINITE_DAMAGE
			var merged_dps := float(acc["dps"]) + dps
			acc["dps"] = merged_dps if is_finite(merged_dps) else MAX_FINITE_DAMAGE
			acc["kills"] = int(acc["kills"]) + kills
			acc["flips"] = int(acc["flips"]) + flips
			acc["rank"] = maxi(int(acc["rank"]), rank)
			scaled_by_name[vname] = float(scaled_by_name[vname]) + contrib
		else:
			by_name[vname] = {
				"vector_name": vname,
				"damage": dmg,
				"pct": 0,
				"ascii_bar": "",
				"rank": rank,
				"dps": dps,
				"kills": kills,
				"flips": flips,
			}
			scaled_by_name[vname] = contrib

	var rows: Array = []
	for k in by_name.keys():
		rows.append(by_name[k])
	_sort_damage_rows(rows, scaled_by_name)

	var total_scaled := 0.0
	for r in rows:
		total_scaled += float(scaled_by_name[String(r["vector_name"])])

	if total_scaled > 0.0:
		var remainders: Array = []
		var pct_sum := 0
		for i in rows.size():
			var sc := float(scaled_by_name[String(rows[i]["vector_name"])])
			var exact := sc / total_scaled * 100.0
			var base := floori(exact)
			rows[i]["pct"] = base
			pct_sum += base
			remainders.append({"idx": i, "rem": exact - float(base)})
		_sort_remainders(remainders, rows, scaled_by_name)
		var leftover := 100 - pct_sum
		for k in mini(leftover, remainders.size()):
			var idx: int = remainders[k]["idx"]
			rows[idx]["pct"] = int(rows[idx]["pct"]) + 1

	for r in rows:
		var pct: int = int(r["pct"])
		var filled := clampi(roundi(float(pct) / 100.0 * float(w)), 0, w)
		r["ascii_bar"] = "[%s%s] %d%%" % ["█".repeat(filled), "░".repeat(w - filled), pct]
	return rows

## Deterministic run archetype title derived from final build and sorted
## damage_breakdown() rows.
static func classify_archetype(build_summary: Dictionary, breakdown: Array = []) -> String:
	_ensure_tables()
	var exploits: Array = _as_array(build_summary.get("exploits", []))
	var program := ProgramTable.clean(_as_str(build_summary.get("program", "operator"), "operator"))
	var sec := clampi(_as_int(build_summary.get("sec", 0), 0), 0, SessionRules.MAX_SECURITY)
	var turbo := _as_bool(build_summary.get("turbo", false), false)

	var exploit_count := 0
	var fusion_count := 0
	var total_ranks := 0
	var botnet_score := 0
	var defense_score := 0
	var aoe_fork_score := 0
	var overclock_score := 0
	var offense_score := 0
	var has_fork_sig := false

	for i in mini(exploits.size(), Loadout.MAX_EXPLOITS):
		var entry = exploits[i]
		if not (entry is Dictionary):
			continue
		var vid := StringName(_as_str(entry.get("vector", ""), ""))
		if vid == &"":
			continue
		var is_fused := _recipe_idx_cache.has(vid)
		var v_max_rank := 5
		if is_fused:
			v_max_rank = _recipes_cache[_recipe_idx_cache[vid]].fused.max_rank
		elif _module_idx_cache.has(vid):
			var vm: Module = _modules_cache[_module_idx_cache[vid]]
			if vm.slot != Module.Slot.VECTOR:
				continue
			v_max_rank = vm.max_rank
		else:
			continue
		exploit_count += 1
		if is_fused:
			fusion_count += 1
		total_ranks += clampi(_as_int(entry.get("vector_rank", 1), 1), 1, v_max_rank)

		var tid := &""
		if not is_fused:
			var raw_tid := StringName(_as_str(entry.get("trigger", ""), ""))
			if raw_tid != &"" and _module_idx_cache.has(raw_tid):
				var tm: Module = _modules_cache[_module_idx_cache[raw_tid]]
				if tm.slot == Module.Slot.TRIGGER:
					tid = raw_tid
					total_ranks += clampi(_as_int(entry.get("trigger_rank", 1), 1), 1, tm.max_rank)

		var pid := &""
		var raw_pid := StringName(_as_str(entry.get("payload", ""), ""))
		if raw_pid != &"" and _module_idx_cache.has(raw_pid):
			var pm: Module = _modules_cache[_module_idx_cache[raw_pid]]
			if pm.slot == Module.Slot.PAYLOAD:
				pid = raw_pid
				total_ranks += clampi(_as_int(entry.get("payload_rank", 1), 1), 1, pm.max_rank)

		for mid in [vid, tid, pid]:
			if mid == &"":
				continue
			if mid in BOTNET_IDS:
				botnet_score += 1
			if mid in DEFENSE_IDS:
				defense_score += 1
			if mid in AOE_FORK_IDS:
				aoe_fork_score += 1
			if mid in FORK_SIGNATURE_IDS:
				has_fork_sig = true
			if mid in OVERCLOCK_IDS:
				overclock_score += 1
			if mid in OFFENSE_IDS:
				offense_score += 1

	if exploit_count == 0:
		return ARCH_CLEAN

	var total_flips := 0
	for r in breakdown:
		if r is Dictionary:
			total_flips += maxi(0, _as_int(r.get("flips", 0), 0))
	if not breakdown.is_empty() and breakdown[0] is Dictionary \
			and _as_int(breakdown[0].get("pct", 0), 0) >= 65:
		var top_name := _as_str(breakdown[0].get("vector_name", ""), "")
		var top_id: StringName = _display_to_id_cache.get(top_name, StringName(top_name))
		if top_id in BOTNET_IDS or top_id == &"chain":
			botnet_score += 1
		if top_id in DEFENSE_IDS:
			defense_score += 1
		if top_id in AOE_FORK_IDS:
			aoe_fork_score += 1
		if top_id in OVERCLOCK_IDS:
			overclock_score += 1
		if top_id in OFFENSE_IDS:
			offense_score += 1

	if fusion_count >= 2:
		return ARCH_FUSION
	if botnet_score >= 2 or (botnet_score >= 1 and (total_flips >= 10 or program == "virus")):
		return ARCH_SWARMLORD
	if defense_score >= 2 and defense_score >= offense_score:
		return ARCH_FIREWALL
	if aoe_fork_score >= 2 and (has_fork_sig or program == "ghost"):
		return ARCH_FORK_BOMB
	if offense_score >= 2 and defense_score == 0 \
			and (total_ranks >= 6 or sec >= 2 or fusion_count == 1 or program == "ghost"):
		return ARCH_GLASS_CANNON
	if overclock_score >= 2 or (overclock_score >= 1 and (turbo or total_ranks >= 4)) or turbo:
		return ARCH_OVERCLOCK
	return ARCH_CLEAN

static func _sort_damage_rows(rows: Array, scaled: Dictionary) -> void:
	for i in range(1, rows.size()):
		var cur: Dictionary = rows[i]
		var j := i - 1
		while j >= 0 and _damage_row_before(cur, rows[j], scaled):
			rows[j + 1] = rows[j]
			j -= 1
		rows[j + 1] = cur

static func _damage_row_before(a: Dictionary, b: Dictionary, scaled: Dictionary) -> bool:
	var sa := float(scaled[String(a["vector_name"])])
	var sb := float(scaled[String(b["vector_name"])])
	if sa != sb:
		return sa > sb
	return String(a["vector_name"]) < String(b["vector_name"])

static func _sort_remainders(rems: Array, rows: Array, scaled: Dictionary) -> void:
	for i in range(1, rems.size()):
		var cur: Dictionary = rems[i]
		var j := i - 1
		while j >= 0 and _remainder_before(cur, rems[j], rows, scaled):
			rems[j + 1] = rems[j]
			j -= 1
		rems[j + 1] = cur

static func _remainder_before(a: Dictionary, b: Dictionary, rows: Array, scaled: Dictionary) -> bool:
	var ra := float(a["rem"])
	var rb := float(b["rem"])
	if absf(ra - rb) > 1e-9:
		return ra > rb
	var row_a: Dictionary = rows[int(a["idx"])]
	var row_b: Dictionary = rows[int(b["idx"])]
	return _damage_row_before(row_a, row_b, scaled)

static func _as_int(v: Variant, fallback: int = 0) -> int:
	if typeof(v) == TYPE_INT:
		return int(v)
	if typeof(v) == TYPE_FLOAT and is_finite(float(v)):
		return int(v)
	return fallback

static func _as_float(v: Variant, fallback: float = 0.0) -> float:
	if typeof(v) == TYPE_FLOAT or typeof(v) == TYPE_INT:
		var f := float(v)
		return f if is_finite(f) else fallback
	return fallback

static func _as_str(v: Variant, fallback: String = "") -> String:
	if typeof(v) == TYPE_STRING or typeof(v) == TYPE_STRING_NAME:
		return String(v)
	return fallback

static func _as_bool(v: Variant, fallback: bool = false) -> bool:
	return bool(v) if typeof(v) == TYPE_BOOL else fallback

static func _as_array(v: Variant) -> Array:
	return v if v is Array else []

static func _crc8_hex(text: String) -> String:
	var crc := 0
	var bytes := text.to_utf8_buffer()
	for b in bytes:
		crc = (crc ^ int(b)) & 0xFF
		for _bit in 8:
			if (crc & 0x80) != 0:
				crc = ((crc << 1) ^ 0x07) & 0xFF
			else:
				crc = (crc << 1) & 0xFF
	return "%02X" % crc

static func _is_hex(s: String) -> bool:
	if s.is_empty():
		return false
	for i in s.length():
		if HEX_DIGITS.find(s.substr(i, 1)) < 0:
			return false
	return true

static func _is_digit(s: String) -> bool:
	return s.length() == 1 and s >= "0" and s <= "9"

static func _parse_hex(s: String) -> int:
	var val := 0
	for i in s.length():
		val = (val << 4) | HEX_DIGITS.find(s.substr(i, 1))
	return val

static func _err(reason: String) -> Dictionary:
	return {"ok": false, "error": reason}
