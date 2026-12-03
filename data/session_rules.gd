class_name SessionRules extends RefCounted

## Shared, immutable constants for the deterministic simulation and the co-op
## session protocol. PURE: no scene tree, no engine singleton beyond RefCounted.
## Every peer compiles the same values, so a number here is part of the wire
## contract as much as it is a tuning knob — change one and every peer must.

## Wire-protocol version. Two peers with different values cannot share a
## simulation, so the handshake refuses a mismatch and the descriptor carries it.
# 2: aim records; 3: five exploit rows; 4: build-version handshake;
# 5: starting programs, network jobs and route voting.
# 6: generated destinations, frozen route ballots, transfer ticks and hidden rooms.
# 7: themed boss state and progressive late-level XP costs.
# 8: OfferManager rarity/reroll/banish choices, rank-3 fusion and XP scaling.
# 9: Milestone 2 active-skill input flags and program skill state.
# 10: Milestones 3-5 crits/caches/chests, wave theatre/turbo, and security levels.
const PROTOCOL := 10

## Longest a player display name may be, in characters. A roster row past this is
## rejected by descriptor validation rather than truncated — a hostile peer does
## not get to smuggle length past the check by padding.
const NAME_MAX := 24

## Longest the game build version string may be, in characters — the value
## `config/version` carries in release builds and "dev" in editor builds. It
## rides the HELLO/WELCOME handshake and the session descriptor; peers at
## different values refuse to share a session.
const VERSION_MAX := 32

## Longest a REFUSED reason string may be, in characters.
const REFUSED_REASON_MAX := 32

## The single simulation step. The tick is 60 Hz and nothing below the world
## guard reads a wall clock, so every simulation step ages by exactly this,
## regardless of the frame delta the engine hands `_physics_process`.
const TICK_DT := 1.0 / 60.0

## A hitstop freezes the world for this many ticks while presentation keeps
## running above the guard. The old wall-clock hitstop was 60 ms; four ticks is
## 66.7 ms, the same beat rounded up to a whole tick so it is deterministic.
const HITSTOP_TICKS := 4

## Fixed party size. Players are four parallel-array slots; unused slots are
## ABSENT. The roster in the session descriptor decides which become LIVE.
const MAX_PLAYERS := 4

## Input delay in ticks: a record submitted for tick T is consumed at T only
## once every peer's record for T has arrived, so each peer runs `delay` ticks
## of local input ahead of the tick it executes. The default tolerates typical
## internet latency; the LAN preset trims a tick.
const DEFAULT_DELAY := 4
const LAN_DELAY := 3

## How long an unresolved card/fusion offer waits before it auto-resolves to the
## first option: 1800 ticks is 30 s, long enough to read, short enough that one
## idle peer cannot stall the party forever.
const CHOICE_TIMEOUT_TICKS := 1800

## Each peer reports a checksum of its executed state this often, in ticks, so a
## divergence is caught within a second of happening.
const CHECKSUM_INTERVAL := 60

## After this many consecutive ticks where lockstep cannot advance — a required
## record has not arrived — the HUD names the slots being waited on.
const STALL_NOTICE := 20

## The largest legal magnitude of a single movement input component. A record
## whose move has a component beyond this (or a non-finite one) is sanitised to
## Vector2.ZERO on application, so a hostile peer cannot teleport by inflating
## its input. sqrt(2)/... — one axis of a unit diagonal plus headroom.
const MOVE_COMPONENT_MAX := 1.3635

## The party grid never spans more than a MAX_WINDOW-unit square, and no two LIVE
## players may separate past LEASH world units. The window floor lives in run.gd.
const MAX_WINDOW := 7200
const LEASH := MAX_WINDOW - 3200

## Hard ceiling on a decoded snapshot, in bytes. A worst-case full-manifest
## snapshot must fit under this; a packet claiming more is rejected before any
## allocation.
const SNAPSHOT_MAX := 1 << 20

## Snapshot payload version. A peer refuses any other value rather than guessing
## at a layout.
# 4: Sentinel captures, Worm.exe regeneration and Root Cause phases.
# 5: OfferManager state (rarities, rerolls, banishes, in_round) and XP remainder.
# 6: Milestone 2 active-skill cooldowns, timers, dash vectors, flags and virus aura.
# 7: Milestones 3-5 arena caches/pickups/chests, magnet timer, and director events.
const SNAPSHOT_VERSION := 7

## A peer that has sent this many packets the codec refused is disconnected.
## Twenty, not one: a single corrupt datagram is noise, twenty is a bad actor
## or a broken build.
const BAD_PACKETS := 20

