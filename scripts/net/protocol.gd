class_name Protocol extends RefCounted

## The wire codec, PURE: bytes in, validated primitives out, and nothing else.
## No socket, no peer, no counters — the transport owns those. Every decode
## validates the envelope before it reads a body byte, and every body field is
## bounds-checked here so the simulation never sees a value it must clamp.
##
## Envelope, little-endian, 14 bytes:
##   u8  protocol version     refused unless == SessionRules.PROTOCOL
##   u8  message kind         refused unless a Message value
##   i32 session id           refused unless it matches the context
##                            (the lobby handshake HELLO/WELCOME/START is exempt)
##   i32 tick                 message-specific window, see valid_tick
##   i32 body length          refused unless it equals the bytes that follow
##
## INPUT body, 20 bytes fixed: move (two f32), card, target, offer (three i32).
## RELAY body: u8 count, then count records of slot u8 + tick i32 + the 20-byte
## input, then u8 count and that many checksum reports of slot u8 + tick i32 +
## hash i64. CHECKSUM body: hash i64. SNAPSHOT body: the snapshot bytes.
## Control bodies are var_to_bytes of a primitive Dictionary, decoded with
## bytes_to_var — never the object-constructing variant — and shape-checked
## per kind.

enum Message { HELLO, WELCOME, START, INPUT, RELAY, CHECKSUM, RESYNC, SNAPSHOT,
	ABSENT, PRESENT, LEAVE, END_CANDIDATE, END_CHECK, END, PING, PONG, REFUSED }

const ENVELOPE := 14
const INPUT_BODY := 29            # move f32 x2, aim f32 x2, card, target, offer i32, flags u8
const RELAY_RECORD := 34          # slot u8 + tick i32 + INPUT_BODY
const RELAY_CHECKSUM := 13        # slot u8 + tick i32 + hash i64
const RELAY_MAX_RECORDS := 255
## Magic header ("RKZ1" little-endian u32) for ZSTD-compressed SNAPSHOT wire
## payloads, followed by an unsigned 32-bit LE uncompressed length <= SNAPSHOT_MAX.
const SNAPSHOT_ZSTD_MAGIC := 0x315A4B52
const SNAPSHOT_ZSTD_HEADER := 8
const SNAPSHOT_COMPRESS_MIN := 64

## How far past the last announced tick a boundary must sit: delay plus a
## margin so every correct peer can still reach it in order.
const BOUNDARY_MARGIN := 3

# ------------------------------------------------------------- envelope ---

static func encode(kind: int, session_id: int, tick: int,
		body: PackedByteArray) -> PackedByteArray:
	var b := StreamPeerBuffer.new()
	b.big_endian = false
	b.put_u8(SessionRules.PROTOCOL)
	b.put_u8(kind)
	# The session id is the host's `randi() | 1`, which fills the full unsigned
	# 32-bit range. It MUST round-trip through get_u32, not get_32: a session id
	# with the high bit set decodes negative under get_32 and never equals the
	# unsigned value the run compares against, so every INPUT and RELAY is
	# refused and the game freezes at the opening tick — sound but no motion.
	# Same bytes on the wire either way, so this is not a format change.
	b.put_u32(session_id)
	b.put_32(tick)
	b.put_32(body.size())
	b.put_data(body)
	return b.data_array

## The envelope of `bytes`, or {} when it is malformed or foreign. `context` is
## {session_id}; the lobby handshake (HELLO, WELCOME, START) is exempt from
## the session check because a fresh joiner has no confirmed session yet — it
## learns and re-validates its session id from these very messages.
static func decode_envelope(bytes: PackedByteArray, context: Dictionary) -> Dictionary:
	if bytes.size() < ENVELOPE:
		return {}
	var b := StreamPeerBuffer.new()
	b.big_endian = false
	b.data_array = bytes
	var proto := b.get_u8()
	var kind := b.get_u8()
	var session_id := b.get_u32()   # unsigned: see encode()
	var tick := b.get_32()
	var body_len := b.get_32()
	if proto != SessionRules.PROTOCOL:
		return {}
	if kind < 0 or kind >= Message.size():
		return {}
	if body_len < 0 or body_len != bytes.size() - ENVELOPE:
		return {}
	# HELLO, WELCOME, START and REFUSED are handshake/link-level messages,
	# exchanged before (or instead of) a confirmed session, so they are exempt
	# from the session check. A client learns its session id FROM the WELCOME
	# in its inbox, and applies it a step later — so a START that arrives in
	# the same poll batch as its WELCOME would otherwise be measured against
	# session id 0 and silently refused, the whole run failing to start. And a
	# REFUSED sent at session 0 (the host refusing a joiner, like WELCOME) to
	# a client that already knows its session would be dropped the same way —
	# the refusal is the reply to a HELLO it may never have had answered.
	# Bodies are re-validated against the established session where it matters.
	if kind != Message.HELLO and kind != Message.WELCOME and kind != Message.START \
			and kind != Message.REFUSED and session_id != int(context.get("session_id", -1)):
		return {}
	return {"kind": kind, "session_id": session_id, "tick": tick,
		"body": bytes.slice(ENVELOPE)}

