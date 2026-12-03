class_name NetworkSession extends RefCounted

## The immutable session descriptor and this peer's place in it.
##
## PURE, like the build layer: no scene tree, no engine singleton beyond
## RefCounted. It holds the frozen facts every peer must agree on — protocol,
## session id, seed, input delay, choice timeout, and the roster of players with
## their derived-from counters — plus which slot this process drives.
##
## The descriptor is the SINGLE source the simulation derives itself from. Two
## peers that validate the same raw descriptor to the same bytes will seed every
## RNG the same way and compile every player's starting build the same way. That
## is the whole basis of lockstep: identical starting state, then identical
## inputs, then identical simulation.
##
## Later tasks add the roster machinery, recovery boundaries, and ending
## barriers. This task establishes the descriptor and its hostile-safe
## validation.

enum Role { SOLO, HOST, CLIENT }

## protocol, session_id, seed, delay, choice_timeout, roster, version. Frozen
## after START; never mutated in place by the simulation.
var descriptor: Dictionary = {}

## Which roster slot this process's local input drives.
var local_slot: int = 0

var role: int = Role.SOLO

## The session's input ring. The run constructs it and binds it here so the
## transport can submit records and checksum reports without holding a node.
var lockstep: Lockstep = null

## True once START has been sent or received: the roster is frozen and a new
## participant is refused; only a reconnect to an existing slot is accepted.
var started := false

## Control messages the transport has decoded and validated, oldest first, as
## {kind, body, peer}. The lobby and the run drain this; the transport never
## calls into either — it delivers here and stops.
var inbox: Array = []

## Deliver one validated control message. Pure: no branching on the transport,
## no callbacks out.
func receive(kind: int, body: Dictionary, peer: int) -> void:
	inbox.append({"kind": kind, "body": body, "peer": peer})

## Whether a HELLO may be accepted: any HELLO before START; after START only a
## reconnect naming this session and a slot the roster already holds. The
## transport asks this before the message reaches the inbox, so a refused
## joiner never gets a slot.
func accepts_hello(body: Dictionary) -> bool:
	if not started:
		return true
	if int(body.get("session_id", -1)) != int(descriptor.get("session_id", -2)):
		return false
	return not profile(int(body.get("slot", -1))).is_empty()

# ---------------------------------------------------------------- recovery ---
#
# One shape: the host names a reachable FUTURE tick; peers that receive a
# snapshot restore to the state after it and resume at the next tick; correct
# peers keep going. Only one RESYNC boundary executes at a time — a later
# repair queues behind it rather than overwriting it. Three desyncs in a
# session end it, with every offending tick recorded for the diagnostic.

const MAX_DESYNCS := 3

## The announced boundary tick, or -1 when none is active.
var resync_tick := -1
## Slots the host will send the snapshot to (those whose report disagreed).
var resync_targets: PackedInt32Array = PackedInt32Array()
## True once the host has serialised for the active boundary.
var resync_sent := false
## A boundary requested while another was active: applied when it clears.
var queued_resync := -1
var queued_targets: PackedInt32Array = PackedInt32Array()
## Every checksum tick at which the session diverged, and the verdict.
var desync_ticks: PackedInt32Array = PackedInt32Array()
var terminated := false

## Record a divergence at `tick`. Returns true when this was the third and the
## session is over.
func record_desync(tick: int) -> bool:
	desync_ticks.append(tick)
	if desync_ticks.size() >= MAX_DESYNCS:
		terminated = true
	return terminated

## Announce (or queue) a boundary. Returns true when it became the active one.
func announce_resync(tick: int, targets: PackedInt32Array = PackedInt32Array()) -> bool:
	if resync_tick >= 0:
		if tick > resync_tick and queued_resync < 0:
			queued_resync = tick
			queued_targets = targets
		return false
	resync_tick = tick
	resync_targets = targets
	resync_sent = false
	return true

## The active boundary is done; a queued repair becomes active.
func clear_resync() -> void:
	resync_tick = -1
	resync_targets = PackedInt32Array()
	resync_sent = false
	if queued_resync >= 0:
		var t := queued_resync
		var tg := queued_targets
		queued_resync = -1
		queued_targets = PackedInt32Array()
		announce_resync(t, tg)

func recovering() -> bool:
	return resync_tick >= 0

