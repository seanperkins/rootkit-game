class_name InputPrompts extends RefCounted

## Which device the player last touched, and what to call its buttons.
##
## Presentation only, and pure: no scene tree, no engine singleton. A caller
## passes the joypad's name in, so every rule here runs headless with a
## synthetic event and a made-up name.
##
## Labels are ASCII. The repo ships no font file, so a PlayStation face symbol
## would depend on whatever the OS monospace face happens to cover.

enum DeviceKind { KB_MOUSE, XBOX, PLAYSTATION, GENERIC }

## A stick at rest still reports small values, and an optical mouse on a desk
## still reports a pixel now and then. Neither is the player changing device.
const STICK_THRESHOLD := 0.5
const MOUSE_THRESHOLD_SQ := 9.0

## action -> label per DeviceKind, in enum order [KB, XBOX, PLAYSTATION, GENERIC].
##
## Every entry names a real project.godot binding, and test_input_prompts checks
## them against the InputMap (aim excepted): change a binding and its label
## together. accept is the `confirm` action and move is the four move_* actions.
## reroll and banish sit on the analog triggers, so their pad events are joypad
## MOTION, not buttons.
##
## GENERIC uses positions, not letters: an unrecognised pad may print A on the
## right-hand button.
const LABELS := {
	&"skill":  ["SPACE/SHIFT", "LB/RB", "L1/R1", "L1/R1"],
	&"accept": ["ENTER", "A", "CROSS", "SOUTH"],
	&"cancel": ["ESC", "B", "CIRCLE", "EAST"],
	&"reroll": ["F", "LT", "L2", "L2"],
	&"banish": ["X", "RT", "R2", "R2"],
	&"peek":   ["TAB", "VIEW", "CREATE", "SELECT"],
	&"radar":  ["M", "R3", "R3", "R3"],
	&"pause":  ["ESC", "MENU", "OPTIONS", "START"],
	&"move":   ["WASD", "L-STICK", "L-STICK", "L-STICK"],
	&"aim":    ["MOUSE", "R-STICK", "R-STICK", "R-STICK"],
}

## The tracker. Static so the choice survives the menu <-> run scene swap.
static var _device: int = DeviceKind.KB_MOUSE

static func device() -> int:
	return _device

static func reset(kind: int = DeviceKind.KB_MOUSE) -> void:
	_device = kind

## Feed every input event through here. Returns true when the device changed,
## which is the only time a label needs rewriting. `joy_name` matters only for
## joypad events: pass Input.get_joy_name(event.device) for those.
static func observe(event: InputEvent, joy_name: String = "") -> bool:
	var kind := classify_event(event, joy_name)
	if kind < 0 or kind == _device:
		return false
	_device = kind
	return true

## Whether a caller needs to look up a joypad name for this event.
static func is_joy_event(event: InputEvent) -> bool:
	return event is InputEventJoypadButton or event is InputEventJoypadMotion

## The DeviceKind an event speaks for, or -1 when it says nothing: releases,
## echoes, stick noise, mouse jitter and synthetic actions.
static func classify_event(event: InputEvent, joy_name: String = "") -> int:
	if event is InputEventKey:
		var key := event as InputEventKey
		return DeviceKind.KB_MOUSE if key.pressed and not key.echo else -1
	if event is InputEventMouseButton:
		return DeviceKind.KB_MOUSE if (event as InputEventMouseButton).pressed else -1
	if event is InputEventMouseMotion:
		var moved := (event as InputEventMouseMotion).relative.length_squared()
		return DeviceKind.KB_MOUSE if moved >= MOUSE_THRESHOLD_SQ else -1
	if event is InputEventJoypadButton:
		return classify_joy_name(joy_name) \
			if (event as InputEventJoypadButton).pressed else -1
	if event is InputEventJoypadMotion:
		var value := (event as InputEventJoypadMotion).axis_value
		return classify_joy_name(joy_name) if absf(value) >= STICK_THRESHOLD else -1
	return -1

## Xbox is tested first: "Xbox Wireless Controller" also contains the bare
## "wireless controller" a DualShock 4 reports on some platforms.
static func classify_joy_name(joy_name: String) -> int:
	var n := joy_name.to_lower()
	for needle in ["xbox", "x-box", "xinput", "x360"]:
		if n.contains(needle):
			return DeviceKind.XBOX
	for needle in ["playstation", "dualsense", "dualshock", "sony",
			"ps3", "ps4", "ps5"]:
		if n.contains(needle):
			return DeviceKind.PLAYSTATION
	if n == "wireless controller":
		return DeviceKind.PLAYSTATION
	return DeviceKind.GENERIC

static func is_gamepad(kind: int = -1) -> bool:
	return _resolve(kind) != DeviceKind.KB_MOUSE

## "SPACE/SHIFT", "LB/RB"... for `kind`, or the tracked device when omitted.
## An unknown action is "", never an error.
static func label(action: StringName, kind: int = -1) -> String:
	if not LABELS.has(action):
		return ""
	return LABELS[action][_resolve(kind)]

## "[ESC] back" — the bracketed form every footer uses.
static func hint(action: StringName, verb: String, kind: int = -1) -> String:
	var key := label(action, kind)
	return "" if key == "" else "[%s] %s" % [key, verb]

## Several hints on one line: footer([[&"accept", "select"], [&"cancel", "back"]]).
static func footer(pairs: Array, kind: int = -1) -> String:
	var parts := PackedStringArray()
	for pair in pairs:
		var part := hint(pair[0], pair[1], kind)
		if part != "":
			parts.append(part)
	return "   ".join(parts)

static func _resolve(kind: int) -> int:
	var k := _device if kind < 0 else kind
	return k if k >= 0 and k <= DeviceKind.GENERIC else DeviceKind.GENERIC