## Three DISTINCT tick windows, by message. `context` carries executed, delay
## and the announced boundary (-1 when none):
##   input     INPUT, RELAY records   — [executed, executed + RING), or, while a
##             boundary is announced, [boundary + 1, boundary + 1 + RING)
##   retained  CHECKSUM               — [executed - RING, executed + RING): a
##             report for a tick this peer has not reached yet is kept and
##             compared once it has, so a slightly-behind peer drops nothing
##   boundary  RESYNC, END_CHECK      — [executed + delay + margin, executed + RING]
## Everything else carries its tick for information and is not windowed here.
static func valid_tick(kind: int, tick: int, context: Dictionary) -> bool:
	var executed := int(context.get("executed", 0))
	var delay := int(context.get("delay", 0))
	var boundary := int(context.get("boundary", -1))
	match kind:
		Message.INPUT, Message.RELAY:
			if boundary >= 0:
				if bool(context.get("reconnecting", false)):
					return tick >= boundary + 1 and tick < boundary + 1 + Lockstep.RING
				# A live peer still needs [executed, boundary] to advance to the
				# boundary and feed the host's snapshot window, while also
				# accepting (boundary, boundary + RING) for post-restore hold.
				var lo := mini(executed, boundary + 1)
				return tick >= lo and tick < boundary + 1 + Lockstep.RING
			return tick >= executed and tick < executed + Lockstep.RING
		Message.CHECKSUM:
			return tick >= executed - Lockstep.RING and tick < executed + Lockstep.RING
		Message.RESYNC, Message.END_CHECK:
			# The host schedules boundaries at host.executed + delay + BOUNDARY_MARGIN,
			# which guarantees the boundary sits in every live client's future even if
			# the client has advanced up to `delay + 1` ticks while the message was in
			# flight. The receiver therefore requires [executed, executed + RING], not
			# its own scheduling margin on top.
			return tick >= executed and tick <= executed + Lockstep.RING
	return true

# ---------------------------------------------------------------- input ---

static func encode_input(session_id: int, tick: int, move: Vector2, card: int,
		target: int, offer: int, aim: Vector2 = Vector2.ZERO, flags: int = 0) -> PackedByteArray:
	var b := StreamPeerBuffer.new()
	b.big_endian = false
	_put_record(b, move, card, target, offer, aim, flags)
	return encode(Message.INPUT, session_id, tick, b.data_array)

static func _put_record(b: StreamPeerBuffer, move: Vector2, card: int, target: int,
		offer: int, aim: Vector2, flags: int = 0) -> void:
	b.put_float(move.x)
	b.put_float(move.y)
	b.put_float(aim.x)
	b.put_float(aim.y)
	b.put_32(card)
	b.put_32(target)
	b.put_32(offer)
	b.put_u8(flags & 0xFF)

static func _get_record(b: StreamPeerBuffer) -> Dictionary:
	var x := b.get_float()
	var y := b.get_float()
	var ax := b.get_float()
	var ay := b.get_float()
	return {"move": Vector2(x, y), "aim": Vector2(ax, ay), "card": b.get_32(),
		"target": b.get_32(), "offer": b.get_32(), "flags": b.get_u8()}

## The record in an INPUT body, or {} for a wrong-sized body. Field VALUES are
## returned verbatim — sanitation is the run's job at application.
static func decode_input(body: PackedByteArray) -> Dictionary:
	if body.size() != INPUT_BODY:
		return {}
	var b := StreamPeerBuffer.new()
	b.big_endian = false
	b.data_array = body
	return _get_record(b)