# ----------------------------------------------------------------- ending ---
#
# A run in a session ends only on the host's reliable END. A peer that sees a
# terminal state — nobody LIVE, or the campaign won — has a CANDIDATE, not
# permission. The host names a future check tick C; every PRESENT peer,
# DEAD spectators included and ABSENT ones alone excluded, reaches C and
# reports (C, hash, outcome); the host confirms when every report agrees with
# its own terminal one, and otherwise repairs the disagreeing peers at a fresh
# future RESYNC and checks again.

enum Outcome { NONE, LOSS, WIN, TERMINATED }

## The active check tick C, or -1.
var end_check_tick := -1
## slot -> [hash, outcome] for the active check.
var end_reports: Dictionary = {}
## This peer's own terminal outcome, NONE while nonterminal.
var end_outcome := Outcome.NONE
## Host: a candidate exists (its own or a client's) and no check is open yet.
var end_candidate_pending := false
## This peer has reported for the active check; the report it made.
var end_reported := false
var end_report: Array = []
## END has been sent or received: the run is over.
var ended := false

func open_end_check(c: int) -> void:
	end_check_tick = c
	end_reports = {}
	end_reported = false
	end_report = []

func clear_end_check() -> void:
	end_check_tick = -1
	end_reports = {}
	end_reported = false
	end_report = []

## The narrow cancellation a LIVE return needs: clear a NO-LIVE barrier and its
## collected reports. A campaign-win barrier is never cancelled — a win stands.
func cancel_no_live_check() -> bool:
	if end_check_tick < 0 or end_outcome == Outcome.WIN:
		return false
	clear_end_check()
	end_candidate_pending = false
	end_outcome = Outcome.NONE
	return true

# ---------------------------------------------------------- parking, return ---
#
# A peer the transport reports gone is PARKED: the host names the first tick
# it holds no record from that slot, every peer applies ABSENT there, and the
# slot is inert until its controller comes back. A return is a recovery with
# a roster change: the host names a boundary R, everyone applies PRESENT after
# consuming R, and the returnee restores to the state after R. Whether the
# slot comes back LIVE or DEAD is decided by the health it parked with.

## Client: this peer lost the host and is re-introducing itself. The world
## holds and nothing is sampled until the host's snapshot lands.
var reconnecting := false
## Host: the one return in flight, {slot, peer, tick}, or empty.
var reconnect: Dictionary = {}
## Host-only latch: a positive-health return was accepted while no slot was
## LIVE — [slot, tick]. While it holds, no-LIVE candidates are refused and a
## no-LIVE ending is never opened; a campaign win still is.
var pending_live_return: Array = []
## Host: the tick the last PRESENT applied at. A no-LIVE candidate for a tick
## at or before it is stale — PRESENT(T) applies after T is consumed.
var last_present_tick := -1
## slot -> the tick it last parked at, on every peer.
var absent_ticks: Dictionary = {}

func latched() -> bool:
	return not pending_live_return.is_empty()

func clear_latch() -> void:
	pending_live_return = []

# ------------------------------------------------------------------- lobby ---
#
# Before START the roster is MUTABLE and lives here as `lobby_rows`, ordered by
# slot. The host assigns slots and freezes the descriptor at START; a client
# holds whatever WELCOME last told it. All of it is pure: the transport
# delivers messages to `inbox`, the lobby screen drains them and calls these.

## Mutable roster rows {slot, name, counters}, slot-ordered, valid before START.
var lobby_rows: Array = []
## peer id -> slot, for the host's bookkeeping of who holds what.
var peer_slots: Dictionary = {}
## The session parameters the host will freeze into the descriptor.
var lobby_session_id := 0
var lobby_seed := 0
var lobby_delay := SessionRules.DEFAULT_DELAY
var lobby_timeout := SessionRules.CHOICE_TIMEOUT_TICKS
## The build version this peer is running — the tag stamped into
## application/config/version ("dev" in editor builds). The host freezes it
## into the descriptor so every peer inherits it; a HELLO naming a different
## value is refused before it gets a slot.
var lobby_version := ""
var lobby_turbo: bool = false
var lobby_security: int = 0
## Host's measured worst-case lobby RTT across connected peers in ms (0 when
## unmeasured). When positive, lobby_descriptor() raises the starting delay so
## 2-player WAN/relayed links are not starved by a roster-scaled floor.
var lobby_rtt_ms := 0