## Silence from a peer for this long parks its slot. ENet's own default is
## longer, so the transport applies this to every packet peer on connect.
const PEER_TIMEOUT_MS := 3000

## Largest control-message body a peer may send. Descriptors and rosters are
## small; anything near this is not a control message.
const CONTROL_MAX := 16384

## Longest a host address string may be, in characters.
const ADDRESS_MAX := 64

## The UDP port a host listens on. One port: direct-IP play, no matchmaking.
const DEFAULT_PORT := 43210

## The room-code relay. Every peer, host included, dials RELAY_ADDRESS as an
## ENet client; the relay forwards packets between the members of a room on
## a one-byte route (relay/relay_frame.gd). A raw IP, baked in: replacing
## the droplet means a release. Set from relay/deploy.sh's printed address.
const RELAY_ADDRESS := "68.183.52.156"
const RELAY_PORT := 43211
## One extra tick of input delay for the hop through the relay.
const RELAY_DELAY := 5
const RELAY_PROTOCOL := 2
const RELAY_OP_MAX := 512
const RELAY_MAX_CONNECTIONS := 64
const ROOM_IDLE_MS := 600000
## NAT hole punching (phase two). The relay's reflexive-discovery endpoint;
## a peer's punch socket connects to it so the relay observes that socket's
## public mapping and hands it to the other members. The punch socket itself
## binds an OS-assigned port (three processes on one machine must coexist).
## RELAY_PROTOCOL bumps to 2 only at the coordinated relay+client release, so
## a punch-capable client and a non-punch relay refuse each other cleanly.
const PUNCH_DISCOVERY_PORT := 43212
## A punch that has not completed a handshake by this stays relayed.
const PUNCH_TIMEOUT_MS := 3000
const CODE_LENGTH := 6
## No 0/O/1/I: a code is read aloud and typed by a friend.
const CODE_ALPHABET := "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"

## Turbo / Quick-Intrusion mode (3-minute subnets, faster wave density & XP).
const TURBO_SUBNET_SECONDS := 180.0
const TURBO_RATE_MULT := 1.35
## Exact integer twentieths added to each XP pickup (+8/20 = +40%).
const TURBO_XP_BONUS := 8
const TURBO_MINIBOSS_TIMES := [45.0, 90.0, 130.0, 160.0]

## Security Levels (post-win ascension 1..5). Level 0 is baseline identity.
const MAX_SECURITY := 5
const SECURITY_HP_MULTS := [1.0, 1.15, 1.15, 1.25, 1.25, 1.35]
const SECURITY_RATE_MULTS := [1.0, 1.0, 1.15, 1.15, 1.20, 1.30]
const SECURITY_SPEED_MULTS := [1.0, 1.0, 1.06, 1.06, 1.10, 1.14]
const SECURITY_BOSS_HP_MULTS := [1.0, 1.0, 1.0, 1.25, 1.25, 1.40]
const SECURITY_DMG_MULTS := [1.0, 1.0, 1.0, 1.0, 1.20, 1.30]
const SECURITY_SALVAGE_MULTS := [1.0, 1.20, 1.40, 1.60, 1.85, 2.25]

static func security_hp_mult(lvl: int) -> float:
	return float(SECURITY_HP_MULTS[clampi(lvl, 0, MAX_SECURITY)])

static func security_rate_mult(lvl: int) -> float:
	return float(SECURITY_RATE_MULTS[clampi(lvl, 0, MAX_SECURITY)])

static func security_speed_mult(lvl: int) -> float:
	return float(SECURITY_SPEED_MULTS[clampi(lvl, 0, MAX_SECURITY)])

static func security_boss_hp_mult(lvl: int) -> float:
	return float(SECURITY_BOSS_HP_MULTS[clampi(lvl, 0, MAX_SECURITY)])

static func security_dmg_mult(lvl: int) -> float:
	return float(SECURITY_DMG_MULTS[clampi(lvl, 0, MAX_SECURITY)])

static func security_salvage_mult(lvl: int) -> float:
	return float(SECURITY_SALVAGE_MULTS[clampi(lvl, 0, MAX_SECURITY)])

static func security_collapse_seconds(lvl: int) -> float:
	return 60.0 if clampi(lvl, 0, MAX_SECURITY) >= 4 else 75.0

static func security_miniboss_advance(lvl: int) -> float:
	return 10.0 if clampi(lvl, 0, MAX_SECURITY) >= 3 else 0.0

static func security_cache_count(lvl: int) -> int:
	return 6 if clampi(lvl, 0, MAX_SECURITY) >= 5 else 10
