class_name ProgramTable extends RefCounted

## Sidegrades selected before connecting; the descriptor freezes the choice.
const IDS := ["operator", "ghost", "bulwark", "virus"]
const NAMES := ["OPERATOR", "GHOST", "BULWARK", "VIRUS"]
const SKILL_NAMES := ["OVERCLOCK", "PHASE BLINK", "KINETIC SLAM", "CORRUPT PULSE"]
const SKILL_COOLDOWNS := [8.0, 4.5, 7.0, 7.5]
const SKILL_DETAILS := [
	"2.5s surge: 1.6x exploit fire rate",
	"0.22s phase dash at 3.2x speed with brief iframes",
	"180px radial shockwave + knockback + 24 shield",
	"220px corruption wave + extends botnet life by 3s"]
const PASSIVE_DETAILS := [
	"+1 free reroll on run start, +10% XP gain",
	"+20% weapon damage while moving at speed",
	"reflects damage to nearby attackers while shielded",
	"+4 botnet cap + passive corruption aura (110px)"]
const DETAILS := [
	"packet() / OVERCLOCK surge / +1 reroll, +10% XP",
	"spike() / PHASE BLINK dash / +20% dmg moving (+20% spd, -20% hp)",
	"broadcast() / KINETIC SLAM shockwave / shield reflect (+25% hp, -15% spd)",
	"chain()+corrupt / CORRUPT PULSE wave / +4 botnet & aura (-20% dmg, -15% hp)"]
const VECTORS := [&"packet", &"spike", &"broadcast", &"chain"]

static func clean(value: Variant) -> String:
	return value if typeof(value) == TYPE_STRING and value in IDS else "operator"

static func index(value: Variant) -> int:
	return IDS.find(clean(value))

static func skill_name(id: String) -> String:
	return SKILL_NAMES[index(id)]

static func skill_cooldown(id: String) -> float:
	return SKILL_COOLDOWNS[index(id)]

static func apply_sheet(sheet: Dictionary, id: String) -> void:
	match id:
		"operator":
			sheet[&"xp_gain"] = float(sheet.get(&"xp_gain", 1.0)) + 0.10
		"ghost":
			sheet[&"clock_speed"] *= 1.20
			sheet[&"integrity"] *= 0.80
		"bulwark":
			sheet[&"clock_speed"] *= 0.85
			sheet[&"integrity"] *= 1.25
		"virus":
			sheet[&"integrity"] *= 0.85
