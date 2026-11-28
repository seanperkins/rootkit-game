> Generated: 2026-11-28 | Token-lean format for LLM context

# Networking — `scripts/net/` and session code in `run.gd`

Deterministic lockstep, up to four players. Every peer runs the full simulation;
only INPUT RECORDS cross the wire. Pure classes (`Lockstep`, `NetworkSession`,
`Protocol`, `RelayFrame`, `RelayRooms`) touch no scene tree; `Transport` is the
only ENet-touching client class.

```
lobby (meta_screen) ──HELLO/WELCOME/START──> immutable descriptor (seed, delay, roster+counters)
run._ready: _derive_roster ─> every RNG, sheet, build derived from descriptor
tick (above guard): poll transport ─> ring ─> take(tick) ─> _apply_records
                    checksum every 60 ticks ─> host compares ─> RESYNC/SNAPSHOT
                    terminal state ─> END_CANDIDATE ─> END_CHECK ─> END
                    peer gone ─> ABSENT(slot, T) · HELLO back ─> PRESENT(slot, R)
```

## `data/session_rules.gd` — `SessionRules`

| Const | Value | Const | Value |
|---|---|---|---|
| `PROTOCOL` | **7** | `SNAPSHOT_VERSION` | **4** |
| `TICK_DT` | 1/60 | `HITSTOP_TICKS` | 4 |
| `MAX_PLAYERS` | 4 | `DEFAULT_DELAY` / `LAN_DELAY` | 4 / 3 |
| `CHOICE_TIMEOUT_TICKS` | 1800 | `CHECKSUM_INTERVAL` | 60 |
| `STALL_NOTICE` | 20 ticks | `MOVE_COMPONENT_MAX` | 1.3635 |
| `MAX_WINDOW` / `LEASH` | 7200 / 4000 | `SNAPSHOT_MAX` / `CONTROL_MAX` | 1 MiB / 16384 |
| `BAD_PACKETS` / `PEER_TIMEOUT_MS` | 20 / 3000 | `NAME_MAX` / `ADDRESS_MAX` | 24 / 64 |
| `DEFAULT_PORT` / `RELAY_PORT` | 43210 / 43211 | `RELAY_DELAY` / `RELAY_PROTOCOL` | 5 / 2 |
| `PUNCH_DISCOVERY_PORT` / `PUNCH_TIMEOUT_MS` | 43212 / 3000 | `RELAY_OP_MAX` / `RELAY_MAX_CONNECTIONS` | 512 / 64 |
| `ROOM_IDLE_MS` | 600000 (10 min) | `CODE_LENGTH` / `CODE_ALPHABET` | 6 / 32 chars (no 0/O/1/I) |

## `relay/` — room-code relay & NAT-punch rendezvous

Every peer (including host) dials `RELAY_ADDRESS:43211` as an ENet client; the relay
forwards opaque game packets on a 1-byte route (`HOST_PEER = 1`, joiners `2..4`,
broadcast `0` host-only).

| File | Role & hardening |
|---|---|
| `relay_frame.gd` (`RelayFrame`, pure) | `route(member, bytes)` / `unroute`; ops `u8 255 + var_to_bytes(dict)` bounded by `RELAY_OP_MAX`; `_primitive` rejects non-finite floats |
| `relay_rooms.gd` (`RelayRooms`, pure) | Star-only routing (`me != 1 and to != 1` cut); total `int_field()` parsing; `token_peer` cleaned on host close; `IDLE_UNJOINED_MS = 60000` expires unjoined peers; lone hosts expire unconditionally at `ROOM_IDLE_MS`; `Crypto.generate_random_bytes(16)` mints tokens/punch keys; `register_reflexive` pairs star legs and sends 7-field `punch` op; `disconnect_peer` clears punch state |
| `relay_server.gd` (`RelayServer`) | ENet host + `PacketPeerUDP` on `PUNCH_DISCOVERY_PORT` (43212) for one-way `discover` packets; `relay_main.gd` parses `--port`/`--punch-port` |

## `scripts/net/lockstep.gd` — `Lockstep` (pure)

Ring of `RING = 128` ticks × `MAX_PLAYERS` records `{move, aim, card, target, offer}`
tagged by absolute tick (`_tick_tag`, `_have`). `_required = _present_mask & _live_mask`:
`ready(tick)` waits on LIVE slots only; DEAD records are stored and ignored; ABSENT not stored.

- `submit(slot, tick, move, card, target, offer, aim=ZERO) -> bool`: immutable once stored; returns true only when newly stored.
- `ready(tick)` / `take(tick, moves, cards, targets, offers, out_aims=[])`: allocation-free, advances `executed`.
- `mark_live/dead/absent/present`, `prime(first, last)`, `prime_slot(slot, first, last)`, `missing(tick)`, `has_record`, `has_window`.
- `submit_checksum / desync_at / prune_checksums`: sparse `tick -> {mask, hashes}` with O(1) incremental `_first_desync_tick` tracking (`run._report_checksum` prunes `<= tick - RING - 1`).
- `snapshot_window(after)` / `merge_window(raw, after)`: merges `(after, after+delay]` keeping newer cells.

## `scripts/net/protocol.gd` — `Protocol` (pure codec)

14-byte LE envelope (`u8 proto, u8 kind, i32 session, i32 tick, i32 body_len`).
INPUT: 28 B (`2×f32 move + 2×f32 aim + 3×i32`). RELAY: `u8 n` × 33 B + `u8 m` × 13 B.
CHECKSUM: `i64`. SNAPSHOT: raw bytes. Control: primitive `Dictionary` via `bytes_to_var`
(never `_with_objects`), bounded by `CONTROL_MAX`, shape-checked per kind.