## Open a lobby as host: this profile takes slot 0.
static func host_lobby(profile: Dictionary, session_id: int, seed_value: int,
		delay: int = SessionRules.DEFAULT_DELAY,
		timeout: int = SessionRules.CHOICE_TIMEOUT_TICKS,
		version: String = "", turbo: bool = false,
		security_level: int = 0) -> NetworkSession:
	var s := NetworkSession.new()
	s.role = Role.HOST
	s.local_slot = 0
	s.lobby_session_id = session_id
	s.lobby_seed = int(seed_value)
	s.lobby_delay = clampi(delay, 0, SessionRules.DEFAULT_DELAY + 4)
	s.lobby_timeout = maxi(0, timeout)
	s.lobby_version = version
	s.lobby_turbo = turbo
	s.lobby_security = clampi(security_level, 0, SessionRules.MAX_SECURITY)
	s.lobby_rows = [_sanitise_profile(profile, 0)]
	return s

## Open a lobby as a client: no slot until WELCOME assigns one.
static func client_lobby(version: String = "") -> NetworkSession:
	var s := NetworkSession.new()
	s.role = Role.CLIENT
	s.local_slot = -1
	s.lobby_version = version
	return s

## The lowest free slot, or -1 when the lobby is full or START has passed.
func free_slot() -> int:
	if started:
		return -1
	for s in SessionRules.MAX_PLAYERS:
		if profile_row(s).is_empty():
			return s
	return -1

func profile_row(slot: int) -> Dictionary:
	for row in lobby_rows:
		if int(row["slot"]) == slot:
			return row
	return {}

## Host: admit a HELLO from `peer`. A fresh joiner before START takes the
## lowest free slot; after START only a reconnect naming this session and an
## existing slot is admitted, and it does not replace that slot's name or
## counters. Returns the slot, or -1 when refused, or ADMIT_VERSION_MISMATCH
## when the HELLO names a different build than this host runs.
const ADMIT_VERSION_MISMATCH := -2

func admit(hello: Dictionary, peer: int) -> int:
	if hello.get("version", "") != lobby_version:
		return ADMIT_VERSION_MISMATCH
	if started:
		if int(hello.get("session_id", -1)) != int(descriptor.get("session_id", -2)):
			return -1
		var want := int(hello.get("slot", -1))
		if want == local_slot or profile(want).is_empty():
			return -1
		peer_slots[peer] = want
		return want
	if peer_slots.has(peer):
		return int(peer_slots[peer])
	var slot := free_slot()
	if slot < 0:
		return -1
	lobby_rows.append(_sanitise_profile(hello, slot))
	lobby_rows.sort_custom(func(a, b): return a["slot"] < b["slot"])
	peer_slots[peer] = slot
	return slot

## Host: a peer left before START — its slot is freed. After START the slot
## stays in the frozen roster (parking is the run's business).
func remove_peer(peer: int) -> void:
	if not peer_slots.has(peer):
		return
	var slot := int(peer_slots[peer])
	peer_slots.erase(peer)
	if started:
		return
	for k in lobby_rows.size():
		if int(lobby_rows[k]["slot"]) == slot:
			lobby_rows.remove_at(k)
			break

## The descriptor the current lobby would freeze into. The delay is derived
## HERE, not in start(), so a WELCOME preview already carries the value the
## freeze will name.
func lobby_descriptor(turbo = null, security_level: int = -1) -> Dictionary:
	var use_turbo: bool = lobby_turbo if turbo == null else bool(turbo)
	var use_sec: int = lobby_security if security_level < 0 else security_level
	return validate_descriptor({
		"protocol": SessionRules.PROTOCOL, "session_id": lobby_session_id,
		"seed": lobby_seed,
		"delay": rtt_delay(lobby_rtt_ms, lobby_delay, lobby_rows.size()),
		"choice_timeout": lobby_timeout,
		"version": lobby_version,
		"turbo": use_turbo,
		"security_level": clampi(use_sec, 0, SessionRules.MAX_SECURITY),
		"roster": lobby_rows.duplicate(true)})