# ---------------------------------------------------------------- relay ---

## records: Array of [slot, tick, move, card, target, offer, aim, flags];
## checksums: Array of [slot, tick, hash].
static func encode_relay(session_id: int, tick: int, records: Array,
		checksums: Array) -> PackedByteArray:
	var b := StreamPeerBuffer.new()
	b.big_endian = false
	var n := mini(records.size(), RELAY_MAX_RECORDS)
	b.put_u8(n)
	for k in n:
		var r: Array = records[k]
		b.put_u8(int(r[0]))
		b.put_32(int(r[1]))
		_put_record(b, r[2], int(r[3]), int(r[4]), int(r[5]),
			r[6] if r.size() > 6 else Vector2.ZERO,
			int(r[7]) if r.size() > 7 else 0)
	var m := mini(checksums.size(), RELAY_MAX_RECORDS)
	b.put_u8(m)
	for k in m:
		var c: Array = checksums[k]
		b.put_u8(int(c[0]))
		b.put_32(int(c[1]))
		b.put_64(int(c[2]))
	return encode(Message.RELAY, session_id, tick, b.data_array)

## {records: [...], checksums: [...]} or {} when the body's declared counts do
## not match its length or a slot is out of range.
static func decode_relay(body: PackedByteArray) -> Dictionary:
	if body.size() < 2:
		return {}
	var b := StreamPeerBuffer.new()
	b.big_endian = false
	b.data_array = body
	var n := b.get_u8()
	if body.size() < 1 + n * RELAY_RECORD + 1:
		return {}
	var records := []
	for k in n:
		var slot := b.get_u8()
		var tick := b.get_32()
		var rec := _get_record(b)
		if slot >= SessionRules.MAX_PLAYERS:
			return {}
		records.append([slot, tick, rec["move"], rec["card"], rec["target"],
			rec["offer"], rec["aim"], rec["flags"]])
	var m := b.get_u8()
	if body.size() != 1 + n * RELAY_RECORD + 1 + m * RELAY_CHECKSUM:
		return {}
	var checksums := []
	for k in m:
		var slot := b.get_u8()
		var tick := b.get_32()
		var h := b.get_64()
		if slot >= SessionRules.MAX_PLAYERS:
			return {}
		checksums.append([slot, tick, h])
	return {"records": records, "checksums": checksums}

# ------------------------------------------------------------- checksum ---

static func encode_checksum(session_id: int, tick: int, hash_value: int) -> PackedByteArray:
	var b := StreamPeerBuffer.new()
	b.big_endian = false
	b.put_64(hash_value)
	return encode(Message.CHECKSUM, session_id, tick, b.data_array)

static func decode_checksum(body: PackedByteArray) -> Dictionary:
	if body.size() != 8:
		return {}
	var b := StreamPeerBuffer.new()
	b.big_endian = false
	b.data_array = body
	return {"hash": b.get_64()}

# ------------------------------------------------------------- snapshot ---

static func encode_snapshot(session_id: int, tick: int, bytes: PackedByteArray) -> PackedByteArray:
	var payload := bytes
	if bytes.size() >= SNAPSHOT_COMPRESS_MIN and bytes.size() <= SessionRules.SNAPSHOT_MAX:
		var compressed := bytes.compress(FileAccess.COMPRESSION_ZSTD)
		if not compressed.is_empty() and SNAPSHOT_ZSTD_HEADER + compressed.size() < bytes.size():
			var b := StreamPeerBuffer.new()
			b.big_endian = false
			b.put_u32(SNAPSHOT_ZSTD_MAGIC)
			b.put_u32(bytes.size())
			b.put_data(compressed)
			payload = b.data_array
	return encode(Message.SNAPSHOT, session_id, tick, payload)