`enum Message`: `HELLO WELCOME START INPUT RELAY CHECKSUM RESYNC SNAPSHOT ABSENT PRESENT LEAVE END_CANDIDATE END_CHECK END PING PONG REFUSED`.
`BOUNDARY_MARGIN = 3`. `valid_tick(kind, tick, ctx)`:
- `INPUT`/`RELAY`: `[executed, +RING)`; when boundary `>= 0` is armed, `[boundary+1, boundary+1+RING)` if `ctx.reconnecting` else `[mini(executed, boundary+1), boundary+1+RING)`.
- `CHECKSUM`: `[executed-RING, executed+RING)`.
- `RESYNC`/`END_CHECK`: `[executed+delay+3, executed+RING]` (skipped while `reconnecting`).

## `scripts/net/transport.gd` — `Transport` (`Node`, ENet)

2 channels: ch 0 reliable-ordered (control, INPUT, RELAY) + unreliable (CHECKSUM); ch 1 reliable (SNAPSHOT).
Raw `put_packet`/`get_packet`. Signals: `peer_joined`, `peer_left` (emitted before unbind), `snapshot_received`.
- **Role/sender enforcement:** Strict host/client sender checks on `SNAPSHOT` and all control kinds;
  relayed `CONTROL` and `SNAPSHOT` stay strictly on the relay path (`allow_direct = false`); `_unbind_peer(id)` deduplicated.
- **Direct links (relay mode):** `_begin_punch(target)` opens one `DirectLink` per star leg (`max_peers = 2`
  with `peers` array for simultaneous open), authenticates via `direct_hello`/`direct_ack` with the
  relay-issued key, and maintains a `DIRECT_REPLAY_MAX = 128` window of replayable sends (INPUT/RELAY only —
  never CONTROL/SNAPSHOT/CHECKSUM). Failed sends or `disconnect_direct` replay the window over the live
  relay before teardown. Direct-mode `rejoin()` defers cleanly while `_polling`.
- **Boundary & safety:** `arm_boundary`/`release_boundary` retain records past an announced boundary
  (`HELD_MAX`) for post-restore replay. Malformed packets cut at `BAD_PACKETS`; unbound INPUT cuts immediately.

## `scripts/net/network_session.gd` — `NetworkSession` (pure)

`enum Role { SOLO, HOST, CLIENT }`. Immutable `descriptor {protocol, session_id, seed, delay, choice_timeout, version, roster[{slot, name, program, counters}]}` validated by `validate_descriptor`.
- `admit()` returns `ADMIT_VERSION_MISMATCH (-2)` on build skew (lobby replies `REFUSED` before cutting) and returns the existing slot on duplicate pre-start `HELLO` from the same peer.
- `apply_welcome`/`apply_start` refuse build skew (`reject_reason = "version"`).
- Tracks lobby rows, recovery (`resync_tick`, 3 desyncs → `terminated`), endings (`Outcome {NONE, LOSS, WIN, TERMINATED}`, `end_check_tick`), parking/return (`reconnecting`, `reconnect`, `pending_live_return`, `absent_ticks`).

## Session lifecycle in `run.gd`

| Concern | Implementation |
|---|---|
| Bind/roster | `configure_session`, `attach_transport`, `_allocate_slots`, `_derive_roster` (validated arena-0 pads) |
| Input | `_poll_local_input` (only `Input.*` site); submits for `executed + delay`; mirrors directly into `inputs`/`aims` only in zero-delay solo |
| Recovery | `host_detect_desync → announce_resync(R) → host_try_snapshot` (at `executed == R+1`) `→ apply_snapshot`; `_on_snapshot`/`_drain_inbox` enforce host/client role guards; `_terminate` at 3 desyncs |
| Ending | `_terminal(outcome)` → `END_CANDIDATE → END_CHECK → END` (mismatch triggers fresh `RESYNC`) |
| Parking/return | `request_park → _host_park_step → _park` (`_parked_health`, offers settled, banked once); `accept_reconnect` (R = executed+delay+3; sends direct `RESYNC`/`PRESENT` to unbound relayed returnees) `→ _return(slot, R)` in numeric slot order via `_return_position` (`OPEN_SEARCH_RINGS`); client `_begin_reconnect` (10 attempts) |
| Manifest | `STATE_FIELDS` (`SNAPSHOT`/`HASH`/`VARLEN`), `NOT_IN_MANIFEST`; transactional `restore_state` validates primitives + candidate terrain before mutating |

## Rules & suites

- Apply roster changes at the tick they name (`ABSENT` before T, `PRESENT` after R).
- Host is desync authority; only `END` ends a session; snapshots are primitives only; nothing in the tick reads clocks/device/`Engine.*`.
- Suites: `test_determinism_rules`, `test_deterministic_math`, `test_start_delay`, `test_meta_derivation`, `test_lockstep`, `test_plurality`, `test_offers`, `test_manifest`, `test_snapshot_hostile`, `test_multiplayer_sim`, `test_lobby`, `test_recovery`, `test_ending`, `test_parking`, `test_reconnect`, `test_bosses`, `test_teleporter`, `test_network_expansion`, `test_relay_frame`, `test_relay_rooms`, plus real-UDP `test_transport_loopback`, `test_relay`, `test_transport_punch`.