## The starting input delay: the lobby's mode constant scaled to the live
## roster, delay = round(base * (n - 1) / (MAX_PLAYERS - 1)), the rounding
## done as (2*base*(n-1) + half) / (2*half) so it stays pure integer math.
## A roster of one waits on nobody and pays nothing; the constant is the FULL
## table's value and is reached only when every slot is dealt. Computed once,
## at preview/freeze time: START refuses new participants, so the roster size
## read here is final, and every peer inherits the result from the descriptor
## instead of recomputing it.
static func _starting_delay(base: int, players: int) -> int:
	var n := clampi(players, 1, SessionRules.MAX_PLAYERS)
	var half := SessionRules.MAX_PLAYERS - 1
	return (2 * base * (n - 1) + half) / (2 * half)

## RTT-aware starting delay. When no RTT has been measured (`max_rtt_ms <= 0`),
## falls back to `_starting_delay(base, players)`. With a live measurement and
## more than one player, raises the delay to `ceil(max_rtt_ms / 16.67ms) + 1`
## ticks (clamped to `[2, DEFAULT_DELAY + 4]`) so a 2-player WAN or relayed
## session does not stall at 1-2 ticks of headroom. Pure integer math.
static func rtt_delay(max_rtt_ms: int, base: int, players: int) -> int:
	var floor_d := _starting_delay(base, players)
	if players <= 1 or max_rtt_ms <= 0:
		return floor_d
	@warning_ignore("integer_division")
	var needed := (max_rtt_ms * 60 + 999) / 1000 + 1
	return clampi(maxi(floor_d, needed), 2, SessionRules.DEFAULT_DELAY + 4)

## Host: freeze. From here the roster is immutable and new joiners are refused.
func start() -> Dictionary:
	descriptor = lobby_descriptor()
	started = not descriptor.is_empty()
	return descriptor

## Client: a WELCOME carries the host's current roster and this peer's slot
## (or -1 for a refresh that keeps the slot already assigned). A descriptor
## naming a different build version is refused — lockstep peers must run the
## same build or the simulation diverges in ways checksums only find later.
func apply_welcome(body: Dictionary) -> bool:
	var desc: Dictionary = body.get("descriptor", {})
	if desc.is_empty():
		reject_reason = "shape"
		return false
	if str(desc.get("version", "")) != lobby_version:
		reject_reason = "version"
		return false
	reject_reason = ""
	descriptor = desc
	lobby_rows = (desc["roster"] as Array).duplicate(true)
	lobby_session_id = int(desc["session_id"])
	lobby_turbo = bool(desc.get("turbo", false))
	lobby_security = clampi(int(desc.get("security_level", 0)), 0, SessionRules.MAX_SECURITY)
	var slot := int(body.get("slot", -1))
	if slot >= 0:
		local_slot = slot
	return true

## Client: START freezes the descriptor. Refused when it names another session
## than the one WELCOME announced, does not hold this peer's slot, or changes
## the build version the WELCOME already established.
func apply_start(body: Dictionary) -> bool:
	var desc: Dictionary = body.get("descriptor", {})
	if desc.is_empty():
		return false
	if lobby_session_id != 0 and int(desc["session_id"]) != lobby_session_id:
		return false
	if str(desc.get("version", "")) != lobby_version:
		reject_reason = "version"
		return false
	descriptor = desc
	lobby_turbo = bool(desc.get("turbo", false))
	lobby_security = clampi(int(desc.get("security_level", 0)), 0, SessionRules.MAX_SECURITY)
	if profile(local_slot).is_empty():
		return false
	started = true
	return true

## Why the last apply_welcome/apply_start was refused: "shape", "version", or
## "" when it was not. The lobby UI reads it to say what went wrong.
var reject_reason := ""

## Bind a validated descriptor to this peer's slot and role.
static func create(desc: Dictionary, slot: int, role_value: int) -> NetworkSession:
	var s := NetworkSession.new()
	s.descriptor = desc
	s.local_slot = slot
	s.role = role_value
	return s

## A one-slot descriptor for offline play: this peer is the only player, input
## has no delay (its own record is always present), and offers never time out
## because there is no one else to wait on.
static func solo_descriptor(profile: Dictionary, seed: int,
		version: String = "", turbo: bool = false,
		security_level: int = 0) -> Dictionary:
	return {
		"protocol": SessionRules.PROTOCOL,
		"session_id": 0,
		"seed": int(seed),
		"delay": 0,
		"choice_timeout": 0,
		"version": version,
		"turbo": turbo,
		"security_level": clampi(security_level, 0, SessionRules.MAX_SECURITY),
		"roster": [_sanitise_profile(profile, 0)],
	}

