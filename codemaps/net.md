> Generated: 2026-12-03 | Token-lean format for LLM context

# Networking — `scripts/net/` and session code in `run.gd`

Deterministic lockstep, up to four players. Every peer runs the full simulation;
only INPUT RECORDS cross the wire. Pure classes (`Lockstep`, `NetworkSession`,
`Protocol`, `RelayFrame`, `RelayRooms`) touch no scene tree; `Transport` is the
only ENet-touching client class.

```
lobby (meta_screen) ──HELLO/WELCOME/START──> immutable descriptor (seed, delay, turbo, security_level, roster+counters)
run._ready: _derive_roster ─> every RNG, sheet, build, skill & charge derived from descriptor
tick (above guard): poll transport ─> ring ─> take(tick) ─> _apply_records (move, aim, choice, FLAG_SKILL)
                    checksum every 60 ticks ─> host compares ─> RESYNC/SNAPSHOT
                    terminal state ─> END_CANDIDATE ─> END_CHECK ─> END
                    peer gone ─> ABSENT(slot, T) · HELLO back ─> PRESENT(slot, R)
```

## `data/session_rules.gd` — `SessionRules`

| Const | Value | Const | Value |
|---|---|---|---|
| `PROTOCOL` | **10** | `SNAPSHOT_VERSION` | **7** |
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
forwards opaque game packets on a 1-byte route (`HOST_PEER = 1`, joiners `2..4`, broadcast `0` host-only).
- `RelayFrame` (pure): `route`/`unroute`, ops bounded by `RELAY_OP_MAX`, rejects non-finite floats.
- `RelayRooms` (pure): star-only routing, total `int_field()`, `token_peer` cleanup on host close, `IDLE_UNJOINED_MS = 60000`, unconditional lone-host expiry, `Crypto.generate_random_bytes(16)` tokens/punch keys, `register_reflexive` star pairing.
- `RelayServer`: ENet host + `PacketPeerUDP` on `43212` for one-way `discover`.

## `scripts/net/lockstep.gd` — `Lockstep` (pure)

Ring of `RING = 128` ticks × `MAX_PLAYERS` records `{move, aim, card, target, offer, flags}`
(`const FLAG_SKILL := 1`, `_flags: PackedByteArray`). `_required = _present_mask & _live_mask`.
- `submit(slot, tick, move, card, target, offer, aim=ZERO, flags=0) -> bool`
- `take(tick, moves, cards, targets, offers, out_aims=[], out_flags=[]) -> bool` (allocation-free)
- `prime` / `prime_slot` zero `_flags`; `snapshot_window` / `merge_window` carry & validate `"flags": PackedByteArray`.
- O(1) incremental `_first_desync_tick` tracking in `submit_checksum()` / `prune_checksums()`.

## `scripts/net/protocol.gd` & `scripts/net/transport.gd`

- **Protocol (pure):** 14-byte LE envelope. **`INPUT_BODY = 29`** (`2×f32 move + 2×f32 aim + 3×i32 choice + u8 flags`), **`RELAY_RECORD = 34`**, `CHECKSUM` `i64`, `SNAPSHOT` raw bytes, control primitive `Dictionary` via `bytes_to_var` (never `_with_objects`).
  `valid_tick(kind, tick, ctx)` enforces distinct windows for `INPUT`/`RELAY` (reconnecting vs live boundary), `CHECKSUM`, and `RESYNC`/`END_CHECK`.
- **Transport (`Node`, ENet):** 2 channels (ch 0 reliable-ordered + unreliable CHECKSUM; ch 1 reliable SNAPSHOT). Strict host/client sender checks on `SNAPSHOT` and controls; relayed `CONTROL`/`SNAPSHOT` stay strictly on relay path; `send_input`/`_handle`/`_held` plumb `flags`. Direct punched links (`max_peers = 2`, `DirectLink.peers` simultaneous open) keep `DIRECT_REPLAY_MAX = 128` replayable window (INPUT/RELAY only) for seamless fallback; `rejoin()` defers while `_polling`.

## `scripts/net/network_session.gd` — `NetworkSession` (pure)

Immutable `descriptor {protocol, session_id, seed, delay, choice_timeout, version, turbo, security_level, roster[{slot, name, program, counters}]}` validated by `validate_descriptor` (defaults `turbo = false`, `security_level = 0` when omitted; rejects non-bool `turbo` or out-of-range `security_level`).
`admit()` returns `ADMIT_VERSION_MISMATCH (-2)` on build skew and existing slot on duplicate pre-start `HELLO`.

## Session lifecycle & hostile snapshot validation in `run.gd`

- **Choice wire codes (`Vector3i(card, target, seq)`):** `>= 0` pick card/fusion/route; `-2` decline (level-round `FUSION` converts in-place to `OfferKind.LEVEL`); `-3` Reroll; `-4` Banish (`target` = card slot).
- **Manifest & transactional `restore_state`:**
  - `MANIFEST_FILES` covers `run`, `offers` (`OfferManager`), `caches` (`ArenaCaches`), `director` (incl. `ring_done`/`stampede_done`/`courier_done`), `terrain`, `blocks`, `population`, `flow0..3`, `lockstep` (incl. `_flags`), and RNGs (`rng_card0..3`, etc.).
  - Pre-write validation checks: `_xp_rem` (`0..19`), `_banked[s].salvage` (`0..salvage`), `_skill_cd`/`_skill_active`/`_skill_dir`/`_virus_aura_acc`/`_flags`, `_magnet_slot`/`_magnet_timer`, `ArenaCaches.validate_state`, bounded `offers` counters (`seq < SEQ_MAX`, `rerolls_left <= 8`, `banishes_left <= 7`, `paid_rerolls <= 1000`), queue/round/pause coherence, exact open `seq == candidate_seq[s]`, timed `deadline`, `_eligible_pool_for` on open cards (no duplicates, `SALVAGE_CODE` `STANDARD` rarity), `can_fuse()` on open fusions, and shape/bounds on queued rows.
- **Rules:** Apply roster changes at the tick they name (`ABSENT` before T, `PRESENT` after R); host is desync authority; only `END` ends a session; nothing in the tick reads clocks/device/`Engine.*`.

## Suites

`test_determinism_rules`, `test_deterministic_math`, `test_start_delay`, `test_meta_derivation`,
`test_lockstep`, `test_plurality`, `test_offer_manager`, `test_offers`, `test_caches`,
`test_program_skills`, `test_crits_loot`, `test_wave_theatre_security`, `test_manifest`,
`test_snapshot_hostile`, `test_multiplayer_sim`, `test_lobby`, `test_recovery`, `test_ending`,
`test_parking`, `test_reconnect`, `test_bosses`, `test_teleporter`, `test_network_expansion`,
`test_relay_frame`, `test_relay_rooms`, plus real-UDP `test_transport_loopback`, `test_relay`, `test_transport_punch`.
