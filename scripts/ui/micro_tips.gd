class_name MicroTips extends RefCounted

## First-run micro-tips: a pure registry, one line of text each.
##
## Which tips have been seen is SaveGame's ("seen_tips"); this class never reads
## or writes the save. A caller passes the seen list in, so a suite can drive it
## with no file on disk.
##
## Body text names no button on purpose: the device can change mid-run, and a
## tip that wants a prompt formats it with InputPrompts beside this text.

## Display order: the order a first run meets them in.
const IDS: Array[StringName] = [
	&"bare_weapon", &"draft_basics", &"corruption_flip", &"fusion_ready",
	&"boss_objective",
]

const _TIPS := {
	&"bare_weapon": {"title": "BARE WEAPON",
		"body": "A bare vector fires by itself. Keep moving and collect shards to level."},
	&"draft_basics": {"title": "DRAFT",
		"body": "Pick one card: a vector fires, a trigger says when, a payload says what."},
	&"corruption_flip": {"title": "CORRUPTION",
		"body": "Corrupt an enemy past its limit and it flips to fight for your botnet."},
	&"fusion_ready": {"title": "FUSION READY",
		"body": "A recipe's three modules at rank 3 on one row can fuse into a new weapon."},
	&"boss_objective": {"title": "BOSS",
		"body": "Destroy the boss, then reach the teleporter before the subnet collapses."},
}

static func has(id: StringName) -> bool:
	return _TIPS.has(id)

static func title(id: StringName) -> String:
	return _TIPS[id]["title"] if _TIPS.has(id) else ""

static func body(id: StringName) -> String:
	return _TIPS[id]["body"] if _TIPS.has(id) else ""

## `seen` holds Strings (the save's form) or StringNames.
static func is_unseen(id: StringName, seen: Array) -> bool:
	return has(id) and not (String(id) in seen) and not (id in seen)

static func unseen(seen: Array) -> Array[StringName]:
	var out: Array[StringName] = []
	for id in IDS:
		if is_unseen(id, seen):
			out.append(id)
	return out