## Decode a SNAPSHOT wire body (ZSTD-framed or raw), enforcing SNAPSHOT_MAX
## before any decompression allocation. Returns empty on any violation.
static func decode_snapshot(body: PackedByteArray) -> PackedByteArray:
	if body.is_empty() or body.size() > SessionRules.SNAPSHOT_MAX:
		return PackedByteArray()
	if body.size() >= SNAPSHOT_ZSTD_HEADER \
			and body[0] == 0x52 and body[1] == 0x4B \
			and body[2] == 0x5A and body[3] == 0x31:
		var b := StreamPeerBuffer.new()
		b.big_endian = false
		b.data_array = body.slice(4, SNAPSHOT_ZSTD_HEADER)
		var raw_size := b.get_u32()
		if raw_size <= 0 or raw_size > SessionRules.SNAPSHOT_MAX:
			return PackedByteArray()
		var comp := body.slice(SNAPSHOT_ZSTD_HEADER)
		if comp.is_empty():
			return PackedByteArray()
		var out := comp.decompress(raw_size, FileAccess.COMPRESSION_ZSTD)
		if out.size() != raw_size:
			return PackedByteArray()
		return out
	return body

# -------------------------------------------------------------- control ---

static func encode_control(kind: int, session_id: int, tick: int,
		body: Dictionary) -> PackedByteArray:
	return encode(kind, session_id, tick, var_to_bytes(body))

## The validated body of a control message, with "kind" and "tick" added, or
## {} on any violation. Bodies are decoded with bytes_to_var only, bounded by
## CONTROL_MAX, and shape-checked per kind; a field the shape does not name is
## dropped rather than passed through.
static func decode_control(kind: int, tick: int, body: PackedByteArray) -> Dictionary:
	if body.size() > SessionRules.CONTROL_MAX:
		return {}
	var raw = bytes_to_var(body)
	if typeof(raw) != TYPE_DICTIONARY:
		return {}
	var out := {}
	match kind:
		Message.HELLO:
			if _int(raw.get("protocol", -1), -1) != SessionRules.PROTOCOL:
				return {}
			var name = raw.get("name", "")
			if typeof(name) != TYPE_STRING or name.length() > SessionRules.NAME_MAX:
				return {}
			var slot := _int(raw.get("slot", -1), -2)
			if slot < -1 or slot >= SessionRules.MAX_PLAYERS:
				return {}
			var version = raw.get("version", "")
			if typeof(version) != TYPE_STRING or version.length() > SessionRules.VERSION_MAX:
				return {}
			out = {"protocol": SessionRules.PROTOCOL, "name": name,
				"session_id": _int(raw.get("session_id", 0), 0), "slot": slot,
				"counters": SaveGame.sanitise_session_counters(raw.get("counters", null)),
				"program": ProgramTable.clean(raw.get("program", "operator")),
				"version": version}
		Message.WELCOME, Message.START:
			var desc := NetworkSession.validate_descriptor(raw.get("descriptor", null))
			if desc.is_empty():
				return {}
			var slot := _int(raw.get("slot", -1), -2)
			if slot < -1 or slot >= SessionRules.MAX_PLAYERS:
				return {}
			out = {"descriptor": desc, "slot": slot}
		Message.RESYNC:
			out = {"clears_end": bool(raw.get("clears_end", false))}
		Message.ABSENT, Message.PRESENT, Message.LEAVE:
			var slot := _int(raw.get("slot", -1), -1)
			if slot < 0 or slot >= SessionRules.MAX_PLAYERS:
				return {}
			out = {"slot": slot}
		Message.END_CANDIDATE, Message.END:
			var outcome := _int(raw.get("outcome", -1), -1)
			if outcome < 0 or outcome >= NetworkSession.Outcome.size():
				return {}
			out = {"outcome": outcome, "hash": _int(raw.get("hash", 0), 0)}
		Message.END_CHECK:
			out = {}
		Message.PING, Message.PONG:
			var t := _int(raw.get("t", 0), -1)
			if t < 0:
				return {}
			out = {"t": t}
		Message.REFUSED:
			var reason = raw.get("reason", "")
			if typeof(reason) != TYPE_STRING \
					or reason.length() > SessionRules.REFUSED_REASON_MAX:
				return {}
			var build = raw.get("build", "")
			if typeof(build) != TYPE_STRING or build.length() > SessionRules.VERSION_MAX:
				return {}
			out = {"reason": reason, "build": build}
		_:
			return {}
	out["kind"] = kind
	out["tick"] = tick
	return out

static func _int(v, fallback: int = -1) -> int:
	if typeof(v) == TYPE_INT:
		return int(v)
	if typeof(v) == TYPE_FLOAT:
		var f := float(v)
		return int(f) if is_finite(f) else fallback
	return fallback