## Validate a raw descriptor received off the wire or built locally, returning a
## clean copy or an EMPTY dictionary on any violation. Everything is treated as
## hostile: wrong protocol, non-finite numbers, an oversized or malformed roster,
## duplicate or out-of-range slots, and overlong names are all rejected rather
## than clamped, because a descriptor that differs between peers by even one byte
## desyncs the whole run.
static func validate_descriptor(raw) -> Dictionary:
	if typeof(raw) != TYPE_DICTIONARY:
		return {}
	if _int(raw.get("protocol", -1), -1) != SessionRules.PROTOCOL:
		return {}
	if not _is_number(raw.get("seed", null)):
		return {}
	if not _is_number(raw.get("session_id", 0)):
		return {}
	var delay := _int(raw.get("delay", -1), -1)
	if delay < 0 or delay > SessionRules.DEFAULT_DELAY + 4:
		return {}
	var timeout := _int(raw.get("choice_timeout", -1), -1)
	if timeout < 0:
		return {}
	var version = raw.get("version", "")
	if typeof(version) != TYPE_STRING or version.length() > SessionRules.VERSION_MAX:
		return {}
	var turbo := false
	if raw.has("turbo"):
		var t_raw = raw["turbo"]
		if typeof(t_raw) != TYPE_BOOL:
			return {}
		turbo = t_raw
	var security_level := 0
	if raw.has("security_level"):
		var s_raw = raw["security_level"]
		if typeof(s_raw) != TYPE_INT:
			return {}
		if s_raw < 0 or s_raw > SessionRules.MAX_SECURITY:
			return {}
		security_level = s_raw
	var roster = raw.get("roster", null)
	if typeof(roster) != TYPE_ARRAY:
		return {}
	if roster.is_empty() or roster.size() > SessionRules.MAX_PLAYERS:
		return {}
	var clean_roster: Array = []
	var seen_slots := {}
	for row in roster:
		if typeof(row) != TYPE_DICTIONARY:
			return {}
		var slot := _int(row.get("slot", -1), -1)
		if slot < 0 or slot >= SessionRules.MAX_PLAYERS:
			return {}
		if seen_slots.has(slot):
			return {}
		seen_slots[slot] = true
		var name_raw = row.get("name", "")
		if typeof(name_raw) != TYPE_STRING:
			return {}
		if (name_raw as String).length() > SessionRules.NAME_MAX:
			return {}
		clean_roster.append(_sanitise_profile(row, slot))
	# Stable slot order, so two peers that received the rows in different orders
	# still hash to the same descriptor.
	clean_roster.sort_custom(func(a, b): return a["slot"] < b["slot"])
	return {
		"protocol": SessionRules.PROTOCOL,
		"session_id": _int(raw.get("session_id", 0), 0),
		"seed": _int(raw.get("seed", 0), 0),
		"delay": delay,
		"choice_timeout": timeout,
		"version": version,
		"turbo": turbo,
		"security_level": security_level,
		"roster": clean_roster,
	}

## The roster row for a slot, or an empty dictionary if that slot is unmanned.
func profile(slot: int) -> Dictionary:
	for row in descriptor.get("roster", []):
		if int(row.get("slot", -1)) == slot:
			return row
	return {}

## A canonical profile row: slot, a length-checked name, and hostile-sanitised
## counters. Names are trimmed to the cap here as a last resort; validation
## rejects an overlong one before it ever reaches this point.
static func _sanitise_profile(raw, slot: int) -> Dictionary:
	var name := ""
	var counters = null
	if typeof(raw) == TYPE_DICTIONARY:
		var n = raw.get("name", "")
		if typeof(n) == TYPE_STRING:
			name = (n as String).substr(0, SessionRules.NAME_MAX)
		counters = raw.get("counters", null)
	return {
		"slot": slot,
		"name": name,
		"counters": SaveGame.sanitise_session_counters(counters),
		"program": ProgramTable.clean(raw.get("program", "operator") if typeof(raw) == TYPE_DICTIONARY else "operator"),
	}

static func _is_number(v) -> bool:
	if typeof(v) != TYPE_FLOAT and typeof(v) != TYPE_INT:
		return false
	return is_finite(float(v))

static func _int(v, fallback: int) -> int:
	if typeof(v) == TYPE_INT:
		return int(v)
	if typeof(v) == TYPE_FLOAT:
		var f := float(v)
		return int(f) if is_finite(f) else fallback
	return fallback
