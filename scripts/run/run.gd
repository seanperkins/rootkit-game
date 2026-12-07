extends Node2D

## The run. Owns the 9-step tick from the spec and every population in it.

## Five times the area of the original 3200x2000, so each side grows by sqrt(5),
## then rounded to a whole EVEN number of Terrain.TILE either way. Even, because
## the first arena is centred on the world origin and a half-size that landed
## mid-tile would put every arena edge part way through a lattice cell — which
## is exactly the seam the backdrop used to draw.
##
## 86 x 52 tiles. ARENA_ORIGIN is derived, never written twice.
const ARENA_SIZE := Vector2(8256, 4992)
const ARENA_ORIGIN := -ARENA_SIZE * 0.5
const CELL := 32.0

## The grid window's side, in world units. Must comfortably exceed the largest
## distance from the player at which anything is queried: steering is gated at
## 820, and a packet travels 640 before expiring (x1.4 with a maxed reach).
const GRID_WINDOW := 3200.0

const MAX_ENEMIES := 600
const MAX_PROJECTILES := 400
const MAX_SHARDS := 1500
const MAX_BOTNET := 64

const ENEMY_RADIUS := 12.0
const PROJECTILE_RADIUS := 4.0
const SEPARATION_RADIUS := 26.0
## Separation only matters where the player can see it. The viewport covers
## roughly 640 px from the player at this zoom, so enemies beyond this keep
## their steering force from the last time they were in range and cost nothing.
## This is the single largest item in the tick and most of it was invisible.
const STEER_RANGE_SQ := 820.0 * 820.0
const STEER_SLICES := 2
## Half the viewport diagonal at zoom 1.15, plus a small margin. Nothing targets
## or is targeted beyond what the player can see.
const VIEW_RANGE := 620.0

## Isometric projection, applied at the RENDER and INPUT boundaries only.
## Simulation stays flat 2D: the grid, collision, steering, targeting and every
## distance in the tick are unchanged. This is a view transform, not a physics
## change, which is what keeps it cheap and reversible.
##
##   screen.x = (x - y) * K
##   screen.y = (x + y) * K / 2      <- the 2:1 squash
const ISO_K := 0.82

static func to_iso(p: Vector2) -> Vector2:
	return Vector2((p.x - p.y) * ISO_K, (p.x + p.y) * ISO_K * 0.5)

static func from_iso(s: Vector2) -> Vector2:
	var a := s.x / ISO_K
	var b := s.y / (ISO_K * 0.5)
	return Vector2((b + a) * 0.5, (b - a) * 0.5)

## Worms are a chain: a head that steers, and segments that follow the path the
## head actually took rather than beelining at the player. Segments are real
## enemies — individually killable, individually dangerous — but they do not
## steer, and they decohere when their head dies.
const WORM_TYPE := 2
const WORM_TRAIL_LEN := 96
const WORM_SEG_STEPS := 8       # ticks of head history between segments
const WORM_BASE_SEGMENTS := 2   # head + 1 at the start of a run
const WORM_MAX_SEGMENTS := 6
const WORM_GROWTH_SECONDS := 70.0
const SPAWN_RING := 720.0

## Past this from the player, a straggler is brought back around instead of
## trailing forever.
##
## Everything CHASEs, so the swarm converges into one clump behind the player
## and the tail never re-engages — the arena stops feeling surrounded and starts
## feeling like a conga line. Comfortably outside SPAWN_RING so nothing is ever
## moved while it is on screen.
const RECYCLE_RADIUS := 1150.0
## How many may be brought round per tick. A cap, so a player who sprints across
## the arena gets a trickle of re-approaching enemies rather than the whole tail
## blinking to the ring at once.
const RECYCLE_PER_TICK := 3

const PLAYER_RADIUS := 11.0
const IFRAMES := 0.5

const FIRE_BUDGET := 4
const CASCADE_PASSES := 8
## MAX_EXPLOITS x FIRE_BUDGET fires x MAX_ENEMIES, derived so a wider board
## cannot silently outgrow the queue. The producer set is wider than that
## derivation: the terrain hazard and corruption zones append up to one event per
## enemy per tick, and a mine or packet blast fans out over its own radius. Both
## were dead code until begin_tick moved to the top of the tick, so neither was
## counted here. The worst case still fits, but `append` drops silently past
## capacity (hit_queue.gd), so measure before trusting the margin — the perf
## gate refuses a run that dropped anything.
const EVENT_BUDGET := Loadout.MAX_EXPLOITS * FIRE_BUDGET * MAX_ENEMIES
const BOTNET_BASE_CAP := 8
const BOTNET_BASE_LIFETIME := 12.0
const BOTNET_BASE_RATIO := 0.6

signal level_up_offered(cards: Array)
signal fusion_offered(matches: Array)
signal fusion_compiled(display_name: String)
## The local slot has resolved its offer and is waiting on `unresolved` others.
signal offer_waiting(unresolved: int)
signal run_ended(won: bool, salvage: int)
signal stats_changed()
signal chest_opened(summary: String)
signal theatre_alert(message: String)

const CORRUPT_DMG_BONUS := 1.25
const SHATTER_RADIUS := 90.0
const SHATTER_HP_FRAC := 0.35
const COURIER_FLEE_SECONDS := 25.0
const SHARD_MERGE_THRESHOLD := 160
const SHARD_MERGE_GROUP := 5
const SHARD_TIER1_RADIUS := 64.0
const SHARD_TIER2_RADIUS := 80.0

var enemies: Population
var projectiles: Population
var shards: Population
var botnet: Population
var grid: Grid
var terrain: Terrain

## Per-enemy slow, owned here rather than by the module pass that will also use
## it: terrain's SLOW zones need it first, and one mechanic with one home is
## worth more than two implementations that drift apart.
var _slow_left: PackedFloat32Array
var _slow_factor: PackedFloat32Array

## CHARGER phases. Named rather than bare integers because the transitions read
## as a sentence and a bare 2 does not.
const CH_APPROACH := 0
const CH_WINDUP := 1
const CH_DASH := 2
const CH_RECOVER := 3

const CHARGE_RANGE := 260.0
const CHARGE_WINDUP := 0.7
## 0.85, not 0.5. At 0.5 a sentinel (speed 78) covered 78 * 3.0 * 0.5 = 117px
## of a 260px commit range — it wound up, lunged a third of the way, and
## stopped short every time. A charge that cannot reach you is a telegraph with
## no threat behind it. 0.85 at 3.6x covers ~239px and carries PAST the player,
## which is what makes sidestepping it feel like sidestepping something.
const CHARGE_DASH := 0.85
const CHARGE_RECOVER := 0.8
const CHARGE_SPEED := 3.6

## How many times a fork_bomb may divide. Three generations, then the leaves die
## for good — the leaf check is what stops one death becoming an unbounded
## cascade that fills the enemy pool.
const SPLIT_GENERATIONS := 3
const FILTER_FRONT_SCALE := 0.10
const MINIBOSS_SALVAGE := 120

## How fast an impulse bleeds off, per second. High enough that a shove is a
## shove rather than a permanent velocity change.
const KNOCK_DECAY := 6.0

## CONE's arc, half-angle in radians. 45 degrees either side of the aim.
const CONE_HALF_ANGLE := 0.785
const COS_CONE_HALF_ANGLE := 0.7073882691671998 # DetMath.dcos(0.785)
## Half-width of the beam capsule. The grid query around the capsule midpoint
## uses radius / 2 + BEAM_HALF_WIDTH and filters on centre distance; the
## farthest centre the keep test accepts is a far corner at perpendicular
## offset BEAM_HALF_WIDTH + ENEMY_RADIUS = 34, so the circle covers it iff
## radius / 2 + 22 >= sqrt((radius / 2)^2 + 34^2), i.e. radius >= 30.55.
## test_facing asserts every beam in the tables clears 31.
const BEAM_HALF_WIDTH := 22.0
## A mine sits until something comes within this, then detonates in `radius`.
## The angle between adjacent shots of a split. At 0.22 rad an off-axis shot is
## 0.218*d from the aim line, so against a 16 px combined hit radius
## (PROJECTILE_RADIUS 4 + ENEMY_RADIUS 12) the flanking shots share a target only
## inside ~73 px. That is the intended shape — a spread that covers ground rather
## than three shots stacked on one enemy — not a convergence guarantee.
## How far a homing projectile looks when its bound target dies, and how long it
## waits before looking again after finding nothing.
const HOMING_REACQUIRE := 320.0
const HOMING_RETRY := 0.25
const SPLIT_SPREAD := 0.22
## Equal to MINE_TRIGGER on purpose, so a ring's charges do not sit inside each
## other's fuse radius.
const MINE_SPREAD := 46.0
## How far behind the owner a mine drop is centred: MINE_SPREAD + 40, so a
## three-mine ring's nearest vertex sits exactly 40 behind. Running lays a
## trail behind you.
const MINE_DROP := 86.0
const MINE_TRIGGER := 46.0
const MINE_LIFE := 12.0
## Orbiters circle at this rate, and live exactly one cadence so that firing
## again REPLACES them rather than stacking rings.
const ORBIT_RATE := 2.4
const LOW_INTEGRITY_FRACTION := 0.4

const AFTERIMAGE_RADIUS := 70.0
const AFTERIMAGE_SECONDS := 5.0
const PULSE_PERIOD := 7.0
const PULSE_DAMAGE := 26.0

const MAX_HOSTILES := 200
const HOSTILE_SPEED := 260.0
const HOSTILE_DAMAGE := 6.0
const HOSTILE_RADIUS := 5.0
const RANGED_STANDOFF := 420.0
const RANGED_COOLDOWN := 1.6

const SUPPORT_STANDOFF := 300.0
const SUPPORT_RADIUS := 180.0
const SUPPORT_HEAL := 6.0        # per second

const AM_SUBMERGED := 0
const AM_SURFACING := 1
const AM_ACTIVE := 2
const AMBUSH_UNDER := 2.0
const AMBUSH_SURFACING := 0.6
const AMBUSH_ACTIVE := 4.0
const AMBUSH_SPEED := 2.0

const FLANK_LEAD := 0.9
const FLANK_TANGENT := 0.55

# ------------------------------------------------------------ player slots ---
#
# Players are FOUR fixed parallel-array slots, not nodes and not scalars. Every
# per-player fact below is an array sized SessionRules.MAX_PLAYERS and indexed by
# slot; `local_slot` names the one this process drives, and presentation reads
# that slot explicitly. Only slots named in the session roster become LIVE;
# unused capacity is ABSENT and inert. A reader that wants "the player" must say
# WHICH player — that constraint is what makes the simulation plural.

enum SlotState { LIVE, DEAD, ABSENT }
var slot_state: PackedByteArray

## Each player's actual velocity, derived from the step TAKEN rather than the
## step requested — so it accounts for the arena clamp and for wall slides,
## which is exactly what a flanker needs to aim at.
var player_vel: PackedVector2Array

## Where each slot faces, in WORLD space: the last non-zero applied movement,
## held while it stands still. Forward vectors fire along it. Simulation
## state — hashed and snapshotted — derived from records alone, so every peer
## holds the same value. The local player's facing lags the stick by the
## lockstep delay on purpose: a tick that led the simulation would point where
## the wedge does not fire.
var player_facing: PackedVector2Array

## Per-enemy AI memory. Sized MAX_ENEMIES and reset on every spawn, because
## Population.spawn recycles slots and a stale phase is a live bug — an enemy
## that inherits a mid-dash timer commits to a dash it never wound up for.
var _ai_phase: PackedInt32Array
var _ai_timer: PackedFloat32Array
var _ai_aim: PackedVector2Array
## The LIVE slot each enemy chose this tick, or -1. Decided ONCE in _behave and
## read by the steer range gate, terrain avoidance and reapproach, so the three
## cannot disagree and the nearest-slot scan runs once per enemy rather than
## three times. Per-enemy: reset on spawn, relocated on despawn.
var _enemy_target: PackedInt32Array
## The LIVE positions this tick, packed once after the players move so the hot
## loops scan a ≤4-entry array instead of calling out per entity.
var _live_pos: PackedVector2Array
var _live_of: PackedInt32Array
## The ceiling on healing: an enemy may never be healed above what its type and
## subnet gave it at spawn.
var _spawn_hp: PackedFloat32Array
## execute_below per EXPLOIT, rebuilt on recompile, and the miniboss exemption
## per enemy TYPE — the exemption is a property of what a thing is.
var _execute_by_exploit := PackedFloat32Array()
var _execute_immune_type := PackedByteArray()

## The capture point. Seeded from the run seed so a block schedule reproduces
## from a bug report, and reset per arena — a block belongs to the arena you are
## in, not to the campaign.
var blocks := Blocks.new()
var _block_rng := RandomNumberGenerator.new()
var caches := ArenaCaches.new()
var _magnet_slot: int = -1
var _magnet_timer: float = 0.0
var turbo_mode: bool = false
var security_level: int = 0
var _exploit_dmg: PackedFloat32Array
var _exploit_kills: PackedInt32Array
var _exploit_flips: PackedInt32Array

const CardMode := OfferManager.CardMode

## How often a block that cannot fuse still hands you the module you are closest
## to needing. Twenty EXACT triples over a 35-module table are not reachable by
## drawing at random — the targeted card is not a bonus, it is the delivery
## mechanism, so the weight is high on purpose.
const TARGETED_ODDS := OfferManager.TARGETED_ODDS

## The LOCAL slot's open fusion offer as [exploit_index, Recipe] pairs, decoded
## from primitive offer state for presentation. Never simulation state itself.
var _pending_fusions: Array = []

# ------------------------------------------------------------ input ring ---
#
# Every input the simulation consumes — movement AND choices — is a record in
# the lockstep ring, taken one tick at a time above the world guard. The tick
# reads no device, no clock and no connection; it reads records. Solo is a
# one-slot ring at delay zero, ready from tick zero, so offline play consumes
# its own record on the frame it was sampled.
var lockstep: Lockstep
## The tick currently being executed: lockstep.executed at the moment take()
## succeeded, so offer deadlines and every "opened on tick T" fact share one
## clock.
var tick := 0
## Consecutive physics callbacks in which the ring was not ready. Read by the
## HUD to name the slots being waited on.
var _stalled_ticks := 0
## Cumulative stalled ticks this session, for the HUD panel's percentage.
## Diagnostics: counted above the guard, never read by the tick.
var _stalled_total := 0
## slot -> stall callbacks that were waiting on that slot, cumulative. The
## panel attributes a slow session to its slot over a sample window. The
## common fault is one-to-three-frame stalls that never reach STALL_NOTICE,
## so the attribution window is what names the culprit. Diagnostics only.
var _stall_slots: Dictionary = {}
## The local slot's staged choice for its open offer, as (card, target, offer
## seq); card -1 means none. Written by the UI-facing choose/decline calls,
## consumed by the next successful record submit.
var _local_choice := Vector3i(-1, -1, -1)
## Caller-owned take buffers so the 60 Hz path allocates nothing.
var _rec_moves: PackedVector2Array
var _rec_aims: PackedVector2Array
var _rec_cards: PackedInt32Array
var _rec_targets: PackedInt32Array
var _rec_offers: PackedInt32Array
var _rec_flags: PackedByteArray

# ---------------------------------------------------------------- offers ---
#
# An offer is PRIMITIVE, PER-SLOT simulation state: a strictly increasing
# sequence number, a kind, its contents as table indices, and a deadline tick.
# Each slot has at most one open offer and a FIFO behind it. A choice is an
# input record whose `offer` field names the open sequence; a stale or bad
# choice is no choice. The card/fusion SIGNALS are presentation notices derived
# from this state for the local slot, never the state itself.
const OfferKind := OfferManager.OfferKind
signal route_offered()

# One optional operation per subnet: vault, relay, upload. Completion is latched.
var ops_state := 0 # 0 scheduled, 1 available, 2 completed
var ops_pos := Vector2.ZERO
var ops_start := Vector2.ZERO
var ops_end := Vector2.ZERO
var ops_progress := 0.0
var ops_pulse := 0.0
var ops_alarm := 0.0
var route_active := -1
var route_pending := false
var route_candidates := PackedInt32Array([0, 1, 2])
var route_voters := PackedByteArray([0, 0, 0, 0])
var route_selected := -1
## Ninety consumed ticks: charge, transfer at 36 remaining, then materialize.
var transfer_ticks := 0
var room_claimed := false
var route_votes := PackedInt32Array([-1, -1, -1, -1])
var _route_rng := RandomNumberGenerator.new()
const OPS_RADIUS := 90.0
const RELAY_RADIUS := 210.0
const OPS_NAMES := ["VAULT BREACH", "RELAY HIJACK", "UPLOAD ESCORT"]

var offers := OfferManager.new()
## Module encoding for offer contents. Modules are addressed by their index in
## ModuleTable.all(), cached ONCE here because that call builds fresh objects
## every time; fused modules by recipe index; -1 is the salvage card.
var _modules: Array = []
var _module_index: Dictionary = {}
var _recipes: Array = []
var _recipe_index: Dictionary = {}     # fused module id -> RecipeTable index
var _tracer_index := 0
var _courier_index := -1
var _is_miniboss_type: PackedByteArray
var _homing_sin: PackedFloat64Array
var _homing_cos: PackedFloat64Array
const FUSED_BASE := OfferManager.FUSED_BASE
## Out of the entity grid, and therefore untouchable and harmless.
## How lit each enemy is from a hit landed this tick, decayed in _age_fx and
## read by the renderer. Per-enemy, so it needs BOTH halves of the slot
## invariant: zeroed on spawn AND relocated on despawn.
## 0 light / 1 medium / 2 heavy, per enemy TYPE. Indexed by type, not by slot,
## so it needs no relocation.
## One flow field per player slot, each rebuilt when ITS player crosses a cell.
## Read by bosses only — see FlowField's own note on why the swarm does not want
## it — and a boss reads the field of the LIVE slot it is targeting.
var _flow: Array = []
## The LIVE slot the enemy currently being decided is targeting. Set once at the
## top of _behave for the WHOLE decision, so steer direction, range gates,
## terrain avoidance, line of sight, charge aim and hostile lead all agree on
## one target rather than each picking their own.
var _target_slot := 0
var _hit_weight: PackedByteArray
var _hit_flash: PackedFloat32Array
## Seconds of arrival left, per enemy. Non-zero means MATERIALISING: out of the
## grid, not steering, not behaving, not touched by zones, drawn as an effect
## rather than a body.
##
## Kept separate from _submerged rather than folded into it because _ambush
## writes that byte on its own schedule, and kernel_panic is both a mini-boss
## and an AMBUSHER — one flag would have the two states clobbering each other
## depending on tick order.
var _arriving: PackedFloat32Array
## _submerged OR _arriving, rebuilt whole every tick and handed to the grid.
## Rebuilt rather than OR-ed incrementally: an incremental union never clears,
## so an entity stays unqueryable forever after one arrival.
var _no_grid: PackedByteArray
var _submerged: PackedByteArray
## How many times this enemy's line has already divided.
## Knockback impulses, decayed each tick and added to velocity. Separate from
## `force`, which is recomputed from scratch every steer slice and would erase
## an impulse the tick after it landed.
var _knock: PackedVector2Array
var _split_gen: PackedInt32Array
## Paid out already, so a re-dispatched death cannot pay twice.
var _rewarded: PackedByteArray
var _pending_splits: Array = []
## Resolved once: these are table INDICES and looking them up per hit would put
## a linear scan of the enemy table in the damage path.
var _fork_bomb_index := -1
var _packet_filter_index := -1

## Set by the zone pass each tick and read by _eff_clock_speed, so a slow zone
## affects a player without a second timer: standing in it IS the duration. Per
## slot: 1 while standing in a slow zone.
var _zone_slow_player: PackedByteArray
## Per terrain zone rect (terrain.rects order): flips a corruption zone has
## made since it last recharged, and the seconds left of its dormancy (0 =
## charged). Simulation state: hashed and snapshotted. Sized by
## _allocate_zone_state after the terrain is generated — every peer plots the
## same terrain from the seed — and again by any suite that paints a zone.
var _zone_flips: PackedInt32Array
var _zone_recharge: PackedFloat32Array

func _allocate_zone_state() -> void:
	_zone_flips = PackedInt32Array(); _zone_flips.resize(terrain.rects.size())
	_zone_recharge = PackedFloat32Array(); _zone_recharge.resize(terrain.rects.size())

## An absorb pool granted in whole chunks when a shielding exploit fires.
##
## NOT integrity: it does not heal, it does not appear in the integrity ratio,
## and it is spent before armour and defence are ever consulted — a shield is
## something in the way, not toughness. Per slot.
var player_shield: PackedFloat32Array

## ON_LOW_INTEGRITY fires on the CROSSING, not while below the line. Without the
## latch it fires every tick spent under 40%, which is a DPS cliff and, on a
## defensive vector, an infinite shield. Per slot: 1 armed, 0 fired.
var _low_armed: PackedByteArray
var queue: HitQueue
## One Loadout per slot, null where the slot is ABSENT. Compiled into `resolved`
## at slot-strided global ids by _recompile.
var loadouts: Array = []
var director: SpawnDirector

var player_pos: PackedVector2Array
## Each player's position at the END of the previous tick. Same contract as
## Population.prev_pos — see there for why the render layer needs two states.
var player_prev_pos: PackedVector2Array
## Where to DRAW each player this frame: player_prev_pos lerped toward
## player_pos by the frame fraction. Recomputed once per _process and read by
## the camera and _draw, so the ship, the camera and the telegraphs aimed at it
## can never disagree about where it is.
var player_render_pos: PackedVector2Array
## Fraction through the current physics tick, clamped to [0,1]. 1.0 until the
## first _process, so anything that draws before one has run uses the newest
## simulated state rather than an empty past.
var _alpha := 1.0
## The merged base + meta player sheet, one Dictionary per slot. Derived in
## _ready from each roster row's counters, never from a declaration initialiser
## — a player with memory ranks would otherwise start every run at the base 100.
var _sheet: Array = []
var player_health: PackedFloat32Array
var player_iframe: PackedFloat32Array
## Whether ANY slot is still LIVE. The world guard reads this; a later task turns
## the no-LIVE case into a host-confirmed ending barrier.
var alive := true
var won := false
var subnet := 1

## What the run is DOING, as one fact.
##
## This was spread across `paused`, `won` and `_advance_pending`, which between
## them could describe states that cannot exist and could not describe the one
## that now does — cleared, still alive, waiting on the player to walk. The
## director steps in FIGHTING and in no other phase, which is exactly the
## property the old triple kept getting wrong.
## TRANSIT is gone with the corridor Terrain: there is no separate place to be
## any more, only a corridor you walk down that is part of the same arena.
enum Phase { FIGHTING, CLEARED }
var phase := Phase.FIGHTING

## Seconds from the boss kill until the arena is entirely gone. The deadline is
## the point: a cleared subnet you can stand in forever is a lull exactly where
## the run should be at its tensest.
const COLLAPSE_SECONDS := 75.0
var collapse_left := 0.0
## Ticks the corridor collapse has run since the arena finished. Drives the
## threshold past zero into the corridor's negative keys.
var _corridor_collapse_ticks := 0
var _route: PackedInt32Array = PackedInt32Array()
var _route_cell := -1
## director.spawned is per-SUBNET, because director.reset() zeroes it on every
## advance. The campaign total has to survive that.
var _spawned_before := 0

## Banking is INCREMENTAL now a run spans several subnets. SaveGame.bank()
## ACCUMULATES into the save, so handing it the running totals at every subnet
## clear would count subnet 01's kills three times over and hand out unlock
## milestones nobody earned. One primitive dictionary per slot; each process
## persists only its local slot's delta.
var _banked: Array = []

var level := 1
const XP_SCALE := 20
var xp := 0
var _xp_rem: int = 0
const SENTINEL_CAPTURE_RADIUS := 90.0
const SENTINEL_CAPTURE_TIME := 7.0
const SENTINEL_DRAIN_RATE := 1.5
const WORM_HEAD_INTEGRITY_BASE := 550.0
const WORM_SEGMENT_INTEGRITY_BASE := 80.0
const WORM_REGEN_INTERVAL := 12.0
const WORM_REGEN_BUDGET := 4
const WORM_MAX_SEGMENTS_BOSS := 10
const WORM_HEAD_REGEN_FRAC := 0.15
# The original 15 saturated nearly every beat in a busy four-player field.
# At 210 the same measured force crossings occupied 95/225 subdivisions,
# with gaps between bursts. This threshold affects presentation only.
const CHASE_JOSTLE_FORCE := 210.0
const FLANK_COMMIT_BIAS := 0.5
var _chase_jostling := PackedByteArray()
var _flank_arcing := PackedByteArray()
var _boss_row := -1
var _sentinel_spires_left := 0
var _sentinel_exposed := true
var _spire_progress := PackedFloat64Array([0, 0, 0, 0])
var _spire_captured := PackedByteArray([0, 0, 0, 0])
var _worm_regens_left := 0
var _worm_regen_timer := 0.0
var _worm_boss_hit_this_interval := false
var _root_cause_phase := 0
var _worm_boss_regen_flash := 0.0
var xp_needed := _xp_for(1)
var salvage := 0
## Kills and flips are attributed PER SLOT; salvage, level and XP are shared.
var kills: PackedInt32Array
var flips: PackedInt32Array
var pending_levels := 0
var paused := false:
	set(value):
		if paused != value: _clear_voice_edges()
		paused = value
## The PLAYER's pause, kept separate from `paused` on purpose. `paused` means
## "a modal offer is open" and four sites clear it unconditionally
## (choose_fusion, decline_fusion, choose_card, decline_card); sharing one bool
## would let a card decline release a pause it never took, and ui.gd's
## `not run.paused` force-hide would then strand a pending fusion.
var user_paused := false:
	set(value):
		if user_paused != value and _session != null and _session.role == NetworkSession.Role.SOLO:
			_clear_voice_edges()
		# The settings panel lives inside the pause menu, so leaving it is when a
		# changed comfort preference has to reach the live run.
		var closing: bool = user_paused and not value
		user_paused = value
		if closing:
			refresh_comfort_prefs()
var pickup_radius: PackedFloat32Array
## Presentation state. Pure, and deliberately not part of any simulation step.
var feel := Feel.new()
## Player preference, applied to the composed shake offset. Zero is a supported
## value: screen shake is one of the two effects here that can make a game
## unplayable rather than merely annoying. Loaded from prefs in _ready.
var _shake_pref := 1.0
## Whether floating damage numbers are drawn. Also a preference.
var _numbers_pref := true
## Ground chunks currently falling out of the world: [cell_top_left, elapsed].
## Presentation only — the cell is already void to the simulation the instant it
## is added, so nothing here can change what is walkable.
var _falling: Array = []
## Screen-edge damage flash, 1.0 at the moment of the hit. Read by ui.gd. This
## is the shake-INDEPENDENT damage tell, which is what makes shake = 0 a
## supported setting rather than a way to lose information.
var _vignette := 0.0
## Comfort and aim preferences, read by refresh_comfort_prefs. Aim assist only
## shapes the record this peer stages; the other two only shape what it draws.
var _aim_mode_pref := 0.0
var _flash_pref := 1.0
var _ally_fx_pref := 0.65
const AUTO_AIM_RANGE := 900.0
## The Test Bench. Set by enter_sandbox; SOLO only, so it never needs to agree
## with a peer. See SandboxController.
var sandbox_mode := false
var _sandbox: SandboxController = null
## Diegetic player cues, all frame-aged in _present and only drawn from.
var _hit_arcs: Array = []        # [world direction to the source, seconds left]
var _skill_rings: Array = []     # [teammate slot, seconds left]
var _skill_ready_pulse := 0.0
var _skill_was_cooling := false
const HIT_ARC_LIFE := 0.55
const MAX_HIT_ARCS := 6
const SKILL_RING_LIFE := 0.5
const SKILL_READY_PULSE := 0.35
## The canvas for what a swarm must never bury: hostile shots and the local
## player's own markers. Above the entity pools, below the standing objects.
var _clarity: Node2D
const CLARITY_Z := 4
## The camera at rest, and pulled back for the boss and the collapse.
const ZOOM_NORMAL := 1.15
const ZOOM_WIDE := ZOOM_NORMAL * 0.90
const ZOOM_EASE := 3.0
## Longest unscaled delta the presentation half will honour. Unclamped, a first
## frame, a scene load or an OS suspend would expire every live effect in one
## step.
const MAX_PRESENT_DT := 0.1
## Ticks of world-freeze still owed to the current hitstop. Decremented above the
## world-step guard; while nonzero the tick runs presentation and input intake
## but steps no simulation. Part of the deterministic tick — no wall clock, no
## process-global time scale — so every peer freezes for the same ticks on the
## same events.
var hitstop_ticks := 0
var _steer_phase := 0
## Diagnostic only: how many times each exploit's vector was emitted this tick.
var _trigger_fires := {}
## Time until each exploit may fire again. INTERVAL uses its own accumulator;
## this gates the EVENT triggers, which previously had no rate limit at all —
## ON_KILL fired once per adjudicated death, so in a swarm it ran continuously
## and was bounded only by the per-tick fire budget.
## One float per exploit. A fire arms it; _step2_integrate decays it. While it is
## live, that exploit's ward_* values count toward the player's effective stats —
## as a MAX across exploits, never a sum, because the same module is legal in
## several slots and summing would buy magnitude at no uptime cost.
var _ward_left: PackedFloat32Array
## Seconds until this exploit may grant its shield pool again; 0 means now.
var _shield_left: PackedFloat32Array
var _fire_cd: PackedFloat32Array
## Transient shot visuals. BROADCAST, BEAM and CHAIN resolve straight through
## the hit queue and drew nothing at all — you saw enemies die with no sign of
## what killed them. Bounded by the fire budget: MAX_EXPLOITS x 4 fires x FX_LIFE
## worth of ticks.
const FX_LIFE := 0.13
## Hit flash fades in about a sixth of a second — long enough to read at 60fps,
## short enough that a swarm under fire is not a white blob.
const HIT_FLASH_DECAY := 6.0

## How a chunk of floor leaves. Gravity in screen pixels: the drop accelerates,
## because a tile that slides down at a constant rate reads as a fade rather
## than as a fall.
const FALL_GRAVITY := 900.0
const FALL_LIFE := 1.6
const FALL_HEIGHT := 20.0
## Chunks alive at once. The collapse voids a whole frontier at a time and an
## uncapped list would draw the entire arena's worth of boxes on the last tick.
const MAX_FALLING := 220

## Indexed by the weight class in _hit_weight.
const HIT_SOUNDS := ["hit_light", "hit_medium", "hit_heavy"]

## A boss entrance, in two phases. The charge is long enough to read and move
## out of; the pop is short enough to feel like an impact rather than a fade.
## Not interruptible and not skippable — an arrival you can shoot through is not
## an entrance.
const ARRIVAL_CHARGE := 0.9
const ARRIVAL_POP := 0.25
const ARRIVAL_TOTAL := ARRIVAL_CHARGE + ARRIVAL_POP
## Transient fire visuals, one list, one entry per fire — except CHAIN, which
## appends one BOLT per resolved link, and the two non-fire rings (an arrival
## flash, kernel_panic's telegraph). MINE and ORBIT fires append nothing: they
## show through the glyphs and the orbiter trail. An estimate for the reader,
## not a capacity (the Array is unbounded, aged by life): per LIVE slot about
## MAX_EXPLOITS x max(FIRE_BUDGET, BURST_MAX) x (max chain_count + 1) entries.
## Entry: [kind, at, dir, radius, life, colour]. `dir` is a unit facing with
## `radius` the length for DASH, BEAM and WEDGE, and the full link OFFSET
## (to - from) for BOLT.
enum FxKind { RIPPLE, DASH, BOLT, BEAM, WEDGE, PULSE, BLAST }
var _fx: Array = []
var _order: PackedInt32Array
var _band_count: PackedInt32Array
const DEPTH_BANDS := 192

var thresholds: PackedFloat32Array
var enemy_types: Array
## Pre-cached flat arrays from `enemy_types` so hot per-enemy loops avoid
## Variant / Object property lookups.
var _enemy_speed: PackedFloat32Array
var _enemy_behaviour: PackedInt32Array
var _enemy_color: PackedColorArray
var _enemy_shaded_color: PackedColorArray
var _enemy_glyph: PackedFloat32Array
var _enemy_contact_dmg: PackedFloat32Array
## Preallocated zero-alloc spatial-hash scratch for `_merge_shard_tier`.
const MERGE_HASH_SIZE := 4096
const MERGE_HASH_MASK := MERGE_HASH_SIZE - 1
var _merge_head: PackedInt32Array
var _merge_next: PackedInt32Array
var _merge_cx: PackedInt32Array
var _merge_cy: PackedInt32Array
var _merge_touched: PackedInt32Array
var _merge_elig: PackedInt32Array
## Presentation dirty-tracking for static shards in `_update_renderers`.
var _shard_mm_pos: PackedVector2Array
var _shard_mm_tier: PackedInt32Array
var _shard_mm_count: int = 0
## Every slot's compiled exploits in ONE flat array of MAX_PLAYERS x MAX_EXPLOITS
## entries, indexed by global id `gid = slot * GID_STRIDE + exploit_index`.
## Entries are null where a slot has no exploit there. Projectile owners, hit
## queue sources, and the per-exploit arrays below all carry gids, so an event's
## owning build is one decode away and never confused between players.
var resolved: Array = []
const GID_STRIDE := Loadout.MAX_EXPLOITS
var _fire_acc: PackedFloat32Array
var _proj_owner: PackedInt32Array
var _proj_pierce: PackedInt32Array
var _proj_last: PackedInt32Array
## Remaining flight distance. This is the ONLY lifetime bound on a projectile.
## The old player-relative 1600-unit cull is gone: it was measured FROM THE
## PLAYER, so fleeing at a legal buffed clock_speed could cull a max-reach packet
## early and make reach silently inert exactly when you run away. Max travel is
## 832px, so projectiles now live shorter than they used to, not longer.
var _proj_dist_left: PackedFloat32Array
## A homing projectile binds its target ONCE, at spawn, and re-acquires only
## when that target dies. The naive version — a grid query per projectile per
## tick — is a second broadcast query per shot per frame, and it is what would
## move the perf gate. The generation guards a recycled slot; _proj_reacquire
## backs a miss off, or a shot over cleared ground re-queries every tick.
var _proj_target: PackedInt32Array
var _proj_target_gen: PackedInt32Array
var _proj_reacquire: PackedFloat32Array
## Mines and orbiters borrow the projectile population. Zero means "an ordinary
## projectile", so no branch is needed for the common case.
var _mine_left: PackedFloat32Array
var _orbit_left: PackedFloat32Array
var _orbit_phase: PackedFloat32Array
var _worm_id: PackedInt32Array
var _worm_seg: PackedInt32Array
var _worm_trail := {}          # worm id -> PackedVector2Array ring buffer
var _worm_cursor := {}         # worm id -> write index
var _next_worm_id := 1
var _botnet_ratio: PackedFloat32Array
var _botnet_life: PackedFloat32Array

var _buf: PackedInt32Array
## Beam selection scratch: the kept candidates and their projections, sized
## like _buf so the tick allocates nothing. Not simulation state.
var _beam_hits: PackedInt32Array
var _beam_keys: PackedFloat32Array
var _counts: PackedInt32Array
## Enemy fire.
##
## A second Population, and deliberately NOT in the entity grid: the only thing
## a hostile shot can hit is the player, so detection is one distance test per
## shot per tick rather than a grid insert plus a query. That also leaves the
## grid's tag space and rebuild cost untouched.
var hostiles: Population
var _hostile_life: PackedFloat32Array

var _pos_arrays: Array
var _skips: Array
## The module set each slot may draw cards from, derived from its counters.
var _unlocked: Array = []
## Headless tests drive the local player through this instead of the keyboard.
var input_override = null
## The aim the poll uses instead of the device, for headless drivers: null
## reads the device, a Vector2 (zero allowed) is the aim.
var aim_override = null
## Headless skill trigger seam beside input_override / aim_override.
var skill_override: bool = false
## Latched from Input skill press in _poll_local_input; cleared on submit.
var _skill_pressed_local: bool = false
## Mouse aim: the cursor's position in the iso plane (canvas space, the same
## space to_iso produces) as of its last motion event, and how long it keeps
## aiming after that. A countdown decremented in _process, not a clock read:
## the poll runs inside _physics_process and reads no clock.
const MOUSE_AIM_HOLD := 1.5
var _mouse_iso := Vector2.ZERO
var _mouse_aim_left := 0.0

func _unhandled_input(e: InputEvent) -> void:
	if e is InputEventMouseMotion:
		_mouse_iso = get_canvas_transform().affine_inverse() * (e as InputEventMouseMotion).position
		_mouse_aim_left = MOUSE_AIM_HOLD
## Set by a headless driver BEFORE the node enters the tree: the engine's own
## physics callback is disabled at ready, so every tick is the driver's explicit
## call. Godot re-enables _physics_process at ready, which is why a driver
## cannot simply clear it beforehand — and a stray engine tick would submit a
## record the driver then cannot replace.
var external_drive := false
## One WORLD direction per player slot. The local one is written once per tick
## by _poll_local_input, above the guard; read by the simulation from nowhere
## else. This is the seam a networked peer drives: a remote player is a slot
## whose entry arrives in a packet instead of from the InputMap, and the tick
## cannot tell the difference — which is the whole point.
var inputs: PackedVector2Array
## Each slot's applied AIM for the tick: a unit world vector, or zero for
## "face the way you move". Simulation state like `inputs`; sanitised and
## normalised at application so no record can set a facing that is not unit.
var aims: PackedVector2Array
## Per-slot Program id derived from the immutable session descriptor roster.
var _program: PackedStringArray
## Per-slot active skill simulation state (all SH: hashed and snapshotted).
var _skill_cd: PackedFloat32Array
var _skill_active: PackedFloat32Array
var _skill_dir: PackedVector2Array
var _virus_aura_acc: PackedFloat32Array
var _flags: PackedByteArray
var _rng := RandomNumberGenerator.new()
## One card/offer stream per POSSIBLE player slot, seeded independently from the
## descriptor. A player's card shuffles and block-payout rolls draw from their
## own slot's stream, so one player opening a card screen cannot shift the
## sequence another player sees. The shared simulation randomness — fork-bomb
## child offsets, miniboss spawn angles, shard scatter — lives on `_rng`.
var _card_rng: Array = []

## The immutable session this run derives itself from, and this peer's slot in
## it. Set by configure_session before _ready, or defaulted to a one-slot solo
## session when absent. Every RNG seed and every player's starting build is a
## function of descriptor.seed and the roster counters, nothing else.
var _session: NetworkSession = null
var local_slot := 0

## Stable per-stream salts added to descriptor.seed. Chosen so the shared and
## slot-zero streams reproduce the historical fixed seeds exactly — the solo
## campaign is bit-for-bit what it was — while each further card slot gets a
## well-separated stream. No stream calls randomize().
const _SEED_SIM := 0
const _SEED_BLOCK := 1
const _SEED_DIRECTOR := -1
const _SEED_TERRAIN := 0
const _SEED_CARD_STEP := 97

## The base seed a solo run derives every stream from. Chosen so the per-stream
## salts above reproduce the historical fixed seeds, keeping the offline campaign
## bit-for-bit unchanged. A network run gets its seed from the host instead.
const DEFAULT_SEED := 20260830

var _mm_enemy: MultiMeshInstance2D
var _mm_proj: MultiMeshInstance2D
var _mm_shard: MultiMeshInstance2D
var _mm_botnet: MultiMeshInstance2D
var _camera: Camera2D
## Held only so the void behind the arena can follow the subnet's palette.
var _world_env: Environment

# ---------------------------------------------------------------- the view ---
#
# The slot this SCREEN looks through: the local slot while it is LIVE, else a
# spectate target — the next LIVE slot in ascending order from the last one,
# or the local slot itself when nobody is LIVE. The camera, the culling
# rectangle and the depth bands follow it; the simulation never does — enemies
# target by census, and this is never hashed or snapshotted.

var view_slot := 0
var _spectate := -1

## One hue per screen-relative slot: index 0 is the local player's own hue,
## unchanged from solo; teammates take the rest in a fixed order, so a given
## teammate is the same colour on every frame of this screen.
const TEAM_HUES := [Color(0.9, 1.8, 1.3), Color(1.8, 1.4, 0.6),
	Color(1.1, 1.0, 1.9), Color(1.9, 0.9, 1.3)]
const HURT_HUE := Color(1.9, 0.8, 0.8)
const ABSENT_ALPHA := 0.35

func _next_live_from(from: int) -> int:
	for k in range(1, SessionRules.MAX_PLAYERS + 1):
		var s := (from + k) % SessionRules.MAX_PLAYERS
		if slot_state[s] == SlotState.LIVE:
			return s
	return -1

func _refresh_view() -> void:
	if slot_state[local_slot] == SlotState.LIVE:
		view_slot = local_slot
		_spectate = -1
		return
	if _spectate >= 0 and slot_state[_spectate] == SlotState.LIVE:
		view_slot = _spectate
		return
	_spectate = _next_live_from(local_slot)
	view_slot = _spectate if _spectate >= 0 else local_slot

## Confirm, with no offer owning it and this slot not LIVE: look through the
## next LIVE slot. Returns whether the view moved.
func cycle_spectate() -> bool:
	if slot_state[local_slot] == SlotState.LIVE:
		return false
	var n := _next_live_from(view_slot)
	if n < 0 or n == view_slot:
		return false
	_spectate = n
	view_slot = n
	return true

## The hue a slot wears on THIS screen.
func slot_hue(slot: int) -> Color:
	return TEAM_HUES[(slot - local_slot + SessionRules.MAX_PLAYERS) % SessionRules.MAX_PLAYERS]

## What the player pass draws, as [slot, colour, alpha, name]: every LIVE slot,
## the local one nameless in its own hue and a teammate in its hue with a name
## tag; an ABSENT slot dimmed where it parked; a DEAD slot not at all.
func player_draw_list() -> Array:
	var out := []
	for s in SessionRules.MAX_PLAYERS:
		if slot_state[s] == SlotState.DEAD:
			continue
		var row := _session.profile(s)
		if row.is_empty():
			continue
		var name := ""
		if s != local_slot:
			name = String(row.get("name", ""))
			if name == "":
				name = "slot %d" % s
		if slot_state[s] == SlotState.ABSENT:
			out.append([s, slot_hue(s), ABSENT_ALPHA, name + " (away)"])
			continue
		var c := slot_hue(s)
		if player_iframe[s] > 0.0:
			c = HURT_HUE
		out.append([s, c, 1.0, name])
	return out

## Bind the session this run derives itself from. Must be called before the node
## enters the tree, i.e. before _ready. Tests and the lobby use it; absent it,
## _ready builds a one-slot solo session so offline play needs no setup.
func configure_session(session: NetworkSession) -> void:
	_session = session
	_netlog.configure(session.local_slot, _ROLE_NAMES.get(session.role, "?"))

## Session diagnostics, off unless `--netlog` was passed. Reports what the tick
## already computed and is never read back by it: see NOT_IN_MANIFEST.
var _netlog := NetLog.new()
const _ROLE_NAMES := {NetworkSession.Role.SOLO: "solo",
	NetworkSession.Role.HOST: "host", NetworkSession.Role.CLIENT: "client"}

## The live transport, handed over by the lobby before _ready and reparented
## under this node. Polled ABOVE the world guard only; nothing below it, and
## nothing in input application, ever inspects it. Solo has none.
var _transport: Transport = null

func attach_transport(transport: Transport) -> void:
	_transport = transport
	transport.snapshot_received.connect(_on_snapshot)
	transport.peer_left.connect(_on_peer_left)
	transport.peer_joined.connect(_on_peer_joined)

# ------------------------------------------------------- parking, reconnect ---
#
# Roster changes are keyed by the TICK they apply at, never by arrival: the
# host names the tick, every peer applies the change at that tick, so a
# parked or returning slot is the same slot on every machine.

## The health a slot parked with, or -1 while it is not parked. ABSENT
## overwrites the sole slot_state, so this is what a return reads to decide
## LIVE or DEAD. Simulation state: hashed and snapshotted.
var _parked_health: PackedFloat32Array
## Host: slots whose controller is gone, to park at the first missing tick.
var _pending_park: Dictionary = {}
## slot -> T: apply ABSENT before consuming T.
var _pending_absent: Dictionary = {}
## slot -> T: apply PRESENT after consuming T. On a returnee this is the
## buffered PRESENT that arrived ahead of the snapshot: it cannot apply while
## the world is held for the restore, and it survives the restore because
## the manifest does not carry it.
var _pending_present: Dictionary = {}
## Host: reconnect HELLOs waiting for a free boundary, as [body, peer].
var _pending_hello: Array = []
var _reconnect_attempts := 0
var _reconnect_frames := 0
## Host: the last snapshot it serialised and the boundary it was for. The
## wire carries it; the suites, which pump the wire by hand, read it here.
var last_snapshot := PackedByteArray()
var last_snapshot_tick := -1
const RECONNECT_ATTEMPTS := 10
const RECONNECT_RETRY_FRAMES := 180

func _on_peer_left(id: int) -> void:
	if _session.ended:
		return
	if _netlog.enabled:
		var slot_of := -1
		if _transport != null and _transport.slot_of_peer.has(id):
			slot_of = int(_transport.slot_of_peer[id])
		_netlog.event("peer left id=%d slot=%d" % [id, slot_of])
	if _session.role == NetworkSession.Role.HOST:
		if _transport != null and _transport.slot_of_peer.has(id):
			request_park(int(_transport.slot_of_peer[id]))
		var hi := 0
		while hi < _pending_hello.size():
			if int(_pending_hello[hi][1]) == id:
				_pending_hello.remove_at(hi)
			else:
				hi += 1
		if not _session.reconnect.is_empty() and int(_session.reconnect["peer"]) == id:
			abort_reconnect()
	elif _session.role == NetworkSession.Role.CLIENT:
		_begin_reconnect()

func _on_peer_joined(_id: int) -> void:
	if _netlog.enabled:
		_netlog.event("peer joined id=%d" % _id)
	if _session.role != NetworkSession.Role.CLIENT or not _session.reconnecting \
			or _transport == null:
		return
	_transport.bind_peer(Transport.HOST_PEER, 0)
	var p := _session.profile(local_slot)
	_transport.send_control(Protocol.Message.HELLO, 0, {
		"protocol": SessionRules.PROTOCOL, "name": p.get("name", ""),
		"counters": p.get("counters", {}),
		"program": p.get("program", "operator"),
		"session_id": int(_session.descriptor.get("session_id", 0)),
		"slot": local_slot,
		"version": str(_session.descriptor.get("version", ""))})

## Client: the host is gone, or silent past the timeout. Stop, and HELLO for
## this original slot until it works or the attempts run out. There is no
## host migration.
func _begin_reconnect() -> void:
	if _session.role != NetworkSession.Role.CLIENT or _session.ended:
		return
	if _transport != null and _transport.relayed and _transport.relay_error == "closed":
		# The host closed the room: there is nothing to rejoin and no host
		# migration. Ten refused rejoins would end here anyway, half a
		# minute later, with the shell's "the host closed the room" lost
		# under a "lost the relay".
		_session.reconnecting = false
		_session.ended = true
		emit_signal("run_ended", false, 0)
		return
	_session.reconnecting = true
	_reconnect_frames = 0
	_reconnect_attempts += 1
	if _netlog.enabled:
		_netlog.event("reconnect attempt %d of %d" % [_reconnect_attempts,
			RECONNECT_ATTEMPTS])
	if _reconnect_attempts > RECONNECT_ATTEMPTS:
		_session.ended = true
		emit_signal("run_ended", false, 0)
		return
	if _transport != null:
		_transport.rejoin()

## A rejoin that never connects raises no signal; retry on a frame count.
## Above the guard and off the tick: reconnecting is transport, not simulation.
func _reconnect_step() -> void:
	if not _session.reconnecting or _transport == null:
		return
	if _transport.connected():
		_reconnect_frames = 0
		return
	_reconnect_frames += 1
	if _reconnect_frames >= RECONNECT_RETRY_FRAMES:
		_begin_reconnect()

## Host: this slot's controller is gone. It parks at the first tick the host
## holds no record for — every record it did send is relayed and applied.
func request_park(slot: int) -> void:
	if slot_state[slot] != SlotState.ABSENT:
		_pending_park[slot] = true

func _host_park_step() -> void:
	for slot in _pending_park.keys():
		if _pending_present.has(slot):
			continue                        # its return is announced: judge it after
		if slot_state[slot] == SlotState.ABSENT:
			_pending_park.erase(slot)
			continue
		if lockstep.has_record(slot, lockstep.executed):
			continue
		var t := lockstep.executed
		_pending_park.erase(slot)
		_pending_absent[slot] = t
		if _transport != null:
			_transport.send_control(Protocol.Message.ABSENT, t, {"slot": slot})
			if _transport.peer_of_slot.has(slot):
				_transport.drop_peer(int(_transport.peer_of_slot[slot]))

## Every peer, before consuming T: the slot leaves. Its health is remembered,
## its offers resolve, its progress banks once — the watermark on every peer,
## the save only where the slot is local — and if it was the last LIVE slot
## the run has a loss candidate.
func _park(slot: int) -> void:
	if slot_state[slot] == SlotState.ABSENT:
		return
	if _netlog.enabled:
		_netlog.event("park slot=%d tick=%d" % [slot, lockstep.executed])
	_parked_health[slot] = player_health[slot]
	slot_state[slot] = SlotState.ABSENT
	player_vel[slot] = Vector2.ZERO
	inputs[slot] = Vector2.ZERO
	_skill_cd[slot] = 0.0
	_skill_active[slot] = 0.0
	_skill_dir[slot] = Vector2.RIGHT
	_virus_aura_acc[slot] = 0.0
	_flags[slot] = 0
	if _magnet_slot == slot:
		_magnet_slot = -1
		_magnet_timer = 0.0
	_session.absent_ticks[slot] = lockstep.executed
	_resolve_offer_on_slot_exit(slot)
	_bank_slot(slot, false)
	var was := alive
	alive = _any_live()
	if was and not alive:
		_terminal(NetworkSession.Outcome.LOSS)

## Every peer, after consuming T: the slot is back. Positive parked health
## places it beside the LIVE slot nearest the arena centre, or at its own
## reserved pad when nobody is LIVE. Unsafe placement stays DEAD. A LIVE
## return requires records from T + 1, primed neutral through T + delay;
## sampling begins only after the restore. Zero parked health returns a DEAD
## spectator, included in a fresh ending check when needed.
func _return(slot: int, t: int) -> void:
	if slot_state[slot] != SlotState.ABSENT:
		return
	if _netlog.enabled:
		_netlog.event("return slot=%d tick=%d" % [slot, t])
	# A return faces right, whether it comes back LIVE or DEAD, so a slot
	# revived later never carries the facing it parked with.
	player_facing[slot] = Vector2.RIGHT
	_skill_cd[slot] = 0.0
	_skill_active[slot] = 0.0
	_skill_dir[slot] = Vector2.RIGHT
	_virus_aura_acc[slot] = 0.0
	_flags[slot] = 0
	var h := _parked_health[slot]
	_parked_health[slot] = -1.0
	var destination := Vector2.INF
	if h > 0.0:
		destination = _return_position(slot)
	var unsafe_return := h > 0.0 and not destination.is_finite()
	if h > 0.0 and not unsafe_return:
		player_pos[slot] = destination
		player_prev_pos[slot] = player_pos[slot]
		player_render_pos[slot] = player_pos[slot]
		player_vel[slot] = Vector2.ZERO
		player_iframe[slot] = 0.0
		player_health[slot] = h
		slot_state[slot] = SlotState.LIVE
		lockstep.mark_live(slot)
		lockstep.prime_slot(slot, t + 1, t + lockstep.delay)
		# Somebody is LIVE again: whatever no-LIVE verdict this peer held is
		# void. A win stands.
		if _session.end_outcome == NetworkSession.Outcome.LOSS:
			_session.end_outcome = NetworkSession.Outcome.NONE
	else:
		player_health[slot] = 0.0
		slot_state[slot] = SlotState.DEAD
		lockstep.mark_present(slot)
		lockstep.mark_dead(slot)
		# Prime the returning slot's window even when DEAD so a subnet-clear
		# DEAD -> LIVE reboot within `delay` ticks cannot deadlock lockstep.
		lockstep.prime_slot(slot, t + 1, t + lockstep.delay)
	alive = _any_live()
	if _session.role == NetworkSession.Role.HOST:
		_session.clear_latch()
		_session.last_present_tick = t
		# A DEAD returnee is in the PRESENT roster from here, but it cannot
		# report for a check tick it never reached: the open check is reissued
		# at a fresh tick so its report counts.
		if _session.end_check_tick >= 0 and slot_state[slot] == SlotState.DEAD:
			_session.clear_end_check()
			_session.end_candidate_pending = _session.end_outcome != NetworkSession.Outcome.NONE
	if unsafe_return and not alive and not won:
		_terminal(NetworkSession.Outcome.LOSS)

## Returns are rare, tick-owned placement work. Never use nearest_open's enemy
## fallback: it deliberately returns blocked input when its search is exhausted.
func _return_position(slot: int) -> Vector2:
	var centre := terrain.arena().get_center()
	var anchor := Vector2.INF
	var best := INF
	for s in SessionRules.MAX_PLAYERS:
		if slot_state[s] == SlotState.LIVE:
			var d := player_pos[s].distance_squared_to(centre)
			if d < best:
				best = d
				anchor = player_pos[s]
	if not anchor.is_finite():
		var reserved := terrain.spawner_pos(terrain.current, slot)
		return reserved if terrain.spawn_is_safe(reserved, PLAYER_RADIUS, terrain.current) \
			else Vector2.INF
	# Cell-sized square rings cover every nearby candidate, not just eight rays.
	# The order is independent of local_slot and of network arrival order.
	for ring in range(1, Terrain.OPEN_SEARCH_RINGS + 1):
		for y in range(-ring, ring + 1):
			for x in range(-ring, ring + 1):
				if absi(x) != ring and absi(y) != ring:
					continue
				var p := anchor + Vector2(x, y) * Terrain.CELL
				if _return_point_clear(p) and _return_path_clear(anchor, p):
					return p
	return Vector2.INF

func _return_point_clear(p: Vector2) -> bool:
	if not terrain.spawn_is_safe(p, PLAYER_RADIUS):
		return false
	var separation := maxf(Terrain.SPAWN_SEPARATION, PLAYER_RADIUS * 2.0)
	for s in SessionRules.MAX_PLAYERS:
		if slot_state[s] == SlotState.LIVE \
				and p.distance_squared_to(player_pos[s]) < separation * separation:
			return false
	return true

func _return_path_clear(from: Vector2, to: Vector2) -> bool:
	var steps := int(ceilf(from.distance_to(to) / (Terrain.CELL * 0.5)))
	for k in range(1, steps + 1):
		var p := from.lerp(to, float(k) / float(steps))
		if terrain.cell_index(p) < 0 or terrain.is_solid(p) or terrain.is_void(p):
			return false
	return true

## Host: a HELLO after START. Accepted only for this session, an ABSENT slot
## the roster holds, and before END; then the return is announced at a fresh
## boundary R: RESYNC(R) — flagged when it clears a no-LIVE barrier — and
## PRESENT(slot, R) to everyone, WELCOME with the immutable descriptor to the
## returnee. Returns the slot, or -1 when refused.
func accept_reconnect(body: Dictionary, peer: int) -> int:
	var es := _session
	if es.ended or es.recovering() or not es.reconnect.is_empty():
		return -1
	var slot := es.admit(body, peer)
	if slot < 0 or slot_state[slot] != SlotState.ABSENT or _parked_health[slot] < 0.0:
		if slot >= 0:
			es.remove_peer(peer)
		if _transport != null:
			_transport.drop_peer(peer)
		return -1
	var r := lockstep.executed + lockstep.delay + Protocol.BOUNDARY_MARGIN
	es.reconnect = {"slot": slot, "peer": peer, "tick": r}
	if _parked_health[slot] > 0.0 and not _any_live():
		es.pending_live_return = [slot, r]
	# Only a LIVE return voids a no-LIVE barrier. A DEAD one leaves it standing
	# and joins its roster.
	var clears := _parked_health[slot] > 0.0 and es.end_check_tick >= 0 \
		and es.end_outcome != NetworkSession.Outcome.WIN
	if clears:
		es.cancel_no_live_check()
	if _netlog.enabled:
		_netlog.event("reconnect accept slot=%d boundary=%d" % [slot, r])
	es.announce_resync(r, PackedInt32Array([slot]))
	_pending_present[slot] = r
	if _transport != null:
		_transport.send_control(Protocol.Message.WELCOME, 0,
			{"descriptor": es.descriptor, "slot": slot}, peer)
		_transport.send_control(Protocol.Message.RESYNC, r, {"clears_end": clears})
		_transport.send_control(Protocol.Message.PRESENT, r, {"slot": slot})
		# In relayed mode, broadcast only walks slot_of_peer, which does not
		# contain the returnee until r + 1. Send RESYNC/PRESENT directly too.
		if _transport.relayed and not _transport.slot_of_peer.has(peer):
			_transport.send_control(Protocol.Message.RESYNC, r, {"clears_end": clears}, peer)
			_transport.send_control(Protocol.Message.PRESENT, r, {"slot": slot}, peer)
	return slot

## Host: the returnee vanished before its boundary. The latch clears and
## no-LIVE is judged again at once; PRESENT was already announced, so the
## slot returns unmanned at R + 1 and parks again at its first missing tick.
func abort_reconnect() -> void:
	var es := _session
	if es.reconnect.is_empty():
		return
	var slot := int(es.reconnect["slot"])
	es.reconnect = {}
	es.clear_latch()
	_pending_park[slot] = true
	if not _any_live() and es.end_outcome == NetworkSession.Outcome.LOSS:
		es.end_candidate_pending = true

func _host_hello_step() -> void:
	while not _pending_hello.is_empty():
		if _session.recovering() or not _session.reconnect.is_empty():
			return
		var e: Array = _pending_hello.pop_front()
		accept_reconnect(e[0], int(e[1]))

## The roster changes due this tick, above the guard: parks before the tick
## they name is consumed, returns after.
func _roster_step() -> void:
	if _session.role == NetworkSession.Role.HOST:
		_host_park_step()
		_host_hello_step()
	for slot in _pending_absent.keys():
		if lockstep.executed >= int(_pending_absent[slot]):
			_pending_absent.erase(slot)
			_park(slot)
	for slot in SessionRules.MAX_PLAYERS:
		if not _pending_present.has(slot):
			continue
		var t := int(_pending_present[slot])
		if lockstep.executed >= t + 1:
			_pending_present.erase(slot)
			_return(slot, t)

# ---------------------------------------------------------------- recovery ---
#
# Desync recovery, host-authoritative. Every CHECKSUM_INTERVAL ticks each peer
# reports a hash; the host's ring compares them. On the first disagreement the
# host names a FUTURE boundary R = executed + delay + 3, tells everyone, keeps
# simulating, and when it has executed exactly through R — with every LIVE
# slot's records for (R, R + delay] in hand — it serialises once and sends the
# snapshot only to the peers that disagreed. Those restore to the state after
# R and resume at R + 1; everyone else never rewinds. The host is the
# authority: if it is the one that diverged, the others are brought to it.
# Three divergences end the session with every offending tick in the report.
#
# These methods are driven by the tick above the guard when a transport is
# attached, and directly by the recovery suite, which pumps messages by hand.

## Host: look for a divergence and announce a boundary. Returns the boundary
## tick announced this call, or -1.
func host_detect_desync() -> int:
	if _session.role != NetworkSession.Role.HOST or _session.terminated:
		return -1
	var d := lockstep.desync_at()
	if d < 0:
		return -1
	# Which slots disagreed with the host at that tick.
	var rec: Dictionary = lockstep._checksums[d]
	var hashes: PackedInt64Array = rec["hashes"]
	var mask := int(rec["mask"])
	var mine := hashes[local_slot] if (mask & (1 << local_slot)) != 0 else 0
	var targets := PackedInt32Array()
	for s in SessionRules.MAX_PLAYERS:
		if (mask & (1 << s)) != 0 and s != local_slot and hashes[s] != mine:
			targets.append(s)
	lockstep.prune_checksums(d)
	if _session.record_desync(d):
		_terminate()
		return -1
	var r := lockstep.executed + lockstep.delay + Protocol.BOUNDARY_MARGIN
	_netlog.desync(d, targets)
	_netlog.resync(r, lockstep.executed)
	_session.announce_resync(r, targets)
	if _transport != null:
		_transport.send_control(Protocol.Message.RESYNC, r, {"clears_end": false})
	return r

## Any peer: a boundary was announced. Records past it are retained by the
## transport until the boundary resolves.
func announce_resync(r: int) -> void:
	if _session.announce_resync(r):
		_netlog.resync(r, lockstep.executed)
		if _transport != null:
			_transport.arm_boundary(r)

## Host: serialise for the active boundary once it has executed exactly through
## R and holds the window. Returns the snapshot bytes when produced this call,
## an empty array otherwise. Sends the snapshot to each target peer when a
## transport is attached.
func host_try_snapshot() -> PackedByteArray:
	var r := _session.resync_tick
	if r < 0 or _session.resync_sent or lockstep.executed != r + 1:
		return PackedByteArray()
	if not lockstep.has_window(r):
		return PackedByteArray()
	var bytes := serialize_state(r)
	_session.resync_sent = true
	last_snapshot = bytes
	last_snapshot_tick = r
	_netlog.snapshot_sent(r, bytes.size(), _session.resync_targets)
	# A returning peer joins the relay set in the SAME frame the state is
	# serialised, so no relayed record falls between the snapshot and the
	# first relay it receives.
	if not _session.reconnect.is_empty() and int(_session.reconnect["tick"]) == r:
		if _transport != null:
			_transport.bind_peer(int(_session.reconnect["peer"]), int(_session.reconnect["slot"]))
		_session.reconnect = {}
	if _transport != null:
		for s in _session.resync_targets:
			if _transport.peer_of_slot.has(s):
				_transport.send_snapshot(int(_transport.peer_of_slot[s]), r, bytes)
	# The host's part is done; a queued repair becomes active.
	_session.clear_resync()
	return bytes

## Any peer: a snapshot for boundary R. A successful restore resumes at R + 1
## with every retained record merged; a refused one leaves the run untouched.
func apply_snapshot(bytes: PackedByteArray, r: int) -> bool:
	if not restore_state(bytes, r):
		_netlog.snapshot_applied(r, false)
		return false
	_netlog.snapshot_applied(r, true)
	if _transport != null:
		_transport.release_boundary()
	_session.clear_resync()
	# A returnee is back in the session the moment its restore commits.
	_session.reconnecting = false
	_reconnect_attempts = 0
	return true

func _on_snapshot(tick_label: int, bytes: PackedByteArray) -> void:
	if _session.role == NetworkSession.Role.HOST:
		return
	apply_snapshot(bytes, tick_label)

## The per-tick recovery bookkeeping, above the guard. The host holds at R + 1
## until it can serialise; a correct client drops its boundary once the window
## is behind it and no snapshot came.
func _recovery_step() -> void:
	if _session.role == NetworkSession.Role.HOST:
		host_detect_desync()
		host_try_snapshot()
	elif _session.resync_tick >= 0 \
			and lockstep.executed > _session.resync_tick + lockstep.delay + Lockstep.RING / 2:
		if _transport != null:
			_transport.release_boundary()
		_session.clear_resync()

## Whether the host must hold this tick: it has executed through R and is
## waiting for the window to fill before it can serialise state-after-R.
func _holding_for_snapshot() -> bool:
	return _session.role == NetworkSession.Role.HOST and _session.resync_tick >= 0 \
		and not _session.resync_sent and lockstep.executed == _session.resync_tick + 1

## Three divergences: the session is over. The host says so; the world stops.
func _terminate() -> void:
	_session.terminated = true
	_session.ended = true
	if _transport != null and _transport.is_host:
		_transport.send_control(Protocol.Message.END, tick,
			{"outcome": NetworkSession.Outcome.TERMINATED, "hash": 0})
	emit_signal("run_ended", false, 0)

# ------------------------------------------------------------------ ending ---
#
# `run_ended` has exactly two sources: the solo candidate tick, and the host's
# END. Every terminal state a peer reaches in a session is a CANDIDATE — the
# world holds below the guard, lockstep keeps consuming above it, this peer's
# records go neutral — and the host confirms it through every PRESENT peer's
# report at a future check tick. A false local ending is therefore repaired,
# not announced. These methods are driven by the tick when a transport is
# attached and directly by the ending suite, which pumps messages by hand.

## The one Security Level write. The Test Bench earns nothing.
func _record_win() -> void:
	if not sandbox_mode:
		SaveGame.record_win_security(security_level)

## A terminal state was reached here: nobody LIVE, or the campaign won.
func _terminal(outcome: int) -> void:
	var es := _session
	if es.ended or es.terminated:
		return
	if es.role == NetworkSession.Role.SOLO:
		# Nobody to confirm with: solo ends on the candidate tick.
		es.ended = true
		es.end_outcome = outcome
		if outcome == NetworkSession.Outcome.WIN:
			_record_win()
		emit_signal("run_ended", outcome == NetworkSession.Outcome.WIN,
			salvage if outcome == NetworkSession.Outcome.WIN else 0)
		return
	es.end_outcome = outcome
	if es.role == NetworkSession.Role.HOST:
		# A no-LIVE verdict is suppressed while a LIVE return is latched: the
		# returning slot will make somebody LIVE at its boundary.
		if outcome == NetworkSession.Outcome.LOSS and es.latched():
			return
		es.end_candidate_pending = true
	elif _transport != null:
		_transport.send_control(Protocol.Message.END_CANDIDATE, tick,
			{"outcome": outcome, "hash": 0})

## Slots other than this one whose controller is PRESENT (LIVE or DEAD).
func _present_remote_count() -> int:
	var n := 0
	for s in SessionRules.MAX_PLAYERS:
		if s != local_slot and slot_state[s] != SlotState.ABSENT:
			n += 1
	return n

## Host: a client's END_CANDIDATE, or — when its tick names the open check —
## that client's report for it.
func receive_end_candidate(slot: int, at_tick: int, outcome: int, hash_value: int) -> void:
	var es := _session
	if es.end_check_tick >= 0 and at_tick == es.end_check_tick:
		es.end_reports[slot] = [hash_value, outcome]
		return
	# A no-LIVE candidate is refused while a LIVE return is latched, and stale
	# when it names a tick at or before the last PRESENT — equality included,
	# because PRESENT(T) applies only after T is consumed. A win is neither.
	if outcome == NetworkSession.Outcome.LOSS \
			and (es.latched() or at_tick <= es.last_present_tick):
		return
	es.end_candidate_pending = true

## Any peer: the host opened a check at C.
func receive_end_check(c: int) -> void:
	_session.open_end_check(c)

## A client: the host confirmed. This is the one place a session emits
## run_ended.
func receive_end(_c: int, outcome: int) -> void:
	var es := _session
	if es.ended:
		return
	es.ended = true
	if outcome == NetworkSession.Outcome.TERMINATED:
		es.terminated = true
		emit_signal("run_ended", false, 0)
		return
	if outcome == NetworkSession.Outcome.WIN:
		_record_win()
	emit_signal("run_ended", outcome == NetworkSession.Outcome.WIN,
		salvage if outcome == NetworkSession.Outcome.WIN else 0)

## Host: END. Reliable, to everyone, once.
func _confirm_end(outcome: int) -> void:
	var es := _session
	var c := es.end_check_tick
	es.ended = true
	es.clear_end_check()
	es.end_candidate_pending = false
	if _transport != null:
		_transport.send_control(Protocol.Message.END, c, {"outcome": outcome, "hash": 0})
	if outcome == NetworkSession.Outcome.WIN:
		_record_win()
	emit_signal("run_ended", outcome == NetworkSession.Outcome.WIN,
		salvage if outcome == NetworkSession.Outcome.WIN else 0)

## Host: judge the open check once every PRESENT slot has reported. Returns
## "" while waiting, "end" when it confirmed, "clear" when everyone agreed
## nobody is terminal, and "resync" when it scheduled a repair.
func evaluate_end_check() -> String:
	var es := _session
	var c := es.end_check_tick
	if c < 0 or not es.end_reports.has(local_slot):
		return ""
	var overdue := lockstep.executed > c + Lockstep.RING / 2
	for s in SessionRules.MAX_PLAYERS:
		if slot_state[s] != SlotState.ABSENT and not es.end_reports.has(s):
			if overdue:
				# A connected peer stopped responding to the ending barrier past
				# half a ring: park it so the session cannot deadlock forever.
				request_park(s)
			return ""
	var mine: Array = es.end_reports[local_slot]
	var targets := PackedInt32Array()
	for s in SessionRules.MAX_PLAYERS:
		if s == local_slot or not es.end_reports.has(s):
			continue
		var r: Array = es.end_reports[s]
		if r[0] != mine[0] or r[1] != mine[1]:
			targets.append(s)
	if targets.is_empty():
		if es.end_outcome != NetworkSession.Outcome.NONE:
			_confirm_end(es.end_outcome)
			return "end"
		es.clear_end_check()
		es.end_candidate_pending = false
		return "clear"
	# Disagreement: the authority rule at a FRESH future boundary — the host may
	# already be past C and keeps no snapshot of it. A terminal host repairs the
	# others to its terminal state and checks again; a nonterminal host repairs
	# the false-ending client and play resumes.
	es.clear_end_check()
	if es.record_desync(c):
		_terminate()
		return "terminated"
	var r := lockstep.executed + lockstep.delay + Protocol.BOUNDARY_MARGIN
	es.announce_resync(r, targets)
	if _transport != null:
		_transport.send_control(Protocol.Message.RESYNC, r, {"clears_end": false})
	es.end_candidate_pending = es.end_outcome != NetworkSession.Outcome.NONE
	return "resync"

## The per-tick ending bookkeeping, above the guard: report at C + 1, and, as
## host, open checks for candidates and judge the open one.
func _ending_step() -> void:
	var es := _session
	if es.role == NetworkSession.Role.SOLO or es.ended or es.terminated:
		return
	if es.end_check_tick >= 0 and not es.end_reported \
			and lockstep.executed == es.end_check_tick + 1:
		es.end_reported = true
		var h := _state_hash()
		es.end_report = [es.end_check_tick, h, es.end_outcome]
		if es.role == NetworkSession.Role.HOST:
			receive_end_candidate(local_slot, es.end_check_tick, es.end_outcome, h)
		elif _transport != null:
			_transport.send_control(Protocol.Message.END_CANDIDATE, es.end_check_tick,
				{"outcome": es.end_outcome, "hash": h})
	if es.role != NetworkSession.Role.HOST:
		return
	if es.end_check_tick < 0:
		if es.end_candidate_pending and not es.recovering() \
				and not (es.latched() and es.end_outcome != NetworkSession.Outcome.WIN):
			if _present_remote_count() == 0:
				# Nobody to confirm with: the host's own candidate is the verdict.
				if es.end_outcome != NetworkSession.Outcome.NONE:
					es.open_end_check(tick)
					_confirm_end(es.end_outcome)
				else:
					es.end_candidate_pending = false
				return
			var c := lockstep.executed + lockstep.delay + Protocol.BOUNDARY_MARGIN
			es.open_end_check(c)
			if _transport != null:
				_transport.send_control(Protocol.Message.END_CHECK, c, {})
		return
	evaluate_end_check()

## The LIVE slots whose record for the next tick has not arrived, for the HUD's
## stall notice once _stalled_ticks passes STALL_NOTICE. Slot names come from
## the screen side via _session.profile.
func missing_slots() -> PackedInt32Array:
	return lockstep.missing(lockstep.executed)

## A one-slot solo session carrying this profile's own counters, the default
## seed, delay zero, and no choice timeout.
func _default_solo_session() -> NetworkSession:
	var profile := {
		"slot": 0,
		"name": "",
		"counters": SaveGame.session_counters(),
		"program": SaveGame.string_pref("program"),
	}
	var pr := SaveGame.prefs()
	var turbo := float(pr.get("turbo", 0.0)) > 0.5
	var sec := clampi(int(pr.get("security_level", 0.0)), 0, SaveGame.max_security())
	var desc := NetworkSession.validate_descriptor(
		NetworkSession.solo_descriptor(profile, DEFAULT_SEED, "", turbo, sec))
	return NetworkSession.create(desc, 0, NetworkSession.Role.SOLO)

## The session's numbers, once. Here rather than at the six run_ended sites:
## the run leaves the tree however it ended, including an abandon.
func _exit_tree() -> void:
	_netlog.summary(tick)

func _ready() -> void:
	if _session == null:
		configure_session(_default_solo_session())
	local_slot = _session.local_slot
	var base: int = int(_session.descriptor.get("seed", 0))
	_rng.seed = base + _SEED_SIM
	_block_rng.seed = base + _SEED_BLOCK
	_route_rng.seed = base + 87139
	_card_rng.resize(SessionRules.MAX_PLAYERS)
	for s in SessionRules.MAX_PLAYERS:
		var cr := RandomNumberGenerator.new()
		cr.seed = base + s * _SEED_CARD_STEP
		_card_rng[s] = cr
	enemy_types = EnemyTable.all()
	_boss_row = EnemyTable.boss_index(subnet)
	for number in range(1, SpawnDirector.CAMPAIGN_SUBNETS + 1):
		if EnemyTable.boss_index(number) < 0:
			_refuse_generation("Missing required boss identity")
			return
	thresholds = PackedFloat32Array()
	thresholds.resize(enemy_types.size())
	_refresh_thresholds()

	# A window that follows the PARTY, not the arena. See Grid._init: every query
	# in this game is near a player, so indexing the whole map spends per-tick
	# work on ground nobody is standing on. Preallocated for the MAX_WINDOW cap a
	# fully spread party needs; the live rect is sized down to the party's
	# bounding box each tick, so solo still rebuilds a 3200 square.
	grid = Grid.new(Vector2.ZERO,
		Vector2(SessionRules.MAX_WINDOW, SessionRules.MAX_WINDOW), CELL,
		MAX_ENEMIES + MAX_PROJECTILES + MAX_SHARDS + MAX_BOTNET + 1)
	enemies = Population.new(MAX_ENEMIES)
	projectiles = Population.new(MAX_PROJECTILES)
	shards = Population.new(MAX_SHARDS)
	botnet = Population.new(MAX_BOTNET)
	hostiles = Population.new(MAX_HOSTILES)
	_hostile_life = PackedFloat32Array(); _hostile_life.resize(MAX_HOSTILES)
	# Four players can generate four parties' worth of events in one tick, so the
	# event budget scales with the player cap. Sized generously enough that
	# queue.dropped stays zero even at the worst-case fixture; a nonzero value is
	# a determinism bug, not a tuning knob.
	queue = HitQueue.new(EVENT_BUDGET * SessionRules.MAX_PLAYERS, MAX_ENEMIES)
	director = SpawnDirector.new(base + _SEED_DIRECTOR)
	# The WHOLE campaign, plotted before the first frame: three arenas and the
	# corridors between them on one grid. Generated from the player's start,
	# because the spawn-safe margin is measured from wherever they actually are.
	_allocate_slots()
	_players = maxi(1, _session.descriptor.get("roster", []).size())
	director.rate_mult = float(_players)
	_flow = []
	for _s in SessionRules.MAX_PLAYERS:
		_flow.append(FlowField.new())
	_modules = ModuleTable.all()
	for mi in _modules.size():
		_module_index[_modules[mi].id] = mi
	_recipes = RecipeTable.all()
	for ri in _recipes.size():
		_recipe_index[_recipes[ri].fused.id] = ri
	_build_manifest()
	terrain = _make_subnet_terrain(subnet, route_active)
	var spawn_error := terrain.generation_error
	if spawn_error.is_empty(): spawn_error = terrain.validate_spawners(PLAYER_RADIUS)
	if not spawn_error.is_empty():
		_refuse_generation(spawn_error)
		return
	_allocate_zone_state()

	_buf = PackedInt32Array(); _buf.resize(1024)
	_beam_hits = PackedInt32Array(); _beam_hits.resize(_buf.size())
	_beam_keys = PackedFloat32Array(); _beam_keys.resize(_buf.size())
	_counts = PackedInt32Array(); _counts.resize(4)
	_pos_arrays = [null, null, null, null]
	_skips = [null, null, null, null]
	var gids := SessionRules.MAX_PLAYERS * GID_STRIDE
	_fire_acc = PackedFloat32Array(); _fire_acc.resize(gids)
	_fire_cd = PackedFloat32Array(); _fire_cd.resize(gids)
	_ward_left = PackedFloat32Array(); _ward_left.resize(gids)
	_shield_left = PackedFloat32Array(); _shield_left.resize(gids)
	_exploit_dmg = PackedFloat32Array(); _exploit_dmg.resize(gids)
	_exploit_kills = PackedInt32Array(); _exploit_kills.resize(gids)
	_exploit_flips = PackedInt32Array(); _exploit_flips.resize(gids)
	_proj_owner = PackedInt32Array(); _proj_owner.resize(MAX_PROJECTILES)
	_proj_pierce = PackedInt32Array(); _proj_pierce.resize(MAX_PROJECTILES)
	_proj_last = PackedInt32Array(); _proj_last.resize(MAX_PROJECTILES)
	_proj_dist_left = PackedFloat32Array(); _proj_dist_left.resize(MAX_PROJECTILES)
	_proj_target = PackedInt32Array(); _proj_target.resize(MAX_PROJECTILES)
	_proj_target_gen = PackedInt32Array(); _proj_target_gen.resize(MAX_PROJECTILES)
	_proj_reacquire = PackedFloat32Array(); _proj_reacquire.resize(MAX_PROJECTILES)
	_mine_left = PackedFloat32Array(); _mine_left.resize(MAX_PROJECTILES)
	_orbit_left = PackedFloat32Array(); _orbit_left.resize(MAX_PROJECTILES)
	_orbit_phase = PackedFloat32Array(); _orbit_phase.resize(MAX_PROJECTILES)
	_slow_left = PackedFloat32Array(); _slow_left.resize(MAX_ENEMIES)
	_ai_phase = PackedInt32Array(); _ai_phase.resize(MAX_ENEMIES)
	_chase_jostling.resize(MAX_ENEMIES)
	_flank_arcing.resize(MAX_ENEMIES)
	_ai_timer = PackedFloat32Array(); _ai_timer.resize(MAX_ENEMIES)
	_ai_aim = PackedVector2Array(); _ai_aim.resize(MAX_ENEMIES)
	_enemy_target = PackedInt32Array(); _enemy_target.resize(MAX_ENEMIES)
	_enemy_target.fill(-1)
	_live_pos = PackedVector2Array()
	_live_of = PackedInt32Array()
	_spawn_hp = PackedFloat32Array(); _spawn_hp.resize(MAX_ENEMIES)
	# Weight class per enemy TYPE, resolved once. Base integrity rather than
	# spawn HP: solidity is what a thing IS, and scaling by subnet would make
	# every daemon sound like a boss by subnet 03. The table falls naturally
	# into three groups — worm/daemon/tracer/probe at 6-16, the mid tier at
	# 34-70, mini-bosses and ICE at 170-700.
	_hit_weight = PackedByteArray()
	_hit_weight.resize(enemy_types.size())
	_enemy_speed = PackedFloat32Array(); _enemy_speed.resize(enemy_types.size())
	_enemy_behaviour = PackedInt32Array(); _enemy_behaviour.resize(enemy_types.size())
	_enemy_color = PackedColorArray(); _enemy_color.resize(enemy_types.size())
	_enemy_shaded_color = PackedColorArray(); _enemy_shaded_color.resize(enemy_types.size())
	_enemy_glyph = PackedFloat32Array(); _enemy_glyph.resize(enemy_types.size())
	_enemy_contact_dmg = PackedFloat32Array(); _enemy_contact_dmg.resize(enemy_types.size())
	for wi in enemy_types.size():
		var et = enemy_types[wi]
		var hp0: float = et.integrity
		_hit_weight[wi] = 0 if hp0 < 20.0 else (1 if hp0 < 80.0 else 2)
		_enemy_speed[wi] = et.speed
		_enemy_behaviour[wi] = et.behaviour
		_enemy_color[wi] = et.color
		_enemy_shaded_color[wi] = et.color * 1.15
		_enemy_glyph[wi] = float(et.glyph)
		_enemy_contact_dmg[wi] = et.contact_damage
	_merge_head = PackedInt32Array(); _merge_head.resize(MERGE_HASH_SIZE); _merge_head.fill(-1)
	_merge_next = PackedInt32Array(); _merge_next.resize(MAX_SHARDS)
	_merge_cx = PackedInt32Array(); _merge_cx.resize(MAX_SHARDS)
	_merge_cy = PackedInt32Array(); _merge_cy.resize(MAX_SHARDS)
	_merge_touched = PackedInt32Array(); _merge_touched.resize(MAX_SHARDS)
	_merge_elig = PackedInt32Array(); _merge_elig.resize(MAX_SHARDS)
	_shard_mm_pos = PackedVector2Array(); _shard_mm_pos.resize(MAX_SHARDS)
	_shard_mm_tier = PackedInt32Array(); _shard_mm_tier.resize(MAX_SHARDS)
	_shard_mm_count = 0
	_is_miniboss_type = PackedByteArray()
	_is_miniboss_type.resize(enemy_types.size())
	_execute_immune_type = PackedByteArray()
	_execute_immune_type.resize(enemy_types.size())
	for mi_t in enemy_types.size():
		var is_mb: bool = enemy_types[mi_t].id in SpawnDirector.MINIBOSS_IDS
		_is_miniboss_type[mi_t] = 1 if is_mb else 0
		_execute_immune_type[mi_t] = 1 if (is_mb or enemy_types[mi_t].id in EnemyTable.BOSS_IDS) else 0
	_hit_flash = PackedFloat32Array(); _hit_flash.resize(MAX_ENEMIES)
	_arriving = PackedFloat32Array(); _arriving.resize(MAX_ENEMIES)
	_no_grid = PackedByteArray(); _no_grid.resize(MAX_ENEMIES)
	_submerged = PackedByteArray(); _submerged.resize(MAX_ENEMIES)
	_knock = PackedVector2Array(); _knock.resize(MAX_ENEMIES)
	_split_gen = PackedInt32Array(); _split_gen.resize(MAX_ENEMIES)
	_rewarded = PackedByteArray(); _rewarded.resize(MAX_ENEMIES)
	for _k in enemy_types.size():
		if enemy_types[_k].id == &"fork_bomb":
			_fork_bomb_index = _k
		elif enemy_types[_k].id == &"packet_filter":
			_packet_filter_index = _k
		elif enemy_types[_k].id == &"tracer":
			_tracer_index = _k
		elif enemy_types[_k].id == &"data_courier":
			_courier_index = _k
	_slow_factor = PackedFloat32Array(); _slow_factor.resize(MAX_ENEMIES)
	_worm_id = PackedInt32Array(); _worm_id.resize(MAX_ENEMIES)
	_worm_seg = PackedInt32Array(); _worm_seg.resize(MAX_ENEMIES)
	_order = PackedInt32Array(); _order.resize(MAX_ENEMIES)
	_band_count = PackedInt32Array(); _band_count.resize(DEPTH_BANDS + 1)
	_botnet_ratio = PackedFloat32Array(); _botnet_ratio.resize(MAX_BOTNET)
	_botnet_life = PackedFloat32Array(); _botnet_life.resize(MAX_BOTNET)

	_derive_roster()
	_populate_caches()
	# A run exists only after START: from here the roster is frozen and a
	# HELLO can only be a return to a slot it already holds.
	_session.started = true
	_recompile()
	# One ring for the session, built AFTER the roster is LIVE: its masks follow
	# slot_state, and the opening delay ticks are primed with every present
	# slot's neutral record so nobody waits on input that cannot exist yet.
	lockstep = Lockstep.new(SessionRules.MAX_PLAYERS,
		int(_session.descriptor.get("delay", 0)))
	_session.lockstep = lockstep
	_sync_ring_roster()
	if lockstep.delay > 0:
		lockstep.prime(0, lockstep.delay - 1)

	_build_renderers()
	_camera = Camera2D.new()
	_camera.zoom = Vector2(ZOOM_NORMAL, ZOOM_NORMAL)
	add_child(_camera)
	_camera.make_current()

	_build_environment()

	var pr := SaveGame.prefs()
	_shake_pref = float(pr.get("shake", 1.0))
	_numbers_pref = float(pr.get("damage_numbers", 1.0)) > 0.5
	refresh_comfort_prefs()
	var asked = _session.descriptor.get("sandbox", false)
	if sandbox_mode or (typeof(asked) == TYPE_BOOL and asked):
		enter_sandbox()

	# The node drains feel's event list. run.gd keeps no reference to it: the
	# simulation appends strings and forgets, which is what keeps the tick
	# reachable headless.
	var sfx := Node.new()
	sfx.set_script(load("res://scripts/audio/sfx.gd"))
	sfx.feel = feel
	add_child(sfx)

	# Generative music. It POLLS this node for threat; nothing here holds a
	# reference back, same direction as the Sfx node.
	var music := Node.new()
	music.set_script(load("res://scripts/audio/music.gd"))
	music.run = self
	add_child(music)

	var ui := CanvasLayer.new()
	ui.set_script(load("res://scripts/run/ui.gd"))
	add_child(ui)
	ui.bind(self)

	if external_drive:
		set_physics_process(false)

## Re-read the preferences the live run holds copies of.
func refresh_comfort_prefs() -> void:
	var pr: Dictionary = SaveGame.load_state()["prefs"]
	_aim_mode_pref = _pref_number(pr, "aim_mode", 0.0, 0.0, 1.0)
	_flash_pref = _pref_number(pr, "flash_intensity", 1.0, 0.0, 1.0)
	_ally_fx_pref = _pref_number(pr, "ally_fx_opacity", 0.65, 0.25, 1.0)

## A numeric preference that may be absent or hand-edited junk: total, finite
## and clamped, whatever the save holds.
static func _pref_number(prefs: Dictionary, key: String, fallback: float,
		low: float, high: float) -> float:
	var v = prefs.get(key, fallback)
	if typeof(v) != TYPE_FLOAT and typeof(v) != TYPE_INT:
		return fallback
	var f := float(v)
	return clampf(f, low, high) if is_finite(f) else fallback

## Turn this run into the Test Bench: no campaign waves, no XP, nothing banked,
## an empty arena. SOLO only — a peer that stopped spawning on its own would
## desync the party — so a networked run refuses and returns false.
func enter_sandbox() -> bool:
	if _session == null or _session.role != NetworkSession.Role.SOLO:
		sandbox_mode = false
		return false
	sandbox_mode = true
	if _sandbox == null:
		_sandbox = SandboxController.new()
	if enemies != null:
		_sandbox.clear_arena(self)
	return true

## An exported build must refuse invalid geometry too: assert is stripped there.
func _refuse_generation(message: String) -> void:
	set_process(false)
	set_physics_process(false)
	_session.terminated = true
	_session.ended = true
	push_error("Terrain generation failed: " + message)
	var dialog := AcceptDialog.new()
	dialog.title = "Terrain generation failed"
	dialog.dialog_text = message
	dialog.get_ok_button().text = "Return to menu"
	var leave := func(): get_tree().change_scene_to_file("res://scenes/main.tscn")
	dialog.confirmed.connect(leave)
	dialog.canceled.connect(leave)
	add_child(dialog)
	dialog.popup_centered(Vector2i(640, 160))

## Size every per-slot array for MAX_PLAYERS. Everything starts ABSENT and
## empty; _derive_roster fills the slots the descriptor names.
func _allocate_slots() -> void:
	var n := SessionRules.MAX_PLAYERS
	slot_state = PackedByteArray(); slot_state.resize(n)
	slot_state.fill(SlotState.ABSENT)
	player_pos = PackedVector2Array(); player_pos.resize(n)
	player_prev_pos = PackedVector2Array(); player_prev_pos.resize(n)
	player_render_pos = PackedVector2Array(); player_render_pos.resize(n)
	player_vel = PackedVector2Array(); player_vel.resize(n)
	player_facing = PackedVector2Array(); player_facing.resize(n)
	player_facing.fill(Vector2.RIGHT)
	player_health = PackedFloat32Array(); player_health.resize(n)
	player_iframe = PackedFloat32Array(); player_iframe.resize(n)
	player_shield = PackedFloat32Array(); player_shield.resize(n)
	_parked_health = PackedFloat32Array(); _parked_health.resize(n); _parked_health.fill(-1.0)
	pickup_radius = PackedFloat32Array(); pickup_radius.resize(n)
	kills = PackedInt32Array(); kills.resize(n)
	flips = PackedInt32Array(); flips.resize(n)
	_low_armed = PackedByteArray(); _low_armed.resize(n); _low_armed.fill(1)
	_zone_slow_player = PackedByteArray(); _zone_slow_player.resize(n)
	inputs = PackedVector2Array(); inputs.resize(n)
	aims = PackedVector2Array(); aims.resize(n)
	_program = PackedStringArray(); _program.resize(n); _program.fill("operator")
	_skill_cd = PackedFloat32Array(); _skill_cd.resize(n)
	_skill_active = PackedFloat32Array(); _skill_active.resize(n)
	_skill_dir = PackedVector2Array(); _skill_dir.resize(n); _skill_dir.fill(Vector2.RIGHT)
	_virus_aura_acc = PackedFloat32Array(); _virus_aura_acc.resize(n)
	_flags = PackedByteArray(); _flags.resize(n)
	_banked = []; _banked.resize(n)
	_sheet = []; _sheet.resize(n)
	_unlocked = []; _unlocked.resize(n)
	loadouts = []; loadouts.resize(n)
	resolved = []; resolved.resize(n * GID_STRIDE)
	offers.reset(n)
	_xp_rem = 0
	for s in n:
		_banked[s] = {&"salvage": 0, &"kills": 0, &"flips": 0}
		_sheet[s] = PlayerStats.BASE.duplicate()
		_unlocked[s] = []
	_rec_moves = PackedVector2Array(); _rec_moves.resize(n)
	_rec_aims = PackedVector2Array(); _rec_aims.resize(n)
	_rec_cards = PackedInt32Array(); _rec_cards.resize(n)
	_rec_targets = PackedInt32Array(); _rec_targets.resize(n)
	_rec_offers = PackedInt32Array(); _rec_offers.resize(n)
	_rec_flags = PackedByteArray(); _rec_flags.resize(n)

## Bring every roster slot to LIVE with its starting build, sheet and unlock set
## derived from the counters the descriptor carries — the SAME derivation on
## every peer, so no process reads another player's save and no two peers can
## disagree about a starting build.
func _derive_roster() -> void:
	turbo_mode = bool(_session.descriptor.get("turbo", false))
	security_level = clampi(int(_session.descriptor.get("security_level", 0)), 0, SessionRules.MAX_SECURITY)
	director.rate_mult = _compute_rate_mult()
	for row in _session.descriptor.get("roster", []):
		var s: int = int(row["slot"])
		var counters: Dictionary = row["counters"]
		slot_state[s] = SlotState.LIVE
		player_pos[s] = terrain.spawner_pos(0, s)
		player_prev_pos[s] = player_pos[s]
		player_render_pos[s] = player_pos[s]
		var program := ProgramTable.clean(row.get("program", "operator"))
		_apply_program(s, program, counters)
		_unlocked[s] = SaveGame.unlocked_modules_from(counters)
		var buffs: Dictionary = counters.get("buffs", {})
		offers.init_slot_charges(s, int(buffs.get("draft_control", 0)))
		if program == "operator":
			offers.rerolls_left[s] += 1
	alive = _any_live()

## One slot's Program as a new run builds it: starter board, sheet and a full
## pool. Shared by the roster derivation and the Test Bench's program switch.
func _apply_program(s: int, program: String, counters: Dictionary) -> void:
	var table := ModuleTable.by_id()
	var lo := Loadout.new()
	_program[s] = program
	lo.start(table[ProgramTable.VECTORS[ProgramTable.index(program)]])
	if program == "virus":
		lo.exploits[0].place(table[&"corrupt"])
	lo.mult = PlayerStats.mults(SaveGame.multipliers_from(counters))
	if program == "virus":
		lo.mult[&"attack"] *= 0.80
	loadouts[s] = lo
	_sheet[s] = PlayerStats.sheet(SaveGame.player_sheet_from(counters))
	ProgramTable.apply_sheet(_sheet[s], program)
	player_health[s] = _sheet[s][&"integrity"]
	pickup_radius[s] = _sheet[s][&"pickup_radius"]

func _any_live() -> bool:
	for s in SessionRules.MAX_PLAYERS:
		if slot_state[s] == SlotState.LIVE:
			return true
	return false

func _eff_integrity(slot: int) -> float:
	return _sheet[slot][&"integrity"]

## Max over the OWNING slot's live wards, never a sum. A module id occupies one
## slot now, but a single exploit can still carry ward_* on two modules at once
## — a TRIGGER and a PAYLOAD both may — so summing would buy double magnitude at
## zero uptime cost, which is the build the design explicitly rejects.
## Compiler.MAX_FOLD_KEYS folds the same way for the same reason. Folds stop at
## the slot boundary: one player's ward never armours another.
func _ward_max(slot: int, key: StringName) -> float:
	var best := 0.0
	for gid in _slot_exploits(slot):
		if _ward_left[gid] > 0.0:
			best = maxf(best, float(resolved[gid].get(key)))
	return best

func _eff_armor(slot: int) -> float:
	return _sheet[slot][&"armor"] + _ward_max(slot, &"ward_armor")

func _eff_defense(slot: int) -> float:
	return _sheet[slot][&"defense"] + _ward_max(slot, &"ward_defense")

func _eff_clock_speed(slot: int) -> float:
	var v: float = _sheet[slot][&"clock_speed"] + _ward_max(slot, &"ward_clock_speed")
	# Applied last, so a slow zone cuts the total rather than the base and
	# cannot be out-scaled by buying clock_speed in the shop.
	if _zone_slow_player[slot] != 0:
		v *= Terrain.SLOW_FACTOR
	return v

func _mitigated(slot: int, amount: float) -> float:
	return PlayerStats.mitigate(amount, _eff_armor(slot), _eff_defense(slot))

## Compile one slot's loadout — or every manned slot when `slot` is -1 — into its
## stride of `resolved`. Entries beyond the loadout's exploits are nulled so a
## stale exploit can never outlive a card that replaced it.
func _recompile(slot: int = -1) -> void:
	for s in SessionRules.MAX_PLAYERS:
		if slot >= 0 and s != slot:
			continue
		var out: Array = []
		if loadouts[s] != null:
			out = loadouts[s].compile_all()
		for e in GID_STRIDE:
			resolved[_gid(s, e)] = out[e] if e < out.size() else null
	_rebuild_execute_table()
	emit_signal("stats_changed")

## Rebuilt with `resolved`, so the drain always reads the current build. Indexed
## by gid; an empty entry executes nothing.
func _rebuild_execute_table() -> void:
	_execute_by_exploit.resize(resolved.size())
	_homing_sin.resize(resolved.size())
	_homing_cos.resize(resolved.size())
	for i in resolved.size():
		var r: ResolvedExploit = resolved[i]
		_execute_by_exploit[i] = r.execute_below if r != null else 0.0
		if r != null and r.homing > 0.0:
			var max_turn := r.homing * SessionRules.TICK_DT
			_homing_sin[i] = DetMath.dsin(max_turn)
			_homing_cos[i] = DetMath.dcos(max_turn)
		else:
			_homing_sin[i] = 0.0
			_homing_cos[i] = 1.0

# ------------------------------------------------------- exploit ownership ---
#
# Every read that asks "which exploit owns this event, and whose build is it" —
# lifesteal, the flip's botnet, projectile origins, and trigger attribution —
# goes through these helpers, so the slot encoding lives in ONE place. The
# load-bearing rule they enforce is that a NEGATIVE owner id (the hit queue's -1
# unowned / -2 unset sentinels) decodes to no owner, never to slot zero: an
# unowned kill must credit nobody, not silently the first player. Integer
# division of -1 by the stride truncates to 0 in GDScript, which is exactly the
# trap, so the sign is checked BEFORE any division.

## The global id of exploit `exploit_index` on `slot`.
func _gid(slot: int, exploit_index: int) -> int:
	return slot * GID_STRIDE + exploit_index

## The ResolvedExploit an owner id refers to, or null for a negative sentinel,
## an out-of-range id, or an empty entry.
func _resolved(gid: int) -> ResolvedExploit:
	if gid < 0 or gid >= resolved.size():
		return null
	return resolved[gid]

## (slot, exploit_index) for an owner id, or (-1, -1) when the id is negative,
## out of range, or names an empty entry.
func _decode_exploit(gid: int) -> Vector2i:
	if gid < 0 or gid >= resolved.size() or resolved[gid] == null:
		return Vector2i(-1, -1)
	@warning_ignore("integer_division")
	return Vector2i(gid / GID_STRIDE, gid % GID_STRIDE)

## The slot that owns an id, or -1.
func _owner_slot(gid: int) -> int:
	return _decode_exploit(gid).x

## The gids of every compiled exploit on a slot, in exploit order.
func _slot_exploits(slot: int) -> PackedInt32Array:
	var out := PackedInt32Array()
	if slot < 0 or slot >= SessionRules.MAX_PLAYERS:
		return out
	for e in GID_STRIDE:
		var gid := _gid(slot, e)
		if resolved[gid] != null:
			out.append(gid)
	return out

# ------------------------------------------------------- the LIVE census ---
#
# Every rule that used to say "the player" now says WHICH players, and these
# helpers are the whole vocabulary: the ascending LIVE list, the nearest LIVE
# slot to a point, the party's bounding box and centroid, and a deterministic
# cycling cursor for the spawn ring. Iteration is always ascending by slot and
# ties choose the lower slot, so every peer walks the same order and lands on
# the same answer. DEAD and ABSENT slots are skipped by every rule.

func _is_live(slot: int) -> bool:
	return slot >= 0 and slot < SessionRules.MAX_PLAYERS \
		and slot_state[slot] == SlotState.LIVE

func _live_slots() -> PackedInt32Array:
	var out := PackedInt32Array()
	for s in SessionRules.MAX_PLAYERS:
		if slot_state[s] == SlotState.LIVE:
			out.append(s)
	return out

## The LIVE slot nearest a point, or -1 when nobody is LIVE. Strict less-than,
## so an exact tie goes to the lower slot.
func _nearest_live(point: Vector2) -> int:
	var best := -1
	var best_d := INF
	for s in SessionRules.MAX_PLAYERS:
		if slot_state[s] != SlotState.LIVE:
			continue
		var d := player_pos[s].distance_squared_to(point)
		if d < best_d:
			best_d = d
			best = s
	return best

## The bounding box of every LIVE position. With nobody LIVE it collapses to the
## local slot's position so presentation still has a centre.
func _party_bounds() -> Rect2:
	var r := Rect2(player_pos[local_slot], Vector2.ZERO)
	var first := true
	for s in SessionRules.MAX_PLAYERS:
		if slot_state[s] != SlotState.LIVE:
			continue
		if first:
			r = Rect2(player_pos[s], Vector2.ZERO)
			first = false
		else:
			r = r.expand(player_pos[s])
	return r

## The next LIVE slot in a deterministic round-robin, for rules that spread work
## across the party — spawn rings, set-piece entrances, block placement. Each
## call advances the cursor; a DEAD or ABSENT slot is skipped, not counted.
var _cycle_cursor := 0
func _next_live_cycle() -> int:
	var live := _live_slots()
	if live.is_empty():
		return -1
	var pick: int = live[_cycle_cursor % live.size()]
	_cycle_cursor = (_cycle_cursor + 1) % live.size()
	return pick

## How many players the session was started with. Immutable: death and parking
## never lower it, so difficulty cannot be shed by a teammate leaving.
var _players := 1

# ---------------------------------------------------------------- the tick ---

func _physics_process(_dt: float) -> void:
	# Open the render layer's PAST before anything can move.
	#
	# Above the guard for the same reason _present is: a paused or ended run
	# still draws. If prev_pos kept the last MOVING tick's value, every entity
	# would swing between two positions for the length of the pause as the frame
	# fraction cycled 0..1. Snapshotting unconditionally makes prev == pos the
	# instant the simulation stops, so a paused screen is simply still.
	_snapshot_render_state()
	# Sampled once per TICK, not per frame, because a tick's worth of input is
	# the unit a client sends and a host consumes. Above the guard so the seam
	# has the same shape paused or not; the vector is simply unread while the
	# simulation is halted.
	_poll_local_input()

	# PRESENTATION, above the guard, every frame, unconditionally.
	#
	# Everything below the guard stops the moment the run ends or an overlay
	# opens. That is right for simulation and wrong for presentation: the death
	# shake would render zero frames, the effects would freeze mid-decay, and —
	# worst — the hitstop would never be released, because all three of its
	# triggers set one of these three flags on the frame they fire.
	# THE NETWORK, above the guard: receive whatever arrived (records land in
	# the ring, control messages in the session inbox), then, as host, send the
	# one relay bundle this tick owes every client. The simulation below never
	# sees any of this; it sees records.
	if _transport != null:
		_transport.poll()
		_drain_inbox()
		_reconnect_step()
		if _transport.is_host:
			_transport.flush_relay(lockstep.executed + lockstep.delay)

	_present(_dt)

	# A returnee holds everything until the host's snapshot lands: its state
	# is whatever it was when the link broke, and nothing may build on it.
	if _session.reconnecting:
		if _transport != null:
			_transport.flush_outbound()
		return
	var stepped := _advance_lockstep_tick()
	# Bounded catch-up: if a live networked peer fell behind the party after a
	# local hitch, every other LIVE peer has already submitted `executed + delay`,
	# so `ready(executed + delay)` is true. Step at most one extra tick per frame
	# to close the gap without stalling teammates or spiraling CPU.
	if stepped and _transport != null and not external_drive \
			and not _session.reconnecting and not _session.terminated and not _session.ended \
			and lockstep.delay > 0 and lockstep.ready(lockstep.executed + lockstep.delay):
		_snapshot_render_state()
		_poll_local_input()
		if _transport.is_host:
			_transport.flush_relay(lockstep.executed + lockstep.delay)
		_advance_lockstep_tick()
	if _transport != null:
		_transport.flush_outbound()

func _advance_lockstep_tick() -> bool:
	_roster_step()

	# INPUT APPLICATION, above the world guard. The ring decides whether this
	# tick can execute at all: until every LIVE slot's record for it has
	# arrived, nothing below runs and the world holds. Once it can, exactly one
	# tick's records are taken and applied — movement into `inputs`, choices
	# into the offers — deadlines resolve, and a finished round opens the next.
	# All of that happens whether or not the world then steps: an open offer
	# holds the world, not the input stream, so a paused party still consumes
	# ticks and applies the choices that will unpause it.
	_sync_ring_roster()
	_recovery_step()
	_ending_step()
	if _session.terminated:
		return false
	if not lockstep.ready(lockstep.executed) or _holding_for_snapshot():
		_stalled_ticks += 1
		_stalled_total += 1
		# Guarded here, not inside: lockstep.missing allocates.
		if _netlog.enabled:
			_netlog.stalled(lockstep.executed, lockstep.missing(lockstep.executed))
		# Sampled, never per frame, for the same reason the netlog call is
		# guarded: missing() allocates. Every sixth callback (10/s at worst)
		# stands for the six, so the panel's attribution stays honest without
		# an allocation per stalled frame.
		if _stalled_ticks % 6 == 0:
			for s in lockstep.missing(lockstep.executed):
				_stall_slots[s] = int(_stall_slots.get(s, 0)) + 6
		return false
	_stalled_ticks = 0
	_netlog.stepped(lockstep.executed)
	tick = lockstep.executed
	lockstep.take(tick, _rec_moves, _rec_cards, _rec_targets, _rec_offers, _rec_aims, _rec_flags)
	_apply_records()
	_resolve_deadlines()
	_settle_offers()

	# The hitstop is part of the deterministic tick: it freezes the world for a
	# fixed number of ticks rather than slowing a process-global clock. Above the
	# world-step guard so the freeze is faithful even when a trigger also set a
	# guard flag on the same frame, and so presentation and input intake above
	# still run through it. A dead or paused run stays frozen by its own flag.
	#
	# `user_paused` gates the world in SOLO only. In a session it is a local
	# overlay: this peer's record carries zero movement while it is up, but
	# lockstep, the world and the hashes keep going, because one player's menu
	# cannot stop three others' game.
	var solo := _session.role == NetworkSession.Role.SOLO
	if transfer_ticks > 0:
		_step_transfer()
	elif hitstop_ticks > 0:
		hitstop_ticks -= 1
	elif not (paused or (user_paused and solo) or not alive or won or _session.ended):
		_step_world()
	_report_checksum()
	return true

## The periodic checksum: every CHECKSUM_INTERVAL consumed ticks, in a session,
## hash the executed state and report it — to the local ring, so this peer's
## own report takes part in desync_at, and to the wire. Solo reports nothing;
## there is nobody to disagree with.
func _report_checksum() -> void:
	if _transport == null or tick % SessionRules.CHECKSUM_INTERVAL != 0:
		return
	var h := _state_hash()
	lockstep.submit_checksum(local_slot, tick, h)
	_transport.send_checksum(tick, h)
	if tick > Lockstep.RING:
		lockstep.prune_checksums(tick - Lockstep.RING - 1)

## Control messages the transport validated, drained above the guard and
## dispatched here. Later tasks add ABSENT/PRESENT and the ending barrier.
func _drain_inbox() -> void:
	while not _session.inbox.is_empty():
		var msg: Dictionary = _session.inbox.pop_front()
		var body: Dictionary = msg["body"]
		var peer := int(msg["peer"])
		var from_host := _session.role != NetworkSession.Role.HOST \
			and (_transport == null or peer == Transport.HOST_PEER)
		match int(msg["kind"]):
			Protocol.Message.RESYNC:
				if from_host:
					if body.get("clears_end", false):
						_session.cancel_no_live_check()
					announce_resync(int(body["tick"]))
			Protocol.Message.HELLO:
				if _session.role == NetworkSession.Role.HOST:
					_pending_hello.append([body, peer])
			Protocol.Message.WELCOME:
				pass    # the descriptor is immutable; a returnee already holds it
			Protocol.Message.LEAVE:
				if _session.role == NetworkSession.Role.HOST and _transport != null \
						and _transport.slot_of_peer.has(peer):
					request_park(int(_transport.slot_of_peer[peer]))
					_transport.drop_peer(peer)
			Protocol.Message.ABSENT:
				if from_host:
					_pending_absent[int(body["slot"])] = int(body["tick"])
			Protocol.Message.PRESENT:
				if from_host:
					_pending_present[int(body["slot"])] = int(body["tick"])
			Protocol.Message.END_CANDIDATE:
				if _session.role == NetworkSession.Role.HOST and _transport != null \
						and _transport.slot_of_peer.has(peer):
					receive_end_candidate(int(_transport.slot_of_peer[peer]),
						int(body["tick"]), int(body["outcome"]), int(body["hash"]))
			Protocol.Message.END_CHECK:
				if from_host:
					receive_end_check(int(body["tick"]))
			Protocol.Message.END:
				if from_host:
					receive_end(int(body["tick"]), int(body["outcome"]))
			_:
				pass

## One fixed world step: the ordered tick, and only that. Everything about
## whether to run it was decided above.
func _step_world() -> void:
	# ONCE per tick, and before any step. It used to open _step5_fire, which
	# meant every event appended earlier in the tick — the mine fuse in
	# _step2_integrate, and the hazard and corruption zones in _step2b_zones —
	# was discarded before the drain ever saw it. Three shipped features dealt
	# zero damage. Nothing caught it: landmine ships LOCKED, so the autopiloted
	# run never equips one, and no suite asserted a zone or a fuse reduced
	# integrity. Below the pause guard, not above it: above, it would run on
	# every paused frame.
	queue.begin_tick()

	# The director steps in FIGHTING and nowhere else: a cleared subnet stops
	# producing, and the corridor never produces at all.
	# Every step ages by the FIXED tick, never the frame delta. The delta the
	# engine handed us drives presentation above; the world runs on one constant
	# so two peers stepping at different frame rates evolve identically.
	var sdt := SessionRules.TICK_DT
	if phase == Phase.FIGHTING:
		_step1_spawn(sdt)
	var skill_aoe_mask := _step2_integrate(sdt)
	_step2c_gate()
	if route_pending:
		return
	_step2d_collapse(sdt)
	_step2e_blocks(sdt)
	_step2f_boss(sdt)
	_step_network_ops(sdt)
	_step2b_zones(sdt)
	_step3_rebuild()
	_step3b_post_grid(sdt, skill_aoe_mask)
	# Only while something reads it. _approach_dir consults the field for bosses
	# and nothing else, so flooding 2401 cells through a wave of daemons buys
	# precisely nothing — and this is the whole of its cost, so gating it here
	# takes the flow field out of the tick entirely for most of a subnet.
	#
	# ONE rebuild per tick, round-robin from the tick number: a party that
	# crosses cells together (the perf gate's pinned party does every time)
	# would otherwise flood four fields in one tick, and that was the gate's
	# p95 tail. A slot's field waits at most three ticks for its turn, 50 ms a
	# boss cannot notice. The start slot derives from the tick, so no new state
	# enters the manifest and every peer picks the same slot.
	if boss_present():
		for k in SessionRules.MAX_PLAYERS:
			var s := (tick + k) % SessionRules.MAX_PLAYERS
			if slot_state[s] == SlotState.LIVE \
					and _flow[s].needs_rebuild(terrain, player_pos[s]):
				_flow[s].rebuild(terrain, player_pos[s])
				break
	_step4_steer()
	_step5_fire(sdt)
	_step6_detect(sdt)
	_step6b_hostiles(sdt)
	_steps78_drain()
	# Before the recycle, which would free a dummy the drain marked.
	if sandbox_mode and _sandbox != null:
		_sandbox.step_dummies(self)
		_sandbox.step_tick()
	_step9_recycle()
	_step9c_reapproach()
	_step9b_splits()

	# Sorted ONCE per tick, not once per drawn frame. _order is rebuilt wholesale
	# here and enemies.count cannot change between ticks, so the render pass in
	# _process reads a consistent order however many frames it draws from it.
	_depth_sort()

## The presentation half of the tick, run above the guard every frame — the
## world may be frozen by a hitstop, dead, or paused; presentation is not.
##
## Ages on the FRAME delta, clamped to MAX_PRESENT_DT. Nothing here reads a wall
## clock or an engine time scale any more: the hitstop is now a tick count above
## the guard, so during one the world simply does not step while these effects
## keep aging at their normal rate. The clamp keeps a first frame, a scene load,
## or an OS suspend from expiring every live effect in one huge step.
func _present(_dt: float) -> void:
	var udt := minf(_dt, MAX_PRESENT_DT)

	feel.step(udt)
	_age_fx(udt)
	_vignette = maxf(0.0, _vignette - udt * 2.5)
	_present_player_cues(udt)
	# Pull back for the boss and the collapse, ease home on the next subnet.
	if _camera != null:
		var wide := phase == Phase.CLEARED or director.boss_spawned
		var zoom := lerpf(_camera.zoom.x, ZOOM_WIDE if wide else ZOOM_NORMAL,
			minf(1.0, udt * ZOOM_EASE))
		_camera.zoom = Vector2(zoom, zoom)
	var fi := 0
	while fi < _falling.size():
		_falling[fi][1] += udt
		if _falling[fi][1] >= FALL_LIFE:
			_falling.remove_at(fi)
		else:
			fi += 1

	# The shake preference multiplies the composed offset, outside Feel and
	# after the square — folded into trauma it would scale quadratically and a
	# legal shake of 2.0 would give 4x.
	# The camera and queue_redraw live in _process now, at display rate. What
	# stays here is the SHAKE MAGNITUDE, aged on the unscaled clock — the offset
	# it produces is composed into the camera per drawn frame.

## Age the diegetic player cues. Reads the simulation, writes none of it.
func _present_player_cues(udt: float) -> void:
	var live := slot_state[local_slot] == SlotState.LIVE
	var cooling := live and _skill_cd[local_slot] > 0.0
	_skill_ready_pulse = maxf(0.0, _skill_ready_pulse - udt)
	if _skill_was_cooling and live and not cooling:
		_skill_ready_pulse = SKILL_READY_PULSE
	_skill_was_cooling = cooling
	for k in range(_hit_arcs.size() - 1, -1, -1):
		_hit_arcs[k][1] -= udt
		if _hit_arcs[k][1] <= 0.0:
			_hit_arcs.remove_at(k)
	for k in range(_skill_rings.size() - 1, -1, -1):
		_skill_rings[k][1] -= udt
		if _skill_rings[k][1] <= 0.0:
			_skill_rings.remove_at(k)

## Everything the simulation does not own, at display rate rather than 60 Hz.
##
## The simulation ticks 60 times a second; a 144 Hz display draws 2.4 frames
## between two of those ticks. Reading `pos` directly would show the same
## position for all 2.4 of them and motion would step no matter how high the
## framerate went — which is what it did before this existed.
##
## Every entity is drawn BETWEEN its last two simulated positions. That is one
## tick (~16 ms) of latency, deliberately, and it buys motion that cannot judder:
## both endpoints have already happened, so there is never a guess to correct.
func _process(_dt: float) -> void:
	_mouse_aim_left = maxf(0.0, _mouse_aim_left - _dt)
	# Clamped, and this is the whole discipline. The fraction can overshoot 1.0
	# when a frame runs long, and drawing past the newest simulated position is
	# extrapolation — a guess that gets visibly retracted on the next tick.
	_alpha = clampf(Engine.get_physics_interpolation_fraction(), 0.0, 1.0)
	for s in SessionRules.MAX_PLAYERS:
		player_render_pos[s] = player_prev_pos[s].lerp(player_pos[s], _alpha)
	# The camera follows the VIEW: the local slot while it is LIVE, the
	# spectate target once it is not. The shake preference multiplies the
	# composed offset, outside Feel and after the square — folded into trauma
	# it would scale quadratically and a legal shake of 2.0 would give 4x.
	_refresh_view()
	_camera.global_position = to_iso(player_render_pos[view_slot]) \
		+ feel.shake_offset() * _shake_pref
	_sync_environment()
	_update_renderers()
	queue_redraw()
	_clarity.queue_redraw()

## The ONLY place run.gd reads the device. test_input asserts that
## structurally: a second Input.* call anywhere in the simulation would be a
## second source of truth that a remote player has no way to feed.
##
## input_override wins when set. It is a WORLD direction — the hook every
## headless driver and the perf gate steer through — and it lands in the same
## slot by the same path a real device does, so the suites exercise the seam
## rather than a side door around it.
##
## Keyboard and stick are SCREEN-relative and are unprojected here, so W moves
## you up the screen rather than up the world axis (which under the projection
## points diagonally). The unprojection is a VIEW concern; it belongs on this
## side of the seam, not in the tick.
func _poll_local_input() -> void:
	if _session.reconnecting:
		return
	var move := Vector2.ZERO
	var aim := Vector2.ZERO
	if aim_override != null:
		aim = aim_override as Vector2
	else:
		# The right stick while deflected, else the mouse while it has moved
		# within MOUSE_AIM_HOLD, else nothing: facing follows movement.
		# Normalised HERE, not only at application: the apply-time sanitiser
		# caps each component like a move's, and a cursor 100 units away is
		# not a hostile record.
		var stick := Input.get_vector("aim_left", "aim_right", "aim_up", "aim_down")
		if stick.length_squared() > 0.0:
			aim = from_iso(stick.normalized()).normalized()
		elif _mouse_aim_left > 0.0:
			var to_cursor := from_iso(_mouse_iso - to_iso(player_render_pos[local_slot]))
			if to_cursor.length_squared() > 1.0:
				aim = to_cursor.normalized()
		elif _aim_mode_pref >= 0.5:
			aim = _auto_aim_dir()
	if input_override != null:
		move = (input_override as Vector2).normalized()
	else:
		# One call reads both axes, so an analog stick comes along for free —
		# the InputMap carries the keyboard and the gamepad bindings together
		# and neither can drift from the other.
		var screen := Input.get_vector("move_left", "move_right",
			"move_up", "move_down")
		if screen.length_squared() > 0.0:
			# Uniform SCREEN speed, not uniform world speed.
			#
			# Normalising the WORLD direction keeps world speed constant, which
			# makes on-screen speed inherit the 2:1 squash — left/right moves
			# twice as fast as up/down, which is what makes the controls feel
			# lopsided. Because to_iso(from_iso(d)) == d exactly, feeding the
			# unprojected direction through WITHOUT renormalising makes the
			# on-screen velocity exactly clock_speed in every direction.
			#
			# The trade is that world speed now varies with heading (fastest
			# along the screen vertical, where the projection compresses most).
			# That is the right way round for a game where every dodge is
			# judged on screen.
			move = from_iso(screen.normalized())
	var flags := 0
	var can_skill := slot_state[local_slot] == SlotState.LIVE \
		and not paused and not user_paused and alive and not won
	if can_skill and (skill_override or Input.is_action_just_pressed("skill") or Input.is_action_pressed("skill")):
		_skill_pressed_local = true
	if not can_skill:
		_skill_pressed_local = false
	elif _skill_pressed_local:
		flags |= Lockstep.FLAG_SKILL
	# A session pause is a local overlay: the record it sends is neutral. So is
	# the record of a DEAD slot, and of a world held in an unconfirmed terminal
	# state — the controller stays PRESENT and keeps the host's ring fed, but a
	# dead player's choice can never land.
	if _session.role != NetworkSession.Role.SOLO \
			and (user_paused or slot_state[local_slot] != SlotState.LIVE or not alive or won):
		move = Vector2.ZERO
		aim = Vector2.ZERO
		flags = 0
		_skill_pressed_local = false
		_local_choice = Vector3i(-1, -1, -1)
	# Only mirror sampled intent directly in zero-delay solo (used by direct
	# unit tests calling _poll_local_input in isolation). In co-op, inputs/aims
	# are hashed/snapshotted simulation state and must be written exclusively
	# when consumed from the ring in _apply_records(), never before recovery
	# snapshots or END_CHECK hashing.
	if lockstep.delay == 0 and _session.role == NetworkSession.Role.SOLO:
		inputs[local_slot] = move
		aims[local_slot] = _sanitise_aim(aim)
		_flags[local_slot] = flags & Lockstep.FLAG_SKILL
	# Submit the FULL record — movement plus any staged choice — for the tick
	# this peer is running ahead. The staged choice is consumed only when the
	# submit lands; a duplicate for a tick already recorded leaves it for the
	# next tick rather than losing it.
	var c := _local_choice
	var t := lockstep.executed + lockstep.delay
	if lockstep.submit(local_slot, t, move, c.x, c.y, c.z, aim, flags):
		_local_choice = Vector3i(-1, -1, -1)
		_skill_pressed_local = false
		# The same immutable record goes on the wire — to the host, or into
		# the host's own relay staging — exactly once, the tick it was made.
		if _transport != null:
			_transport.send_input(t, move, c.x, c.y, c.z, aim, flags)

## Aim assist: a unit vector at the nearest targetable enemy in range, or zero.
## Above the world guard, so it scans the packed pool — the grid still holds the
## indices from before last tick's recycle. The result reaches the simulation
## only as this peer's staged record, like any other aim.
func _auto_aim_dir() -> Vector2:
	var origin := player_pos[local_slot]
	var best := AUTO_AIM_RANGE * AUTO_AIM_RANGE
	var found := Vector2.ZERO
	for i in enemies.count:
		if enemies.state[i] != Population.ALIVE or _submerged[i] != 0 \
				or _arriving[i] > 0.0 or _boss_shielded(i):
			continue
		var d := origin.distance_squared_to(enemies.pos[i])
		if d <= best and d > 1.0:
			best = d
			found = enemies.pos[i] - origin
	return found.normalized()

## Keep the ring's roster masks in step with slot_state, so a slot marked DEAD
## or ABSENT by the simulation stops being waited on the same tick.
func _sync_ring_roster() -> void:
	for s in SessionRules.MAX_PLAYERS:
		match slot_state[s]:
			SlotState.LIVE:
				lockstep.mark_live(s)
			SlotState.DEAD:
				lockstep.mark_present(s)
				lockstep.mark_dead(s)
			_:
				lockstep.mark_absent(s)

## Apply the tick's records: sanitised movement into `inputs`, and each slot's
## choice against its open offer. The stored record is never altered — a
## hostile movement is treated as neutral HERE, at application, so every peer
## applies the same value from the same immutable bytes.
func _apply_records() -> void:
	for s in SessionRules.MAX_PLAYERS:
		if slot_state[s] != SlotState.LIVE:
			inputs[s] = Vector2.ZERO
			aims[s] = Vector2.ZERO
			_flags[s] = 0
			continue
		inputs[s] = _sanitise_move(_rec_moves[s])
		aims[s] = _sanitise_aim(_rec_aims[s])
		_flags[s] = _rec_flags[s] & Lockstep.FLAG_SKILL
		if _rec_cards[s] != -1:
			_apply_choice(s, _rec_cards[s], _rec_targets[s], _rec_offers[s])

## A movement with a non-finite component, or one past MOVE_COMPONENT_MAX on
## either axis, is Vector2.ZERO; anything else is preserved unchanged. clampf is
## not a finiteness check, so the components are tested explicitly.
static func _sanitise_move(m: Vector2) -> Vector2:
	if not is_finite(m.x) or not is_finite(m.y):
		return Vector2.ZERO
	var cap := SessionRules.MOVE_COMPONENT_MAX
	if absf(m.x) > cap or absf(m.y) > cap:
		return Vector2.ZERO
	return m

## An aim is bounded like a move, then NORMALISED: the record says where, the
## simulation says how far, so a facing is always unit or untouched.
static func _sanitise_aim(a: Vector2) -> Vector2:
	var m := _sanitise_move(a)
	if m.length_squared() < 0.000001:
		return Vector2.ZERO
	return m.normalized()

## Copy every population's `pos` into its `prev_pos`. One memcpy each, not a
## loop over ~2700 entities — see Population.snapshot. The four player slots are
## copied by element: packed arrays are passed by reference in Godot 4, so a
## plain assignment would alias the two and the render past would vanish.
func _snapshot_render_state() -> void:
	enemies.snapshot()
	projectiles.snapshot()
	shards.snapshot()
	botnet.snapshot()
	hostiles.snapshot()
	for s in SessionRules.MAX_PLAYERS:
		player_prev_pos[s] = player_pos[s]

## Where to DRAW entity `i` of population `p` this frame.
func _rp(p: Population, i: int) -> Vector2:
	return p.prev_pos[i].lerp(p.pos[i], _alpha)

## Owe the tick a fixed number of world-frozen ticks. Rare events only: at the
## enemy cap a per-kill hitstop is a permanent stutter, not emphasis. Overlapping
## hitstops take the MAX rather than summing, so a death during a miniboss beat
## does not stack into a long freeze. No engine clock — the tick above the guard
## spends these ticks, and every peer spends the same ones on the same events.
func _hitstop() -> void:
	hitstop_ticks = maxi(hitstop_ticks, SessionRules.HITSTOP_TICKS)

## Open ground inside the CURRENT arena.
##
## The spawn ring is centred on the player and knows nothing about the arena, so
## near an edge it placed enemies outside it — invisible against the void in the
## isometric view, and unreachable in either. That matters more now the map is a
## whole campaign: unclamped, a player who has just walked in through a corridor
## gets half their wave spawned in the subnet behind them.
func _spawn_at(p: Vector2) -> Vector2:
	var a: Rect2 = terrain.arena().grow(-24.0)
	return terrain.nearest_open(p.clamp(a.position, a.end))

func _step1_spawn(dt: float) -> void:
	if sandbox_mode:
		return
	# The spawn ring cycles through the LIVE party, so a spread party is pressed
	# from every side rather than only around slot zero.
	var ring_slot := _next_live_cycle()
	if ring_slot < 0:
		return
	for s in director.step(dt, player_pos[ring_slot], SPAWN_RING):
		var ti: int = s[0]
		if route_active == 4 and (director.spawned + director.dropped) % 3 == 2:
			ti = _tracer_index
		s[1] = _spawn_at(s[1])
		if ti == WORM_TYPE:
			if _spawn_worm(s[1]):
				director.spawned += 1
			else:
				director.dropped += 1
			continue
		var t = enemy_types[ti]
		var hp: float = t.integrity * _hp_mult() * (RouteTable.HP[route_active] if route_active >= 0 else 1.0)
		var idx := enemies.spawn(s[1], Vector2.ZERO,
			hp, ENEMY_RADIUS, ti)
		if idx < 0:
			director.dropped += 1
		else:
			_spawn_enemy_state(idx, hp, t.behaviour)
			director.spawned += 1
	var first_adv: float = (25.0 if route_active == 5 else 0.0) + SessionRules.security_miniboss_advance(security_level)
	for mb in director.due_minibosses(dt, first_adv, turbo_mode):
		_spawn_miniboss(mb)
	for ev in director.step_events(turbo_mode):
		_trigger_wave_event(ev)
	if director.should_spawn_boss(turbo_mode):
		director.boss_spawned = true
		# The network purges its own processes to make room for ICE. Mechanically
		# this is what makes the boss the fight rather than one target buried in
		# a few hundred leftovers that spawning already stopped replacing.
		# Despawn immediately rather than marking DEAD: recycle is step 9, so a
		# marked-but-not-freed pool is still full here and the boss spawn
		# silently returns -1 while boss_spawned is set, so it never retries.
		while enemies.count > 0:
			enemies.despawn(enemies.count - 1)
		_worm_trail.clear()
		_worm_cursor.clear()
		_spawn_boss(ring_slot)
		emit_signal("stats_changed")

func _compute_rate_mult() -> float:
	var mult := float(_players)
	if route_active >= 0:
		mult *= RouteTable.RATE[route_active]
	if turbo_mode:
		mult *= SessionRules.TURBO_RATE_MULT
	mult *= SessionRules.security_rate_mult(security_level)
	return mult

func _populate_caches() -> void:
	caches.reset()
	_magnet_slot = -1
	_magnet_timer = 0.0
	var a: Rect2 = terrain.arena().grow(-120.0)
	var placer := func(rng: RandomNumberGenerator) -> Vector2:
		var best := terrain.arena().get_center()
		for _attempt in 24:
			var p := Vector2(
				rng.randf_range(a.position.x, a.end.x),
				rng.randf_range(a.position.y, a.end.y))
			p = terrain.nearest_open(p)
			var far_enough := true
			for s in SessionRules.MAX_PLAYERS:
				if slot_state[s] == SlotState.LIVE \
						and p.distance_squared_to(player_pos[s]) < 260.0 * 260.0:
					far_enough = false
					break
			if far_enough:
				return p
			best = p
		return best
	caches.populate(SessionRules.security_cache_count(security_level),
		30.0 * float(subnet), placer, _rng)

func _trigger_wave_event(ev: int) -> void:
	var s := _next_live_cycle()
	if s < 0:
		return
	var route_hp: float = RouteTable.HP[route_active] if route_active >= 0 else 1.0
	match ev:
		SpawnDirector.EventKind.RING:
			var t = enemy_types[0]
			var hp: float = t.integrity * _hp_mult() * route_hp
			for k in 20:
				var p := _spawn_at(player_pos[s] + DetMath.unit(TAU * float(k) / 20.0) * 360.0)
				var idx := enemies.spawn(p, Vector2.ZERO, hp, ENEMY_RADIUS, 0)
				if idx >= 0:
					_spawn_enemy_state(idx, hp, t.behaviour)
					director.spawned += 1
				else:
					director.dropped += 1
			feel.emit("wave_alert")
			emit_signal("theatre_alert", "CLOSING RING DETECTED")
		SpawnDirector.EventKind.STAMPEDE:
			var ang := _rng.randf() * TAU
			var dir := DetMath.unit(ang)
			var perp := Vector2(-dir.y, dir.x)
			var centre := _spawn_at(player_pos[s] + dir * 520.0)
			var sweep_dir := (player_pos[s] - centre).normalized()
			if sweep_dir.length_squared() < 0.01:
				sweep_dir = -dir
			_fx.append([FxKind.BEAM, centre, sweep_dir, 560.0, FX_LIFE * 6.0, Color(2.2, 0.75, 0.35)])
			for k in 16:
				var ti := _tracer_index if (k % 2 == 0) else WORM_TYPE
				var t = enemy_types[ti]
				var hp: float = t.integrity * _hp_mult() * route_hp
				var p := _spawn_at(centre + perp * ((float(k) - 7.5) * 28.0))
				var idx := enemies.spawn(p, Vector2.ZERO, hp, ENEMY_RADIUS, ti)
				if idx >= 0:
					_spawn_enemy_state(idx, hp, t.behaviour)
					director.spawned += 1
				else:
					director.dropped += 1
			feel.emit("wave_alert")
			emit_signal("theatre_alert", "STAMPEDE VECTOR")
		SpawnDirector.EventKind.COURIER:
			if _courier_index < 0:
				return
			var ca := _rng.randf() * TAU
			var cpos := _spawn_at(player_pos[s] + DetMath.unit(ca) * SPAWN_RING)
			var ct = enemy_types[_courier_index]
			var chp: float = ct.integrity * _hp_mult()
			var cidx := enemies.spawn(cpos, Vector2.ZERO, chp, 16.0, _courier_index)
			if cidx >= 0:
				_spawn_enemy_state(cidx, chp, ct.behaviour)
				_ai_timer[cidx] = COURIER_FLEE_SECONDS
				director.spawned += 1
			else:
				director.dropped += 1
			feel.emit("courier_arrive")
			emit_signal("theatre_alert", "DATA COURIER DETECTED")

func active_courier_pos() -> Vector2:
	if _courier_index < 0:
		return Vector2(INF, INF)
	for i in enemies.count:
		if enemies.state[i] == Population.ALIVE and enemies.type_index[i] == _courier_index:
			return enemies.pos[i]
	return Vector2(INF, INF)

func exploit_report(slot: int) -> Array:
	var out := []
	if slot < 0 or slot >= loadouts.size() or loadouts[slot] == null:
		return out
	var lo: Loadout = loadouts[slot]
	var sub_sec := SessionRules.TURBO_SUBNET_SECONDS if turbo_mode else SpawnDirector.SUBNET_SECONDS
	var elapsed_total := maxf(1.0, float(maxi(subnet - 1, 0)) * sub_sec + (director.elapsed if director != null else 0.0))
	for e in mini(lo.exploits.size(), GID_STRIDE):
		var ex: Exploit = lo.exploits[e]
		if ex == null or ex.vector == null:
			continue
		var gid := _gid(slot, e)
		var dmg: float = _exploit_dmg[gid] if gid < _exploit_dmg.size() else 0.0
		var k: int = _exploit_kills[gid] if gid < _exploit_kills.size() else 0
		var fl: int = _exploit_flips[gid] if gid < _exploit_flips.size() else 0
		out.append({
			"name": ex.vector.module.display_name,
			"rank": ex.vector.rank,
			"damage": dmg,
			"dps": dmg / elapsed_total,
			"kills": k,
			"flips": fl,
		})
	return out

## Longer worms later in the run: two segments at the start, up to six by the
## time ICE arrives.
func _worm_length() -> int:
	return mini(WORM_MAX_SEGMENTS,
		WORM_BASE_SEGMENTS + int(director.elapsed / WORM_GROWTH_SECONDS))

## Mini-bosses arrive on the spawn ring like anything else, but announced: an
## arrival the player does not notice is not a set-piece.
## How loud the arena is, 0..1. Polled by the music node, which is the only
## consumer — the simulation neither knows nor cares that it exists.
##
## Deliberately not just "how many enemies": a cleared subnet with a hundred
## stragglers is calm, and a boss alone is not. What this reports is how much
## trouble the player is in.
func threat() -> float:
	if not alive or won:
		return 0.0
	if phase == Phase.CLEARED:
		# The walk to the gate. Nothing is spawning; the arrangement should
		# breathe out.
		return 0.08
	var pressure: float = clampf(float(enemies.count) / 130.0, 0.0, 1.0)
	var hurt: float = 1.0 - clampf(player_health[local_slot]
		/ maxf(_eff_integrity(local_slot), 1.0), 0.0, 1.0)
	var t: float = maxf(pressure, hurt * 0.85)
	if boss_present():
		t = maxf(t, 0.78)
	return clampf(t, 0.0, 1.0)

## True while ICE or a mini-boss is alive AND has finished arriving. Gated on
## arrival so the pedal lands with the boss rather than under its telegraph.
func boss_present() -> bool:
	for i in enemies.count:
		if _arriving[i] > 0.0:
			continue
		var ti := enemies.type_index[i]
		if _is_boss_type(ti) or _is_miniboss(ti):
			return true
	return false

## Whether an enemy is still materialising.
func is_arriving(i: int) -> bool:
	return i >= 0 and i < _arriving.size() and _arriving[i] > 0.0

func _is_miniboss(type_index: int) -> bool:
	return _is_miniboss_type[type_index] != 0

## Splits land AFTER step 9, never inside the drain — the same once-per-tick
## discipline the subnet advance keeps.
func _step9b_splits() -> void:
	if _pending_splits.is_empty():
		return
	for entry in _pending_splits:
		for k in 2:
			# Shared simulation randomness, so it draws from _rng, not any one
			# player's card stream — a split is the world's event, not a choice.
			var at: Vector2 = entry[0] + Vector2(
				_rng.randf_range(-34.0, 34.0),
				_rng.randf_range(-34.0, 34.0))
			var hp: float = entry[2]
			var idx := enemies.spawn(_spawn_at(at), Vector2.ZERO, hp,
				20.0, _fork_bomb_index)
			if idx < 0:
				continue        # pool full: drop the child rather than overflow
			_spawn_enemy_state(idx, hp, EnemyTable.Behaviour.CHARGER)
			_split_gen[idx] = entry[1]
			# Children are not a second payday.
			_rewarded[idx] = 1
	_pending_splits.clear()

## null_ptr leaves a damaging afterimage each time it drops out of the world, so
## a long fight progressively denies you ground.
func _leave_afterimage(at: Vector2) -> void:
	terrain.add_temp_zone(at, AFTERIMAGE_RADIUS, Terrain.Kind.HAZARD,
		AFTERIMAGE_SECONDS)

func _spawn_miniboss(type_index: int) -> void:
	var t = enemy_types[type_index]
	# Shared simulation randomness: the spawn angle is the world's, not a player's.
	var a := _rng.randf() * TAU
	var ring_slot := maxi(_next_live_cycle(), 0)
	var at := _spawn_at(player_pos[ring_slot] + DetMath.unit(a) * 620.0)
	var hp: float = t.integrity * _hp_mult()
	var idx := enemies.spawn(at, Vector2.ZERO, hp, 26.0, type_index)
	if idx < 0:
		return
	_spawn_enemy_state(idx, hp, t.behaviour)
	_arriving[idx] = ARRIVAL_TOTAL
	feel.emit("miniboss_charge")
	director.spawned += 1
	emit_signal("stats_changed")

func _spawn_worm(at: Vector2) -> bool:
	var t = enemy_types[WORM_TYPE]
	var n := _worm_length()
	if enemies.count + n > MAX_ENEMIES:
		return false
	var id := _next_worm_id
	_next_worm_id += 1
	var trail := PackedVector2Array()
	trail.resize(WORM_TRAIL_LEN)
	trail.fill(at)
	_worm_trail[id] = trail
	_worm_cursor[id] = 0
	for k in n:
		var whp: float = t.integrity * _hp_mult() * (RouteTable.HP[route_active] if route_active >= 0 else 1.0)
		var idx := enemies.spawn(_spawn_at(at), Vector2.ZERO,
			whp, ENEMY_RADIUS, WORM_TYPE)
		if idx < 0:
			return k > 0
		# After _spawn_enemy_state, which zeroes _worm_id.
		_spawn_enemy_state(idx, whp)
		_worm_id[idx] = id
		_worm_seg[idx] = k
	return true

func _worm_sample(id: int, steps_back: int) -> Vector2:
	var trail: PackedVector2Array = _worm_trail[id]
	var c: int = _worm_cursor[id]
	return trail[(c - steps_back + WORM_TRAIL_LEN * 2) % WORM_TRAIL_LEN]

func _step2_integrate(dt: float) -> int:
	# The simulation reads its slot and nothing else. Where the direction came
	# from — keyboard, stick, a headless driver, a packet — was settled in
	# _poll_local_input, above the guard, and is none of the tick's business.
	# Grid-reading actions (Bulwark/Virus skill AoE, Virus Aura, landmine trigger,
	# homing re-acquire, and grid-based shard pull) are deferred to
	# _step3b_post_grid() right after _step3_rebuild() so `grid` is pure
	# intra-tick derived state and can never read stale indices or desync after
	# a snapshot restore.
	var skill_aoe_mask := 0
	for s in SessionRules.MAX_PLAYERS:
		if slot_state[s] != SlotState.LIVE:
			continue
		if _skill_cd[s] > 0.0:
			_skill_cd[s] = maxf(0.0, _skill_cd[s] - dt)
		if _skill_active[s] > 0.0:
			_skill_active[s] = maxf(0.0, _skill_active[s] - dt)
		var world_dir: Vector2 = inputs[s]
		if aims[s].length_squared() > 0.0:
			player_facing[s] = aims[s]
		elif world_dir.length_squared() > 0.0:
			player_facing[s] = world_dir.normalized()
		if (_flags[s] & Lockstep.FLAG_SKILL) != 0 and _skill_cd[s] <= 0.0:
			var prog: String = _program[s]
			if prog == "bulwark" or prog == "virus":
				skill_aoe_mask |= 1 << s
			else:
				_activate_skill(s)
		var pos_before := player_pos[s]
		var p := pos_before
		if _program[s] == "ghost" and _skill_active[s] > 0.0:
			var dash_dir := _skill_dir[s]
			if dash_dir.length_squared() < 0.01:
				dash_dir = Vector2.RIGHT
			var proposed := pos_before + dash_dir * (_eff_clock_speed(s) * 3.2) * dt
			proposed = _leash(s, proposed)
			p = terrain.slide(pos_before, proposed - pos_before)
		elif world_dir.length_squared() > 0.0:
			# The LEASH, tested on the PROPOSED position before the terrain slide
			# and clamped on the excess axis only, toward the rest of the party:
			# a soft wall a little over three screens from the farthest teammate,
			# so the party can never span more than the grid window. Solo has no
			# teammate to measure against and is unaffected.
			var proposed := pos_before + world_dir * _eff_clock_speed(s) * dt
			proposed = _leash(s, proposed)
			p = terrain.slide(pos_before, proposed - pos_before)
		# Clamped to the GRID, not the arena: the corridor lies legitimately
		# outside the arena rect, and the margin's solid cells are what actually
		# stop you.
		p = p.clamp(terrain.origin + Vector2(40, 40),
			terrain.origin + terrain.size - Vector2(40, 40))
		player_pos[s] = p
		player_vel[s] = (p - pos_before) / maxf(dt, 0.0001)
		if player_iframe[s] > 0.0:
			player_iframe[s] -= dt
	# The players have moved for this tick; pack the LIVE positions once for
	# every per-entity scan that follows.
	_refresh_live_cache()
	caches.step_pickups(dt)
	for s in SessionRules.MAX_PLAYERS:
		if slot_state[s] != SlotState.LIVE:
			continue
		var picked := caches.collect_near(player_pos[s], pickup_radius[s])
		for kind in picked:
			_collect_pickup(s, kind)
		var csub := caches.collect_chest_near(player_pos[s])
		if csub > 0:
			_open_chest(s, csub)
	for wi in _ward_left.size():
		if _ward_left[wi] > 0.0 and _is_live(_owner_slot(wi)):
			_ward_left[wi] -= dt
	for si in _shield_left.size():
		if _shield_left[si] > 0.0 and _is_live(_owner_slot(si)):
			_shield_left[si] -= dt
	for zi in _zone_recharge.size():
		if _zone_recharge[zi] > 0.0:
			_zone_recharge[zi] -= dt
			if _zone_recharge[zi] <= 0.0:
				_zone_recharge[zi] = 0.0
				_zone_flips[zi] = 0

	# Heads and ordinary enemies move first so the trail is current before the
	# segments sample it this same tick.
	var en_count := enemies.count
	var nlive_e := _live_pos.size()
	var sec_speed := SessionRules.security_speed_mult(security_level)
	var knock_decay := minf(KNOCK_DECAY * dt, 1.0)
	var etype_arr := enemies.type_index
	var eforce_arr := enemies.force
	var wid_arr := _worm_id
	var wseg_arr := _worm_seg
	var arr_arr := _arriving
	var slow_l_arr := _slow_left
	var slow_f_arr := _slow_factor
	var eb_arr := _enemy_behaviour
	var es_arr := _enemy_speed
	var imb_arr := _is_miniboss_type
	var brow := _boss_row
	var sent_exp := _sentinel_exposed
	var chase_beh := EnemyTable.Behaviour.CHASE
	for i in en_count:
		var wid := wid_arr[i]
		if wid != 0 and wseg_arr[i] != 0:
			continue
		# The arrival timer runs on the SIMULATION clock, not the presentation
		# one: a boss must not finish materialising behind a card screen.
		if arr_arr[i] > 0.0:
			var was: float = arr_arr[i]
			var rem := maxf(0.0, was - dt)
			_arriving[i] = rem
			# The crossing, not the value: one flash per arrival rather than one
			# per frame of the pop.
			if was > ARRIVAL_POP and rem <= ARRIVAL_POP:
				var ice := _is_boss_type(etype_arr[i])
				feel.add_trauma(0.8 if ice else 0.5)
				if ice: _boss_sound(1)
				else: feel.emit("miniboss_arrive")
				_fx.append([FxKind.RIPPLE, enemies.pos[i], Vector2.RIGHT, 40.0, FX_LIFE * 5.0, Color(2.4, 2.2, 2.0)])
			enemies.vel[i] = Vector2.ZERO
			continue
		var ti := etype_arr[i]
		if not sent_exp and ti == brow:
			enemies.vel[i] = Vector2.ZERO
			enemies.force[i] = Vector2.ZERO
			continue
		var ep := enemies.pos[i]
		var desired: Vector2
		# Fast inline path for the common swarm case (CHASE, non-boss,
		# non-miniboss): avoids _behave/_approach_dir/Object derefs while
		# preserving bit-identical math.
		if eb_arr[ti] == chase_beh and ti != brow and imb_arr[ti] == 0:
			if nlive_e == 0:
				_enemy_target[i] = -1
				_target_slot = 0
				desired = Vector2.ZERO
			else:
				var mk := 0
				var md := ep.distance_squared_to(_live_pos[0])
				for k in range(1, nlive_e):
					var dk := ep.distance_squared_to(_live_pos[k])
					if dk < md:
						md = dk
						mk = k
				var ts := _live_of[mk]
				_target_slot = ts
				_enemy_target[i] = ts
				var sp := es_arr[ti] * sec_speed
				if slow_l_arr[i] > 0.0:
					sp *= slow_f_arr[i]
				desired = (player_pos[ts] - ep).normalized() * sp
		else:
			desired = _behave(i, enemy_types[ti], dt)
		var kn := _knock[i]
		var vel := desired + eforce_arr[i] + kn
		enemies.vel[i] = vel
		if kn != Vector2.ZERO:
			_knock[i] = kn.lerp(Vector2.ZERO, knock_decay)
		# Worms phase through terrain, HEADS INCLUDED. Segments are sampled from
		# the head's trail rather than integrated, so colliding the head alone
		# would stretch the body through the wall the head is stuck against.
		if wid != 0:
			var np := ep + vel * dt
			enemies.pos[i] = np
			var c: int = (_worm_cursor[wid] + 1) % WORM_TRAIL_LEN
			_worm_cursor[wid] = c
			var trail: PackedVector2Array = _worm_trail[wid]
			trail[c] = np
			_worm_trail[wid] = trail
		else:
			# Hard rejection, not a hope. Avoidance is steering and can fail on a
			# concave wall; this is what makes "no enemy ends a tick inside rock"
			# true for every enemy on every tick regardless of how steering did.
			enemies.pos[i] = terrain.slide(ep, vel * dt)
	if not _worm_trail.is_empty():
		for i in en_count:
			var wid := wid_arr[i]
			if wid == 0 or wseg_arr[i] == 0:
				continue
			if not _worm_trail.has(wid):
				continue
			if arr_arr[i] > 0.0:
				_arriving[i] = maxf(0.0, arr_arr[i] - dt)
				continue
			var prev := enemies.pos[i]
			enemies.pos[i] = _worm_sample(wid, wseg_arr[i] * WORM_SEG_STEPS)
			enemies.vel[i] = (enemies.pos[i] - prev) / maxf(dt, 0.0001)
	for i in projectiles.count:
		# Orbiters have a PARAMETRIC position rather than a velocity, so they
		# ride the player instead of flying away from where they were fired.
		if _orbit_left[i] > 0.0:
			_orbit_left[i] -= dt
			if _orbit_left[i] <= 0.0:
				projectiles.state[i] = Population.DEAD
				continue
			_orbit_phase[i] += ORBIT_RATE * dt
			# Re-anchored on the OWNING slot: an orbiter rides the player who
			# fired it, never whoever happens to be slot zero. Expire if its
			# owner slot is invalid or no longer LIVE.
			var anchor := _owner_slot(_proj_owner[i])
			if anchor < 0 or slot_state[anchor] != SlotState.LIVE:
				projectiles.state[i] = Population.DEAD
				continue
			var or_r := _resolved(_proj_owner[i])
			var dist := or_r.radius if or_r != null and or_r.radius > 0.0 else 92.0
			projectiles.pos[i] = player_pos[anchor] + DetMath.unit(_orbit_phase[i]) * dist
			continue
		# Mines sit still; fuse ages here and proximity detonation runs in
		# _step3b_post_grid against the fresh current-tick grid.
		if _mine_left[i] > 0.0:
			_mine_left[i] -= dt
			if _mine_left[i] <= 0.0:
				projectiles.state[i] = Population.DEAD
			continue
		var pe := _proj_owner[i]
		var pr := _resolved(pe)
		if pr != null and pr.homing > 0.0:
			var tj := _proj_target[i]
			_proj_reacquire[i] = maxf(0.0, _proj_reacquire[i] - dt)
			# Steer toward a valid bound target; re-acquisition runs in
			# _step3b_post_grid once this tick's grid is built.
			if tj >= 0 and tj < enemies.count \
					and enemies.generation[tj] == _proj_target_gen[i] \
					and enemies.state[tj] == Population.ALIVE:
				# DetMath, not Vector2.angle()/rotated(): those call sinf/cosf/
				# atan2f on real_t (float32), which is why this is the ONE site
				# the cross-architecture probe caught. Measured: rotated()
				# disagrees with the double path on 78.6% of calls.
				var want := DetMath.angle(enemies.pos[tj] - projectiles.pos[i])
				var have := DetMath.angle(projectiles.vel[i])
				var max_turn := pr.homing * dt
				var diff := wrapf(want - have, -PI, PI)
				if diff >= max_turn:
					projectiles.vel[i] = DetMath.rotate_sc(projectiles.vel[i], _homing_sin[pe], _homing_cos[pe])
				elif diff <= -max_turn:
					projectiles.vel[i] = DetMath.rotate_sc(projectiles.vel[i], -_homing_sin[pe], _homing_cos[pe])
				else:
					projectiles.vel[i] = DetMath.rotate(projectiles.vel[i], diff)
		projectiles.pos[i] += projectiles.vel[i] * dt
		# Population stores no scalar speed, so the step is the velocity's
		# length: one sqrt per live projectile per tick, bounded by
		# MAX_PROJECTILES. This is the first thing that can mark a projectile
		# dead in step 2, which is why _step6_detect needs its state guard.
		_proj_dist_left[i] -= projectiles.vel[i].length() * dt
		if _proj_dist_left[i] <= 0.0:
			_expire_projectile(i)
		# Terrain stops shots. This is what makes a wall cover rather than
		# decoration, and it is the same O(1) lookup the player's movement uses.
		elif terrain.is_solid(projectiles.pos[i]):
			_expire_projectile(i)
	for i in botnet.count:
		_botnet_life[i] -= dt
	# Global magnet pickup (does not query grid). If the holder left or died,
	# drop the magnet immediately so teammates' normal shard pull resumes.
	if _magnet_timer > 0.0:
		if not _is_live(_magnet_slot):
			_magnet_timer = 0.0
			_magnet_slot = -1
		else:
			_magnet_timer = maxf(0.0, _magnet_timer - dt)
			if _magnet_timer <= 0.0:
				_magnet_slot = -1
			elif shards.count > 0:
				var mp := player_pos[_magnet_slot]
				for si in shards.count:
					if shards.state[si] != Population.ALIVE:
						continue
					var md_v := mp - shards.pos[si]
					var mdist := md_v.length()
					if mdist > 0.01:
						shards.pos[si] += (md_v / mdist) * minf(620.0 * dt, mdist)
	if tick % 30 == 0 and shards.count > SHARD_MERGE_THRESHOLD:
		_merge_shards()
	return skill_aoe_mask

func _collect_pickup(s: int, kind: int) -> void:
	var origin := player_pos[s]
	match kind:
		ArenaCaches.DropKind.REPAIR:
			var r2 := 260.0 * 260.0
			for t in SessionRules.MAX_PLAYERS:
				if slot_state[t] == SlotState.LIVE and player_pos[t].distance_squared_to(origin) <= r2:
					_heal_player(t, _eff_integrity(t) * 0.25)
			feel.emit("pickup_repair")
			emit_signal("stats_changed")
		ArenaCaches.DropKind.MAGNET:
			_magnet_slot = s
			_magnet_timer = 3.0
			feel.emit("pickup_magnet")
		ArenaCaches.DropKind.EMP:
			var emp_r2 := 320.0 * 320.0
			var emp_dmg := 40.0 * float(subnet)
			var gid := _gid(s, 0)
			var src := gid if (gid >= 0 and gid < resolved.size() and resolved[gid] != null) else -1
			for e in enemies.count:
				if enemies.state[e] != Population.ALIVE:
					continue
				if _arriving[e] > 0.0 or _submerged[e] != 0 or _boss_shielded(e):
					continue
				if enemies.pos[e].distance_squared_to(origin) <= emp_r2:
					queue.append(HitQueue.Kind.DAMAGE, src, e, enemies.generation[e], emp_dmg)
			var hi := 0
			while hi < hostiles.count:
				if hostiles.pos[hi].distance_squared_to(origin) <= emp_r2:
					_hostile_life[hi] = _hostile_life[hostiles.count - 1]
					hostiles.despawn(hi)
				else:
					hi += 1
			_fx.append([FxKind.PULSE, origin, Vector2.RIGHT, 320.0, FX_LIFE * 2.5, Color(0.4, 1.9, 2.2)])
			feel.emit("pickup_emp")
		ArenaCaches.DropKind.SALVAGE:
			salvage += 60 * subnet
			emit_signal("stats_changed")
			feel.emit("pickup")

func _open_chest(collector: int, csub: int) -> void:
	var bonus := 100 * csub
	salvage += bonus
	var summary := "LOOT CHEST // +%d SALVAGE" % bonus
	for t in SessionRules.MAX_PLAYERS:
		if slot_state[t] != SlotState.LIVE:
			continue
		var pairs := _fusion_pairs(t)
		if not pairs.is_empty():
			_open_offer(t, OfferKind.FUSION, pairs)
			if t == local_slot:
				summary = "LOOT CHEST // FUSION READY (+%d SALVAGE)" % bonus
		else:
			var lo: Loadout = loadouts[t]
			var upgradable := []
			if lo != null:
				for ex in lo.exploits:
					for em in ex.equipped():
						if em.can_rank_up():
							upgradable.append(em)
			if not upgradable.is_empty():
				var pick: EquippedModule = upgradable[_card_rng[t].randi_range(0, upgradable.size() - 1)]
				pick.rank += 1
				_recompile(t)
				if t == local_slot:
					summary = "LOOT CHEST // %s R%d (+%d SALVAGE)" % [pick.module.display_name, pick.rank, bonus]
			else:
				salvage += 50
				if t == local_slot:
					summary = "LOOT CHEST // MAXED (+%d SALVAGE)" % (bonus + 50)
	_hitstop()
	_fx.append([FxKind.BLAST, player_pos[collector], Vector2.RIGHT, 120.0, FX_LIFE * 2.2, Color(2.0, 1.65, 0.35)])
	feel.add_trauma(0.45)
	feel.emit("chest_open")
	emit_signal("stats_changed")
	emit_signal("chest_opened", summary)

func _damage_caches(pos: Vector2, radius: float, dmg: float) -> void:
	if dmg <= 0.0 or caches.cache_count <= 0:
		return
	var broken := caches.damage_in_radius(pos, radius, dmg)
	for ci in broken:
		_fx.append([FxKind.BLAST, caches.cache_pos[ci], Vector2.RIGHT, 42.0, FX_LIFE * 1.6, Color(0.45, 2.0, 1.35)])
		feel.emit("cache_break")

func _merge_shards() -> void:
	_merge_shard_tier(0, 1, 5.0, 8.0, SHARD_TIER1_RADIUS)
	_merge_shard_tier(1, 2, 25.0, 10.0, SHARD_TIER2_RADIUS)

func _merge_shard_tier(from_tier: int, to_tier: int, new_xp: float,
		new_radius: float, radius: float) -> void:
	var n := shards.count
	if n < SHARD_MERGE_GROUP:
		return
	var inv_cell := 1.0 / radius
	var dist_sq := radius * radius
	var sstate := shards.state
	var stype := shards.type_index
	var spos := shards.pos
	var elig_n := 0
	for i in n:
		if sstate[i] != Population.ALIVE or stype[i] != from_tier:
			continue
		_merge_elig[elig_n] = i
		var p := spos[i]
		_merge_cx[i] = int(floor(p.x * inv_cell))
		_merge_cy[i] = int(floor(p.y * inv_cell))
		elig_n += 1
	if elig_n < SHARD_MERGE_GROUP:
		return
	# Insert in reverse so head->next walks in exact ascending index order,
	# matching the original Array bucket order with zero heap allocations.
	var touched_n := 0
	for ei in range(elig_n - 1, -1, -1):
		var i := _merge_elig[ei]
		var b := (_merge_cx[i] * 73856093 ^ _merge_cy[i] * 19349663) & MERGE_HASH_MASK
		var prev := _merge_head[b]
		if prev == -1:
			_merge_touched[touched_n] = b
			touched_n += 1
		_merge_next[i] = prev
		_merge_head[b] = i
	var merged_any := false
	var need := SHARD_MERGE_GROUP - 1
	var m0 := -1; var m1 := -1; var m2 := -1; var m3 := -1
	for ei in elig_n:
		var i := _merge_elig[ei]
		if shards.state[i] != Population.ALIVE or shards.type_index[i] != from_tier:
			continue
		var anchor := spos[i]
		var cx := _merge_cx[i]
		var cy := _merge_cy[i]
		var found := 0
		# Check own cell (0, 0) first: in dense clusters all 4 matches usually
		# sit in the same bucket, skipping the 8 surrounding hash probes.
		const _MERGE_OFFS_X := [-1, 0, 1, -1, 0, 1, -1, 0, 1]
		const _MERGE_OFFS_Y := [-1, -1, -1, 0, 0, 0, 1, 1, 1]
		for oi in 9:
			var ncx: int = cx + _MERGE_OFFS_X[oi]
			var ncy: int = cy + _MERGE_OFFS_Y[oi]
			var b := (ncx * 73856093 ^ ncy * 19349663) & MERGE_HASH_MASK
			var prev_j := -1
			var j := _merge_head[b]
			while j >= 0:
				var nxt := _merge_next[j]
				if j <= i or shards.state[j] != Population.ALIVE:
					if prev_j < 0:
						_merge_head[b] = nxt
					else:
						_merge_next[prev_j] = nxt
					j = nxt
					continue
				if _merge_cx[j] == ncx and _merge_cy[j] == ncy \
						and shards.type_index[j] == from_tier \
						and anchor.distance_squared_to(spos[j]) <= dist_sq:
					if found == 0: m0 = j
					elif found == 1: m1 = j
					elif found == 2: m2 = j
					else: m3 = j
					found += 1
					if found >= need:
						break
				prev_j = j
				j = nxt
			if found >= need:
				break
		if found >= need:
			shards.type_index[i] = to_tier
			shards.integrity[i] = new_xp
			shards.radius[i] = new_radius
			shards.state[m0] = Population.DEAD
			if need >= 2: shards.state[m1] = Population.DEAD
			if need >= 3: shards.state[m2] = Population.DEAD
			if need >= 4: shards.state[m3] = Population.DEAD
			merged_any = true
	for tk in touched_n:
		_merge_head[_merge_touched[tk]] = -1
	if merged_any:
		var k := 0
		while k < shards.count:
			if shards.state[k] != Population.ALIVE:
				shards.despawn(k)
			else:
				k += 1

## Pack the LIVE slots' positions and ids for this tick's per-entity scans.
func _refresh_live_cache() -> void:
	_live_pos.clear()
	_live_of.clear()
	for s in SessionRules.MAX_PLAYERS:
		if slot_state[s] == SlotState.LIVE:
			_live_pos.append(player_pos[s])
			_live_of.append(s)

func _activate_skill(s: int) -> void:
	var prog: String = _program[s]
	_skill_cd[s] = ProgramTable.skill_cooldown(prog)
	var at := player_pos[s]
	var gid := _gid(s, 0)
	if s != local_slot:
		_skill_rings.append([s, SKILL_RING_LIFE])
	match prog:
		"operator":
			_skill_active[s] = 2.5
			_fx.append([FxKind.RIPPLE, at, Vector2.RIGHT, 110.0, FX_LIFE * 2.5, Color(0.35, 1.85, 2.2)])
			feel.emit("skill_operator")
		"ghost":
			_skill_active[s] = 0.22
			if inputs[s].length_squared() > 0.0:
				_skill_dir[s] = inputs[s].normalized()
			elif player_facing[s].length_squared() > 0.0:
				_skill_dir[s] = player_facing[s].normalized()
			else:
				_skill_dir[s] = Vector2.RIGHT
			player_iframe[s] = maxf(player_iframe[s], 0.28)
			_fx.append([FxKind.DASH, at, _skill_dir[s], 72.0, FX_LIFE * 1.8, Color(0.55, 2.0, 1.85)])
			feel.emit("skill_ghost")
		"bulwark":
			var dmg := 28.0 * float(subnet)
			var r2 := 180.0 * 180.0
			var n := grid.query_radius_into(at, 180.0, _buf, Grid.M_ENEMY)
			for k in mini(n, _buf.size()):
				var e := Grid.index_of(_buf[k])
				if e < 0 or e >= enemies.count or enemies.state[e] != Population.ALIVE:
					continue
				if _arriving[e] > 0.0 or _submerged[e] != 0 or _boss_shielded(e):
					continue
				if enemies.pos[e].distance_squared_to(at) > r2:
					continue
				queue.append(HitQueue.Kind.DAMAGE, gid, e, enemies.generation[e], dmg)
				var away := enemies.pos[e] - at
				if away.length_squared() > 0.01:
					apply_knockback(e, away.normalized() * 520.0)
				else:
					apply_knockback(e, player_facing[s] * 520.0)
			player_shield[s] = minf(_eff_integrity(s), player_shield[s] + 24.0)
			_fx.append([FxKind.PULSE, at, Vector2.RIGHT, 180.0, FX_LIFE * 2.2, Color(2.1, 1.65, 0.55)])
			feel.emit("skill_bulwark")
		"virus":
			var corr := 18.0 * SpawnDirector.threshold_mult(subnet)
			var r2 := 220.0 * 220.0
			var n := grid.query_radius_into(at, 220.0, _buf, Grid.M_ENEMY)
			for k in mini(n, _buf.size()):
				var e := Grid.index_of(_buf[k])
				if e < 0 or e >= enemies.count or enemies.state[e] != Population.ALIVE:
					continue
				if _arriving[e] > 0.0 or _submerged[e] != 0 or _boss_shielded(e):
					continue
				if enemies.pos[e].distance_squared_to(at) > r2:
					continue
				queue.append(HitQueue.Kind.CORRUPTION, gid, e, enemies.generation[e], corr)
			for k in botnet.count:
				if botnet.state[k] == Population.ALIVE:
					_botnet_life[k] += 3.0
			_fx.append([FxKind.RIPPLE, at, Vector2.RIGHT, 220.0, FX_LIFE * 2.4, Color(1.55, 0.55, 2.2)])
			feel.emit("skill_virus")
	emit_signal("stats_changed")

func skill_cd_remaining(slot: int) -> float:
	if slot < 0 or slot >= _skill_cd.size():
		return 0.0
	return _skill_cd[slot]

func skill_cd_max(slot: int) -> float:
	if slot < 0 or slot >= _program.size():
		return ProgramTable.skill_cooldown("operator")
	return ProgramTable.skill_cooldown(_program[slot])

func skill_is_active(slot: int) -> bool:
	if slot < 0 or slot >= _skill_active.size():
		return false
	return _skill_active[slot] > 0.0

func skill_name(slot: int) -> String:
	if slot < 0 or slot >= _program.size():
		return ProgramTable.skill_name("operator")
	return ProgramTable.skill_name(_program[slot])

## Hold a proposed position inside LEASH of every other LIVE slot, per axis.
## Only the axis that overshoots is clamped, and only by the excess, so a
## teammate walking away is stopped rather than yanked. Returns the proposal
## unchanged when this is the only LIVE slot.
func _leash(slot: int, proposed: Vector2) -> Vector2:
	var lo := Vector2(INF, INF)
	var hi := Vector2(-INF, -INF)
	var others := 0
	for o in SessionRules.MAX_PLAYERS:
		if o == slot or slot_state[o] != SlotState.LIVE:
			continue
		lo = lo.min(player_pos[o])
		hi = hi.max(player_pos[o])
		others += 1
	if others == 0:
		return proposed
	var leash := float(SessionRules.LEASH)
	var out := proposed
	out.x = clampf(out.x, hi.x - leash, lo.x + leash)
	out.y = clampf(out.y, hi.y - leash, lo.y + leash)
	return out

func _age_fx(dt: float) -> void:
	_worm_boss_regen_flash = maxf(0.0, _worm_boss_regen_flash - dt)
	for f in enemies.count:
		if _hit_flash[f] > 0.0:
			_hit_flash[f] = maxf(0.0, _hit_flash[f] - dt * HIT_FLASH_DECAY)
	var i := 0
	while i < _fx.size():
		_fx[i][4] -= dt
		if _fx[i][4] <= 0.0:
			_fx.remove_at(i)
		else:
			i += 1

func _step3_rebuild() -> void:
	# Rebuilt whole, every tick. Only enemies live in the spatial grid: nobody
	# queries projectiles or botnet from it, and shards are only tested near
	# the 1-4 LIVE players via direct AABB scan. Keeping the grid enemies-only
	# cuts rebuild work 4x and keeps every enemy query free of non-enemy cells.
	var en := enemies.count
	var estate := enemies.state
	var esub := _submerged
	var earr := _arriving
	if _sentinel_exposed:
		for i in en:
			_no_grid[i] = 1 if (estate[i] != Population.ALIVE or esub[i] != 0 or earr[i] > 0.0) else 0
	else:
		var etype := enemies.type_index
		var brow := _boss_row
		for i in en:
			_no_grid[i] = 1 if (estate[i] != Population.ALIVE or esub[i] != 0 or earr[i] > 0.0 or etype[i] == brow) else 0
	grid.set_window(_party_window())
	grid.rebuild_enemies(enemies.pos, en, _no_grid)

## Grid-reading actions split out of _step2_integrate so NOTHING in the tick
## reads `grid` before _step3_rebuild(). That makes `grid` pure intra-tick
## derived state: zero stale pre-recycle indices and zero post-restore desync.
func _step3b_post_grid(dt: float, skill_aoe_mask: int) -> void:
	for s in SessionRules.MAX_PLAYERS:
		if slot_state[s] != SlotState.LIVE:
			continue
		if (skill_aoe_mask & (1 << s)) != 0 and _skill_cd[s] <= 0.0:
			_activate_skill(s)
		if phase == Phase.FIGHTING and _program[s] == "virus":
			_virus_aura_acc[s] += dt
			if _virus_aura_acc[s] >= 0.5:
				_virus_aura_acc[s] -= 0.5
				var origin := player_pos[s]
				var r2 := 110.0 * 110.0
				var gid := _gid(s, 0)
				var vn := grid.query_radius_into(origin, 110.0, _buf, Grid.M_ENEMY)
				for k in mini(vn, _buf.size()):
					var e := Grid.index_of(_buf[k])
					if e < 0 or e >= enemies.count or enemies.state[e] != Population.ALIVE:
						continue
					if _arriving[e] > 0.0 or _submerged[e] != 0 or _boss_shielded(e):
						continue
					if enemies.pos[e].distance_squared_to(origin) <= r2:
						queue.append(HitQueue.Kind.CORRUPTION, gid, e, enemies.generation[e], 1.25)
	for i in projectiles.count:
		if projectiles.state[i] != Population.ALIVE:
			continue
		if _mine_left[i] > 0.0:
			if grid.has_enemy_in_radius(projectiles.pos[i], MINE_TRIGGER):
				var mo := _resolved(_proj_owner[i])
				_detonate(i, mo.radius if mo != null else 0.0)
			continue
		if _orbit_left[i] > 0.0:
			continue
		var pe := _proj_owner[i]
		var pr := _resolved(pe)
		if pr != null and pr.homing > 0.0 and _proj_reacquire[i] <= 0.0:
			var tj := _proj_target[i]
			if tj < 0 or tj >= enemies.count \
					or enemies.generation[tj] != _proj_target_gen[i] \
					or enemies.state[tj] != Population.ALIVE:
				tj = _pick_target(HOMING_REACQUIRE, pr.targeting, projectiles.pos[i])
				_proj_target[i] = tj
				_proj_target_gen[i] = enemies.generation[tj] if tj >= 0 else -1
				if tj < 0:
					_proj_reacquire[i] = HOMING_RETRY
	var nlive := _live_pos.size()
	if _magnet_timer <= 0.0 and nlive > 0 and shards.count > 0:
		var spos_arr := shards.pos
		var sstate_arr := shards.state
		var scount := shards.count
		var pull_step := 300.0 * dt
		if nlive == 1:
			var sp := _live_pos[0]
			var reach := pickup_radius[_live_of[0]] * 2.2
			var reach2 := reach * reach
			var min_x := sp.x - reach
			var max_x := sp.x + reach
			var min_y := sp.y - reach
			var max_y := sp.y + reach
			for si in scount:
				var spos := spos_arr[si]
				if spos.x < min_x or spos.x > max_x or spos.y < min_y or spos.y > max_y:
					continue
				if sstate_arr[si] != Population.ALIVE:
					continue
				var d := sp - spos
				if d.length() < reach:
					shards.pos[si] += d.normalized() * 300.0 * dt
		else:
			var min_x := INF
			var max_x := -INF
			var min_y := INF
			var max_y := -INF
			for k in nlive:
				var p := _live_pos[k]
				var r := pickup_radius[_live_of[k]] * 2.2
				if p.x - r < min_x: min_x = p.x - r
				if p.x + r > max_x: max_x = p.x + r
				if p.y - r < min_y: min_y = p.y - r
				if p.y + r > max_y: max_y = p.y + r
			for si in scount:
				var spos := spos_arr[si]
				if spos.x < min_x or spos.x > max_x or spos.y < min_y or spos.y > max_y:
					continue
				if sstate_arr[si] != Population.ALIVE:
					continue
				var best_k := 0
				var best_d2 := spos.distance_squared_to(_live_pos[0])
				for k2 in range(1, nlive):
					var d2 := spos.distance_squared_to(_live_pos[k2])
					if d2 < best_d2:
						best_d2 = d2
						best_k = k2
				var reach := pickup_radius[_live_of[best_k]] * 2.2
				if best_d2 < reach * reach:
					var d := _live_pos[best_k] - spos
					if d.length() < reach:
						shards.pos[si] += d.normalized() * 300.0 * dt

## The world rectangle the spatial grid covers this tick: the bounding box of
## every LIVE slot grown by half a GRID_WINDOW on every side, never smaller than
## a GRID_WINDOW square, held inside the terrain grid, and cell-snapped outward
## — origin floored, span ceiled to whole cells. A lone player yields exactly the
## old follow-the-player 3200 square; a spread party yields up to the 7200 cap
## the leash guarantees.
func _party_window() -> Rect2:
	var half := GRID_WINDOW * 0.5
	var b := _party_bounds().grow(half)
	var origin := (b.position / CELL).floor() * CELL
	var span := (b.size / CELL).ceil() * CELL
	span = span.max(Vector2(GRID_WINDOW, GRID_WINDOW))
	span = span.min(Vector2(SessionRules.MAX_WINDOW, SessionRules.MAX_WINDOW))
	# Hold the window inside the terrain grid. Terrain bounds are cell-aligned and
	# the span is a whole number of cells, so the clamp keeps the origin aligned;
	# with the terrain far larger than the window it is a no-op away from the very
	# edges.
	var lo: Vector2 = terrain.origin
	var hi: Vector2 = terrain.origin + terrain.size - span
	if hi.x >= lo.x:
		origin.x = clampf(origin.x, lo.x, hi.x)
	if hi.y >= lo.y:
		origin.y = clampf(origin.y, lo.y, hi.y)
	return Rect2(origin, span)

## Steering is time-sliced across STEER_SLICES ticks: each tick recomputes one
## slice and every other enemy keeps the force it was last given. At 60 Hz a
## force is at most 2 ticks (33 ms) stale, which is invisible on a separation
## nudge, and it was the largest single item in the tick by a wide margin.
func _step4_steer() -> void:
	_steer_phase = (_steer_phase + 1) % STEER_SLICES
	var i := _steer_phase
	while i < enemies.count:
		# Garnish rather than the meal — the integrate gate already stops an
		# arriving boss moving — but it keeps neighbours from shoving a ghost.
		if _arriving[i] > 0.0:
			i += STEER_SLICES
			continue
		if _worm_id[i] != 0 and _worm_seg[i] != 0:
			i += STEER_SLICES
			continue
		var here := enemies.pos[i]
		# The target _behave chose this tick, so the range gate and the avoidance
		# direction below agree with the steer target.
		var ts := _enemy_target[i]
		if ts < 0 or here.distance_squared_to(player_pos[ts]) > STEER_RANGE_SQ:
			enemies.force[i] = Vector2.ZERO
			i += STEER_SLICES
			continue
		var push := grid.separation_push(here, SEPARATION_RADIUS, i)
		var beh: int = enemy_types[enemies.type_index[i]].behaviour
		if beh == EnemyTable.Behaviour.CHASE:
			var over := (push * 2.2).length_squared() > CHASE_JOSTLE_FORCE * CHASE_JOSTLE_FORCE
			if over and _chase_jostling[i] == 0: feel.emit_voice(Feel.VOICE_CHASE)
			_chase_jostling[i] = 1 if over else 0
		var avoid_dir := (here - player_pos[ts]) if beh == EnemyTable.Behaviour.COURIER else (player_pos[ts] - here)
		enemies.force[i] = push * 2.2 + terrain.avoid(here, avoid_dir)
		i += STEER_SLICES

## Event triggers respond only when off cooldown. Returns false when the
## exploit is still recovering, so callers can skip the emit.
## Fire every exploit whose trigger matches. The event triggers all share this;
## each hook only has to name its kind.
func _fire_trigger(kind: int) -> void:
	for ei in resolved.size():
		var r: ResolvedExploit = resolved[ei]
		if r != null and not r.inert and r.trigger_kind == kind and _is_live(_owner_slot(ei)):
			_try_event_fire(ei, r)

## Bounded for the same reason FIRE_BUDGET bounds the interval path: a stat that
## multiplies emissions is a stat that can be stacked.
const BURST_MAX := 12

func _try_event_fire(ei: int, r: ResolvedExploit) -> bool:
	if _fire_cd[ei] > 0.0:
		return false
	_fire_cd[ei] = r.cooldown
	# Rarity is paid in emissions: a trigger that fires once a level should
	# produce a moment, while one that fires on every hit should not.
	for k in clampi(maxi(int(r.burst), 1), 1, BURST_MAX):
		_emit_vector(ei, r)
	return true

func _step5_fire(dt: float) -> void:
	# Only a LIVE slot's build fires or recovers. A DEAD or ABSENT slot's
	# cooldowns and accumulators are FROZEN — a returning player resumes exactly
	# where they left off, and a parked build cannot keep shooting.
	for ei in _fire_cd.size():
		var owner := _owner_slot(ei)
		if _fire_cd[ei] > 0.0 and _is_live(owner):
			var rate := 1.6 if _program[owner] == "operator" and _skill_active[owner] > 0.0 else 1.0
			_fire_cd[ei] -= dt * rate
	for ei in resolved.size():
		var r: ResolvedExploit = resolved[ei]
		var owner := _owner_slot(ei)
		if r == null or r.inert or not _is_live(owner):
			continue
		if r.trigger_kind != Module.TriggerKind.INTERVAL:
			continue
		var rate := 1.6 if _program[owner] == "operator" and _skill_active[owner] > 0.0 else 1.0
		_fire_acc[ei] += dt * rate
		var fires := 0
		# Bank the remainder rather than zeroing: zeroing quantises the period to
		# tick multiples, so a cooldown of 0.051 fires at 0.0667 — a 24% DPS loss
		# that makes +cooling purchases do nothing until they cross a boundary.
		while _fire_acc[ei] >= r.cooldown and fires < FIRE_BUDGET:
			_fire_acc[ei] -= r.cooldown
			_emit_vector(ei, r)
			fires += 1
		_fire_acc[ei] = minf(_fire_acc[ei], r.cooldown * FIRE_BUDGET)

## Emit one exploit's vector from its OWNING slot's position. `ei` is a gid; the
## owner is decoded once here and every origin, telegraph, target scan and
## shield below reads that slot — never whoever is slot zero.
func _emit_vector(ei: int, r: ResolvedExploit) -> void:
	var owner := _owner_slot(ei)
	if owner < 0:
		return
	var at := player_pos[owner]
	feel.emit(Synth.fire_id(r.vector_kind))
	feel.emit_voice(Feel.VOICE_PLAYER0 + owner)
	feel.kick(owner)
	_trigger_fires[ei] = _trigger_fires.get(ei, 0) + 1
	# Before the match, deliberately. CHAIN returns early when it has no
	# target, and a defensive build on it must still ward — it has already spent
	# its cooldown by the time it reaches here, because _try_event_fire sets
	# _fire_cd before calling this. (BEAM and CONE no longer return early: they
	# fire along facing whether or not anything is there.)
	if r.ward_duration > 0.0:
		_ward_left[ei] = r.ward_duration
	# A shielding exploit grants its pool on fire, capped rather than stacked
	# (shield folds by MAX). A pool with a rearm grants only when the rearm has
	# elapsed: it keeps a payload's shield off the host vector's cadence.
	if r.shield > 0.0 and (r.shield_rearm <= 0.0 or _shield_left[ei] <= 0.0):
		player_shield[owner] = maxf(player_shield[owner], r.shield)
		if r.shield_rearm > 0.0:
			_shield_left[ei] = r.shield_rearm
	match r.vector_kind:
		Module.VectorKind.BROADCAST:
			_fx.append([FxKind.RIPPLE, at, Vector2.RIGHT, r.radius, FX_LIFE, Color(0.5, 1.7, 1.1)])
			_damage_caches(at, r.radius, r.damage)
			var n := grid.query_radius_into(at, r.radius, _buf, Grid.M_ENEMY)
			for k in mini(n, _buf.size()):
				_hit(ei, r, Grid.index_of(_buf[k]))
		Module.VectorKind.BEAM:
			# A capsule along the owner's facing: length radius, half-width
			# BEAM_HALF_WIDTH. Fires whether or not anything is in it.
			var dir: Vector2 = player_facing[owner]
			var mid := at + dir * r.radius * 0.5
			_fx.append([FxKind.BEAM, at, dir, r.radius, FX_LIFE, Color(2.2, 1.4, 2.6)])
			if caches.cache_count > 0 and r.damage > 0.0:
				var cband := BEAM_HALF_WIDTH + ArenaCaches.CACHE_RADIUS
				for ci in mini(caches.cache_count, ArenaCaches.MAX_CACHES):
					if caches.cache_alive[ci] == 0:
						continue
					var crel := caches.cache_pos[ci] - at
					var calong := crel.dot(dir)
					if calong >= -ArenaCaches.CACHE_RADIUS and calong <= r.radius + ArenaCaches.CACHE_RADIUS \
							and absf(crel.cross(dir)) <= cband:
						_damage_caches(caches.cache_pos[ci], 0.0, r.damage)
			var n2 := grid.query_radius_into(mid, r.radius * 0.5 + BEAM_HALF_WIDTH, _buf, Grid.M_ENEMY)
			var kept := 0
			var band := BEAM_HALF_WIDTH + ENEMY_RADIUS
			for k in mini(n2, _buf.size()):
				var j := Grid.index_of(_buf[k])
				var rel := enemies.pos[j] - at
				var along := rel.dot(dir)
				if along < 0.0 or along > r.radius:
					continue
				if absf(rel.cross(dir)) > band:
					continue
				_beam_hits[kept] = j
				_beam_keys[kept] = along
				kept += 1
			# Select the pierce + 1 nearest by (projection, index): a total order,
			# so equal projections resolve the same on every peer. O(n x k).
			var want := mini(int(r.pierce) + 1, kept)
			for s2 in want:
				var best := s2
				for c in range(s2 + 1, kept):
					if _beam_keys[c] < _beam_keys[best] \
							or (_beam_keys[c] == _beam_keys[best] and _beam_hits[c] < _beam_hits[best]):
						best = c
				if best != s2:
					var tj := _beam_hits[s2]; _beam_hits[s2] = _beam_hits[best]; _beam_hits[best] = tj
					var tk := _beam_keys[s2]; _beam_keys[s2] = _beam_keys[best]; _beam_keys[best] = tk
				_hit(ei, r, _beam_hits[s2])
		Module.VectorKind.CONE:
			# A broadcast query filtered by ANGLE around the owner's facing.
			var cdir: Vector2 = player_facing[owner]
			_fx.append([FxKind.WEDGE, at, cdir, r.radius, FX_LIFE, Color(2.0, 1.6, 0.8)])
			if caches.cache_count > 0 and r.damage > 0.0:
				var cr := r.radius + ArenaCaches.CACHE_RADIUS
				var cr_sq := cr * cr
				for ci in mini(caches.cache_count, ArenaCaches.MAX_CACHES):
					if caches.cache_alive[ci] == 0:
						continue
					var to_c := caches.cache_pos[ci] - at
					if to_c.length_squared() <= cr_sq and (to_c.length_squared() < 0.01 or to_c.normalized().dot(cdir) >= COS_CONE_HALF_ANGLE):
						_damage_caches(caches.cache_pos[ci], 0.0, r.damage)
			var cn := grid.query_radius_into(at, r.radius, _buf, Grid.M_ENEMY)
			for k in mini(cn, _buf.size()):
				var cj := Grid.index_of(_buf[k])
				var to_e := enemies.pos[cj] - at
				if to_e.length_squared() < 0.01:
					_hit(ei, r, cj)
					continue
				if to_e.normalized().dot(cdir) >= COS_CONE_HALF_ANGLE:
					_hit(ei, r, cj)
		Module.VectorKind.PULSE:
			_fx.append([FxKind.PULSE, at, Vector2.RIGHT, r.radius, FX_LIFE * 1.6, Color(0.9, 1.4, 2.2)])
			_damage_caches(at, r.radius, r.damage)
			var pn := grid.query_radius_into(at, r.radius, _buf, Grid.M_ENEMY)
			for k in mini(pn, _buf.size()):
				var pj := Grid.index_of(_buf[k])
				_hit(ei, r, pj)
				if r.knockback > 0.0:
					var away := enemies.pos[pj] - at
					if away.length_squared() > 0.01:
						apply_knockback(pj, away.normalized() * r.knockback)
		Module.VectorKind.MINE:
			# A projectile with no velocity and a proximity fuse, so mines cost
			# no new population and inherit terrain collision for free.
			var mines: int = maxi(int(r.split_count), 1)
			var back: Vector2 = player_facing[owner]
			var centre := at - back * MINE_DROP
			for sm in mines:
				var mat := centre
				if mines > 1:
					# The ring is rotated so one vertex lies on the facing axis
					# (nearest the owner), by complex multiply — no new
					# transcendental enters the tick.
					var v := DetMath.rotate(Vector2(MINE_SPREAD, 0.0), TAU * float(sm) / float(mines))
					mat = centre + Vector2(v.x * back.x - v.y * back.y, v.x * back.y + v.y * back.x)
				# Behind the owner may be rock — the owner's position is
				# walkable, a step behind it need not be — so every mine, single
				# or ring, goes through nearest_open.
				mat = terrain.nearest_open(mat)
				var mi := projectiles.spawn(mat, Vector2.ZERO, 1.0,
					PROJECTILE_RADIUS, 0)
				if mi < 0:
					break
				_proj_owner[mi] = ei
				_proj_pierce[mi] = 0
				_proj_last[mi] = -1
				_proj_dist_left[mi] = 1.0
				_proj_target[mi] = -1
				_proj_target_gen[mi] = -1
				_proj_reacquire[mi] = 0.0
				_mine_left[mi] = MINE_LIFE
				_orbit_left[mi] = 0.0
		Module.VectorKind.ORBIT:
			# Orbiters live exactly one cadence, so refiring REPLACES the ring
			# rather than stacking a second one on top of it.
			var count: int = maxi(int(r.orbit_count), 1)
			for k in count:
				var oi := projectiles.spawn(at, Vector2.ZERO, 1.0,
					PROJECTILE_RADIUS, 0)
				if oi < 0:
					break
				_proj_owner[oi] = ei
				_proj_pierce[oi] = 999
				_proj_last[oi] = -1
				_proj_dist_left[oi] = 1.0
				_proj_target[oi] = -1
				_proj_target_gen[oi] = -1
				_proj_reacquire[oi] = 0.0
				_mine_left[oi] = 0.0
				_orbit_phase[oi] = TAU * float(k) / float(count)
				_orbit_left[oi] = r.cooldown
		Module.VectorKind.CHAIN:
			var t2 := _pick_target(r.radius, r.targeting, at)
			if t2 < 0:
				_damage_caches(at, r.radius, r.damage)
				return
			_hit(ei, r, t2)
			_damage_caches(enemies.pos[t2], 120.0, r.damage)
			_fx.append([FxKind.BOLT, at, enemies.pos[t2] - at, 0.0, FX_LIFE, Color(1.0, 2.2, 1.6)])
			var from := enemies.pos[t2]
			var visited := [t2]
			var hops := 0
			while hops < r.chain_count:
				var n3 := grid.query_radius_into(from, 120.0, _buf, Grid.M_ENEMY)
				var picked := -1
				for k in mini(n3, _buf.size()):
					var j := Grid.index_of(_buf[k])
					# Excluding only the ORIGINAL target let every hop re-select
					# the enemy it had just jumped from — that enemy sits at
					# distance 0 from the query point. chain_count scaled nothing
					# but repeat hits on one target.
					if not (j in visited):
						picked = j
						break
				if picked < 0:
					break
				_hit(ei, r, picked)
				_fx.append([FxKind.BOLT, from, enemies.pos[picked] - from, 0.0, FX_LIFE, Color(1.0, 2.2, 1.6)])
				visited.append(picked)
				from = enemies.pos[picked]
				hops += 1
		_:
			# Fire at the NEAREST enemy, not along the aim: direction-based
			# shots waste themselves on empty ground, and the early weapon
			# should not. The pick uses _pick_target's total order (distance,
			# then index), so every peer agrees on the same target. A homing
			# fused module still binds it and steers in flight (the projectile
			# step re-acquires); an ordinary packet aims once and flies
			# straight. No enemy in range → along the owner's facing.
			# (VIEW_RANGE: the viewport covers ~1113x626 world units at this
			# zoom, so the corner is ~640 away; a wider pick let seekers bind to
			# enemies well off-screen and walked the entire grid.)
			var t3 := _pick_target(VIEW_RANGE, r.targeting, at)
			var dir2: Vector2 = player_facing[owner]
			if t3 >= 0:
				dir2 = (enemies.pos[t3] - at).normalized()
			_fx.append([FxKind.DASH, at, dir2, 26.0, FX_LIFE, Color(1.1, 1.7, 1.4)])
			var shots: int = maxi(int(r.split_count), 1)
			for sp in shots:
				# Centred on the aim: 1 shot is dead on, 3 is -spread/0/+spread.
				var off := (float(sp) - float(shots - 1) * 0.5) * SPLIT_SPREAD
				var pi := projectiles.spawn(at,
					DetMath.rotate(dir2, off) * maxf(r.projectile_speed, 120.0),
					1.0, PROJECTILE_RADIUS, 0)
				if pi < 0:
					break
				_proj_owner[pi] = ei
				_proj_pierce[pi] = r.pierce
				_proj_last[pi] = -1
				_proj_dist_left[pi] = maxf(r.travel, 1.0)
				_proj_target[pi] = t3
				_proj_target_gen[pi] = enemies.generation[t3] if t3 >= 0 else -1
				_proj_reacquire[pi] = 0.0
				# Slots are recycled: without this an ordinary shot landing on a
				# slot that was last a mine would sit still and never fly.
				_mine_left[pi] = 0.0
				_orbit_left[pi] = 0.0

## `from` is where the shot came from. Defaults to the OWNING player, which is
## true for broadcast, chain and beam; packets pass their own position, because a
## packet that flew round behind something did not hit it from the front.
func _hit(ei: int, r: ResolvedExploit, target: int,
		from: Vector2 = Vector2.INF) -> void:
	if target < 0 or target >= enemies.count:
		return
	if _boss_shielded(target):
		return
	if from == Vector2.INF:
		from = player_pos[maxi(_owner_slot(ei), 0)]
	var dmg := r.damage * _facing_scale(target, from)
	var owner_slot := _owner_slot(ei)
	if owner_slot >= 0 and _program[owner_slot] == "ghost":
		var thresh := _eff_clock_speed(owner_slot) * 0.65
		if player_vel[owner_slot].length_squared() >= thresh * thresh:
			dmg *= 1.20
	if dmg > 0.0 and enemies.corruption[target] > 0.0:
		dmg *= CORRUPT_DMG_BONUS
	if dmg > 0.0 and owner_slot >= 0:
		var crit_chance := float(_sheet[owner_slot].get(&"crit_chance", 0.08))
		if _rng.randf() < crit_chance:
			dmg *= float(_sheet[owner_slot].get(&"crit_mult", 1.75))
			if _numbers_pref:
				feel.add_number(enemies.pos[target], "%d!" % roundi(dmg), Color(2.0, 1.7, 0.35))
			feel.emit("crit_hit")
	if ei >= 0 and ei < _exploit_dmg.size() and dmg > 0.0:
		_exploit_dmg[ei] += dmg
	queue.append(HitQueue.Kind.DAMAGE, ei, target, enemies.generation[target], dmg)
	if r.corruption > 0.0 and r.has_tag(&"corruption"):
		queue.append(HitQueue.Kind.CORRUPTION, ei, target, enemies.generation[target], r.corruption)
	if r.slow_amount > 0.0 and r.slow_duration > 0.0 and r.has_tag(&"slow"):
		apply_slow(target, clampf(1.0 - r.slow_amount, 0.1, 1.0), r.slow_duration)

## How much of a hit lands, given where it came from.
##
## packet_filter is the first enemy whose POSITION relative to you matters more
## than your damage: flanking it is a manoeuvre rather than a stat check. Facing
## is its movement direction, so it turns as it repositions.
##
## Here, where the source is known — not in the drain, which would have to read
## facing for every enemy on every hit whether or not one of these is alive.
## A mine going off is a broadcast at its own position, which is why MINE needed
## no new hit path — only a fuse.
## A detonation is a broadcast at the projectile's own position. Mines have
## always been this; blast_radius lets a flying packet do it too, which is why
## `radius` is a PARAMETER rather than read from the exploit — a MINE detonates
## in r.radius and a packet in r.blast_radius.
func _detonate(i: int, radius: float) -> void:
	var ei := _proj_owner[i]
	var r := _resolved(ei)
	if r != null and radius > 0.0:
		feel.add_trauma(0.15)
		_fx.append([FxKind.BLAST, projectiles.pos[i], Vector2.RIGHT, radius, FX_LIFE * 1.5, Color(2.2, 1.2, 0.5)])
		_damage_caches(projectiles.pos[i], radius, r.damage)
		var n := grid.query_radius_into(projectiles.pos[i], radius, _buf,
			Grid.M_ENEMY)
		for k in mini(n, _buf.size()):
			_hit(ei, r, Grid.index_of(_buf[k]), projectiles.pos[i])
	_mine_left[i] = 0.0
	projectiles.state[i] = Population.DEAD

## A projectile that STOPS — out of travel, into a wall, or out of pierce —
## detonates if it carries a blast, and simply dies otherwise.
func _expire_projectile(i: int) -> void:
	var r := _resolved(_proj_owner[i])
	if r != null and r.blast_radius > 0.0:
		_detonate(i, r.blast_radius)
		return
	projectiles.state[i] = Population.DEAD

func apply_knockback(i: int, impulse: Vector2) -> void:
	if i < 0 or i >= _knock.size():
		return
	_knock[i] += impulse

func _facing_scale(i: int, from: Vector2) -> float:
	if i < 0 or i >= enemies.count or enemies.type_index[i] != _packet_filter_index:
		return 1.0
	var facing := enemies.vel[i]
	if facing.length_squared() < 0.01:
		return 1.0
	# The half-plane: everything in front of its shoulders, not a narrow cone.
	# POSITIVE dot means the shot arrived from the direction it is facing — that
	# is its front. The reverse reading armours its back and leaves the shield
	# side open, which plays as the exact opposite mechanic.
	if (from - enemies.pos[i]).normalized().dot(facing.normalized()) > 0.0:
		return FILTER_FRONT_SCALE
	return 1.0

## One linear pass over the enemies in range, with the comparator chosen by the
## exploit. Same scan, same cost — enemies.integrity is already in hand, so
## STRONGEST adds no work the distance sort did not do.
##
## `from` is where the scan SCORES from — the firing slot's position on the
## fire paths, or a homing projectile's own position in flight, since a shot
## behind the swarm would otherwise re-acquire across the arena. Required, so no
## caller silently scans from "the player" when there are four.
func _pick_target(within: float, mode: int, from: Vector2) -> int:
	var n := grid.query_radius_into(from, within, _buf, Grid.M_ENEMY)
	var best := -1
	var score := INF
	for k in mini(n, _buf.size()):
		var j := Grid.index_of(_buf[k])
		var s: float
		match mode:
			Module.Targeting.STRONGEST: s = -enemies.integrity[j]
			Module.Targeting.FARTHEST:  s = -enemies.pos[j].distance_squared_to(from)
			_:                          s = enemies.pos[j].distance_squared_to(from)
		if s < score:
			score = s
			best = j
	return best

func _step6_detect(dt: float) -> void:
	# Projectiles. _proj_last is the hit memory: without it a stateless overlap
	# test re-hits the same enemy every tick it overlaps, so damage would scale
	# INVERSELY with projectile speed and pierce would have no meaning.
	var live_caches := PackedInt32Array()
	var c_n := mini(caches.cache_count, ArenaCaches.MAX_CACHES)
	for ci in c_n:
		if caches.cache_alive[ci] != 0:
			live_caches.append(ci)
	var cache_reach := PROJECTILE_RADIUS + ArenaCaches.CACHE_RADIUS
	var cache_reach_sq := cache_reach * cache_reach
	for i in projectiles.count:
		# Travel expiry marks projectiles dead back in step 2, and mines resolve
		# solely through their proximity fuse + _detonate() in _step2_integrate.
		if projectiles.state[i] != Population.ALIVE or _mine_left[i] > 0.0:
			continue
		if not live_caches.is_empty():
			var ppos := projectiles.pos[i]
			var hit_c := false
			for ci in live_caches:
				if caches.cache_alive[ci] != 0 and ppos.distance_squared_to(caches.cache_pos[ci]) <= cache_reach_sq:
					hit_c = true
					break
			if hit_c:
				var pr_c := _resolved(_proj_owner[i])
				if pr_c != null and pr_c.damage > 0.0:
					_damage_caches(ppos, PROJECTILE_RADIUS, pr_c.damage)
					if _orbit_left[i] <= 0.0:
						_proj_pierce[i] -= 1
						if _proj_pierce[i] < 0:
							_expire_projectile(i)
							continue
		var j := grid.query_first_enemy(projectiles.pos[i],
			PROJECTILE_RADIUS + ENEMY_RADIUS, _proj_last[i])
		if j >= 0:
			var ei := _proj_owner[i]
			var pr := _resolved(ei)
			if pr != null:
				_hit(ei, pr, j, projectiles.pos[i])
			_proj_last[i] = j
			_proj_pierce[i] -= 1
			if _proj_pierce[i] < 0:
				# The same exit as running out of travel: a blast goes off where
				# the shot stopped, whatever stopped it. Note the enemy that
				# consumed the last pierce takes BOTH the contact hit above and
				# the blast — _proj_last gates the contact sweep, not the blast —
				# so a blast build's single-target damage is doubled on impact.
				_expire_projectile(i)

	# Botnet auras.
	var egen := enemies.generation
	var bpos := botnet.pos
	var brat := _botnet_ratio
	var buf_cap := _buf.size()
	for i in botnet.count:
		var n2 := grid.query_radius_into(bpos[i], 70.0, _buf, Grid.M_ENEMY)
		if n2 > 0:
			queue.append_unowned_damage_batch(_buf, mini(n2, buf_cap), egen, brat[i] * dt)

	# Player contact and pickups, for EVERY LIVE slot independently. Enemies are
	# not physics bodies, so contact is a grid query — an Area2D cannot overlap
	# a packed array. A shard goes to the first slot to reach it in slot order:
	# a later slot's query sees it already DEAD and skips it, so nothing is
	# collected twice.
	var p_min_x := INF
	var p_max_x := -INF
	var p_min_y := INF
	var p_max_y := -INF
	var any_live_pick := false
	for s in SessionRules.MAX_PLAYERS:
		if slot_state[s] != SlotState.LIVE:
			continue
		var lp := player_pos[s]
		if player_iframe[s] <= 0.0:
			var hit_e := grid.query_first_enemy(lp, PLAYER_RADIUS + ENEMY_RADIUS, -1)
			if hit_e >= 0 and not (sandbox_mode and _sandbox != null
					and _sandbox.is_dummy(enemies.generation[hit_e])):
				var t = enemy_types[enemies.type_index[hit_e]]
				_damage_player(s, t.contact_damage * SessionRules.security_dmg_mult(security_level),
					enemies.pos[hit_e])
		var pr := pickup_radius[s]
		if lp.x - pr < p_min_x: p_min_x = lp.x - pr
		if lp.x + pr > p_max_x: p_max_x = lp.x + pr
		if lp.y - pr < p_min_y: p_min_y = lp.y - pr
		if lp.y + pr > p_max_y: p_max_y = lp.y + pr
		any_live_pick = true
	if any_live_pick and shards.count > 0:
		var spos_arr := shards.pos
		var sstate_arr := shards.state
		var scount := shards.count
		var cand_n := 0
		var cap := _buf.size()
		for sj in scount:
			var spos := spos_arr[sj]
			if spos.x < p_min_x or spos.x > p_max_x or spos.y < p_min_y or spos.y > p_max_y:
				continue
			if sstate_arr[sj] != Population.ALIVE:
				continue
			if cand_n < cap:
				_buf[cand_n] = sj
				cand_n += 1
		if cand_n > 0:
			for s in SessionRules.MAX_PLAYERS:
				if slot_state[s] != SlotState.LIVE:
					continue
				var lp := player_pos[s]
				var pr2 := pickup_radius[s] * pickup_radius[s]
				for k in cand_n:
					var sj := _buf[k]
					if shards.state[sj] != Population.ALIVE:
						continue
					if spos_arr[sj].distance_squared_to(lp) <= pr2:
						shards.state[sj] = Population.DEAD
						_gain_xp(maxi(1, roundi(shards.integrity[sj])), s)

## `from` is where the hit came from, for the local player's direction arc:
## presentation only, and INF when a source has no place.
func _damage_player(slot: int, amount: float, from: Vector2 = Vector2.INF) -> void:
	if slot == local_slot and from != Vector2.INF:
		var toward := from - player_pos[slot]
		if toward.length_squared() > 0.01:
			_hit_arcs.append([toward.normalized(), HIT_ARC_LIFE])
			if _hit_arcs.size() > MAX_HIT_ARCS:
				_hit_arcs.remove_at(0)
	# Triggers BEFORE the subtraction, so an on_damage_taken ward is up for the
	# hit that summoned it rather than the next one. ON_DAMAGE_TAKEN fires per
	# damage instance this player actually takes — not from a loop over
	# terminally-marked entities, which would fire it once per run, at game over
	# — and only from the HURT slot's own build.
	#
	# No recursion: the path is _try_event_fire -> _emit_vector -> _hit ->
	# queue.append, and nothing re-enters here.
	for ei in _slot_exploits(slot):
		var r: ResolvedExploit = resolved[ei]
		if not r.inert and r.trigger_kind == Module.TriggerKind.ON_DAMAGE_TAKEN:
			_try_event_fire(ei, r)
	if _program[slot] == "bulwark" and player_shield[slot] > 0.0:
		var reflect_dmg := 18.0 * float(subnet)
		var origin := player_pos[slot]
		var r2 := 140.0 * 140.0
		var gid := _gid(slot, 0)
		for e in enemies.count:
			if enemies.state[e] != Population.ALIVE:
				continue
			if _arriving[e] > 0.0 or _submerged[e] != 0 or _boss_shielded(e):
				continue
			if enemies.pos[e].distance_squared_to(origin) <= r2:
				queue.append(HitQueue.Kind.DAMAGE, gid, e, enemies.generation[e], reflect_dmg)
	# The shield is in the way, so it pays first and unmitigated: armour reducing
	# a hit the shield was going to eat entirely would make the two multiply.
	if player_shield[slot] > 0.0:
		var eaten := minf(player_shield[slot], amount)
		player_shield[slot] -= eaten
		amount -= eaten
		if amount <= 0.0:
			player_iframe[slot] = IFRAMES
			emit_signal("stats_changed")
			return
	player_health[slot] -= _mitigated(slot, amount)
	var cap := _eff_integrity(slot)
	# Proportional, and the RATIO is clamped: a pulse or a hazard tick can
	# exceed full integrity, and an unclamped ratio would put trauma past 1.0
	# where MAX_OFFSET stops being a maximum. Feel is local presentation, so it
	# reacts to the LOCAL slot's hurt.
	if slot == local_slot:
		feel.add_trauma(0.25 + 0.5 * clampf(amount / maxf(cap, 1.0), 0.0, 1.0))
		feel.emit("hurt")
		_vignette = _flash_pref
	player_iframe[slot] = IFRAMES
	if _low_armed[slot] != 0 and player_health[slot] < cap * LOW_INTEGRITY_FRACTION:
		_low_armed[slot] = 0
		if slot == local_slot:
			feel.emit("low_integrity")
		_fire_trigger_for(slot, Module.TriggerKind.ON_LOW_INTEGRITY)
	elif player_health[slot] >= cap * LOW_INTEGRITY_FRACTION:
		_low_armed[slot] = 1
	if player_health[slot] <= 0.0 and slot_state[slot] == SlotState.LIVE and not won:
		_die(slot)
	emit_signal("stats_changed")

## Fire every exploit on ONE slot's build whose trigger matches.
func _fire_trigger_for(slot: int, kind: int) -> void:
	if not _is_live(slot):
		return
	for ei in _slot_exploits(slot):
		var r: ResolvedExploit = resolved[ei]
		if not r.inert and r.trigger_kind == kind:
			_try_event_fire(ei, r)

## Heal a LIVE slot and re-arm ON_LOW_INTEGRITY once back above the threshold.
func _heal_player(slot: int, amount: float) -> void:
	if not _is_live(slot) or amount <= 0.0:
		return
	var cap := _eff_integrity(slot)
	player_health[slot] = minf(cap, player_health[slot] + amount)
	if player_health[slot] >= cap * LOW_INTEGRITY_FRACTION:
		_low_armed[slot] = 1

## Extracted so the zone pass can reach it: a hazard kills exactly the way a
## swarm does, and two copies of the banking rules would drift. Per SLOT: the
## slot goes DEAD and banks; the run only ends when no slot is LIVE.
func _die(slot: int) -> void:
	player_health[slot] = 0.0
	slot_state[slot] = SlotState.DEAD
	if _magnet_slot == slot:
		_magnet_slot = -1
		_magnet_timer = 0.0
	# A dead slot cannot hold a round open: its offers resolve to their first
	# option at once.
	_resolve_offer_on_slot_exit(slot)
	if slot == local_slot:
		# Both of these only animate because _present() runs above the tick guard.
		feel.add_trauma(0.7)
		feel.emit("death")
	# The freeze is SIMULATION, not presentation: every peer's world holds for
	# the same ticks on the same death, or the hashes part company right here.
	_hitstop()
	# Salvage is lost, but kills and flips still count toward unlocks —
	# otherwise a losing run gives nothing and the meta has no reason to exist
	# after a death, which is exactly what it is for. The watermark moves on
	# every peer; only the owning process writes its save.
	_bank_slot(slot, false)
	alive = _any_live()
	if not alive:
		_terminal(NetworkSession.Outcome.LOSS)

## The STRONGER slow wins, never the most recent. Letting the latest write win
## means walking out of a heavy slow into a light one cancels the heavy one, so
## the weakest source in the game would become a cleanse.
## Population.spawn recycles slots, so a fresh enemy can land on an index whose
## previous occupant was slowed. A stale slow is a live bug, not a cosmetic one:
## it makes a newly spawned enemy crawl for no reason the player can see.
func _clear_ai(i: int) -> void:
	_chase_jostling[i] = 0
	_flank_arcing[i] = 0
	_knock[i] = Vector2.ZERO
	_split_gen[i] = 0
	_rewarded[i] = 0
	_ai_phase[i] = 0
	_ai_timer[i] = 0.0
	_ai_aim[i] = Vector2.ZERO
	_submerged[i] = 0

## Everything a freshly spawned enemy slot needs, in one place, so that adding a
## per-enemy array later cannot leave one spawn site behind — which is exactly
## how a stale-slot bug gets in.
## Move every run.gd-side per-enemy array from the tail slot into slot `i`.
##
## `Population.despawn` swap-removes the tail into `i` for ITS OWN arrays only,
## so everything parallel to them has to follow by hand. This used to be an
## inline block at the one despawn site that knew about it; it is a function
## because there are TWO such sites — `_step9_recycle` and `_step2d_collapse`,
## whose `is_void` predicate is conditional and therefore not tail-only — and a
## second copy would have drifted the moment either changed.
##
## `_submerged` and the three `_ai_*` arrays were absent from the original block
## entirely. An ambusher hid the bug by rewriting `_submerged` every tick from
## `_ambush`; the AI arrays did not, so a compacted enemy inherited a stranger's
## dash phase. `_order` is deliberately NOT here — `_depth_sort` refills it
## wholesale every tick.
func _relocate_enemy(i: int, last: int) -> void:
	_chase_jostling[i] = _chase_jostling[last]
	_flank_arcing[i] = _flank_arcing[last]
	_worm_id[i] = _worm_id[last]
	_worm_seg[i] = _worm_seg[last]
	_spawn_hp[i] = _spawn_hp[last]
	_slow_left[i] = _slow_left[last]
	_slow_factor[i] = _slow_factor[last]
	_knock[i] = _knock[last]
	_split_gen[i] = _split_gen[last]
	_rewarded[i] = _rewarded[last]
	_hit_flash[i] = _hit_flash[last]
	_arriving[i] = _arriving[last]
	_submerged[i] = _submerged[last]
	_ai_phase[i] = _ai_phase[last]
	_ai_timer[i] = _ai_timer[last]
	_ai_aim[i] = _ai_aim[last]
	_enemy_target[i] = _enemy_target[last]

func _spawn_enemy_state(i: int, hp: float,
		behaviour: int = EnemyTable.Behaviour.CHASE) -> void:
	_worm_id[i] = 0
	_worm_seg[i] = 0
	_enemy_target[i] = -1
	_clear_slow(i)
	_clear_ai(i)
	_spawn_hp[i] = hp
	_hit_flash[i] = 0.0
	_arriving[i] = 0.0
	if behaviour == EnemyTable.Behaviour.AMBUSHER:
		# A fresh ambusher owes a full submerged run before its first surface;
		# a zero timer would have it breaching on the tick it spawned.
		_ai_timer[i] = AMBUSH_UNDER
		_submerged[i] = 1
	elif behaviour == EnemyTable.Behaviour.COURIER:
		_ai_timer[i] = COURIER_FLEE_SECONDS

## Which way this enemy should walk to close on the player.
##
## The straight line for the swarm — a hundred of them shouldering through each
## other around a wall IS what a swarm looks like, and a flood per enemy would
## be the most expensive thing in the tick. Bosses get the flow field, because
## one large object stuck on a corner while the player circles it is not a
## fight, and it is the failure the player actually notices.
##
## Falls back to the straight line whenever the field has no gradient — outside
## its window, or walled in — so this can only ever be as bad as the old
## behaviour.
func _approach_dir(i: int, to_player: Vector2) -> Vector2:
	var straight := to_player.normalized()
	var ti := enemies.type_index[i]
	if ti != _boss_row and not _is_miniboss(ti):
		return straight
	var f: Vector2 = _flow[_target_slot].dir_at(terrain, enemies.pos[i])
	return f if f != Vector2.ZERO else straight

## The desired velocity for one enemy, before separation and avoidance forces.
##
## A match in a loop that already runs, so a CHASE enemy costs one branch. The
## alternative — an object per enemy with a virtual step — would put six hundred
## allocations and six hundred virtual calls in the hot path to express six
## cases.
func _behave(i: int, t, dt: float) -> Vector2:
	var sp: float = t.speed * SessionRules.security_speed_mult(security_level)
	if _slow_left[i] > 0.0:
		sp *= _slow_factor[i]
	# ONE target for the whole decision, scanned inline over the packed LIVE
	# cache and remembered per enemy for the steer and reapproach passes.
	# Nobody LIVE means nothing to chase.
	var nlive := _live_pos.size()
	if nlive == 0:
		_enemy_target[i] = -1
		_target_slot = 0
		return Vector2.ZERO
	var ep := enemies.pos[i]
	var mk := 0
	var md := ep.distance_squared_to(_live_pos[0])
	for k in range(1, nlive):
		var dk := ep.distance_squared_to(_live_pos[k])
		if dk < md:
			md = dk
			mk = k
	_target_slot = _live_of[mk]
	_enemy_target[i] = _target_slot
	var to_player := player_pos[_target_slot] - ep
	if subnet == 3 and _is_boss_type(enemies.type_index[i]):
		return _root_cause_behave(i, sp, to_player, dt)
	match t.behaviour:
		EnemyTable.Behaviour.CHARGER:
			return _charge(i, sp, to_player, dt)
		EnemyTable.Behaviour.FLANKER:
			return _flank(i, sp, to_player)
		EnemyTable.Behaviour.SUPPORT:
			return _support(i, sp, to_player, dt)
		EnemyTable.Behaviour.AMBUSHER:
			return _ambush(i, sp, to_player, dt)
		EnemyTable.Behaviour.RANGED:
			return _ranged(i, sp, to_player, dt)
		EnemyTable.Behaviour.COURIER:
			return _courier(i, sp, to_player, dt)
		_:
			return _approach_dir(i, to_player) * sp
	return _approach_dir(i, to_player) * sp

func _courier(i: int, sp: float, to_player: Vector2, dt: float) -> Vector2:
	_ai_timer[i] -= dt
	if _ai_timer[i] <= 0.0:
		enemies.state[i] = Population.DEAD
		return Vector2.ZERO
	var away := -to_player
	if away.length_squared() < 0.0001:
		away = Vector2.RIGHT
	else:
		away = away.normalized()
	return away * sp

## Approach, telegraph, commit, overshoot.
##
## The direction is locked at the MOMENT the dash begins and never revisited.
## That is the whole design: a dash that keeps tracking you during the dash
## cannot be dodged and reads as the game cheating, while one that commits is a
## timing puzzle with a fair answer — sidestep late. The overshoot is the
## reward for reading it.
func _charge(i: int, sp: float, to_player: Vector2, dt: float, lock_warning: bool = false) -> Vector2:
	_ai_timer[i] -= dt
	match _ai_phase[i]:
		CH_APPROACH:
			if to_player.length() <= CHARGE_RANGE:
				_ai_phase[i] = CH_WINDUP
				_ai_timer[i] = CHARGE_WINDUP
				if lock_warning: _ai_aim[i] = to_player.normalized()
				return Vector2.ZERO
			return _approach_dir(i, to_player) * sp
		CH_WINDUP:
			if _ai_timer[i] <= 0.0:
				_ai_phase[i] = CH_DASH
				feel.emit_voice(Feel.VOICE_CHARGER)
				_ai_timer[i] = CHARGE_DASH
				if not lock_warning: _ai_aim[i] = to_player.normalized()
				return _ai_aim[i] * sp * CHARGE_SPEED
			# Still. A telegraph the player cannot see is not a telegraph.
			return Vector2.ZERO
		CH_DASH:
			if _ai_timer[i] <= 0.0:
				_ai_phase[i] = CH_RECOVER
				_ai_timer[i] = CHARGE_RECOVER
				return _ai_aim[i] * sp * 0.5
			return _ai_aim[i] * sp * CHARGE_SPEED
		_:
			if _ai_timer[i] <= 0.0:
				_ai_phase[i] = CH_APPROACH
			return to_player.normalized() * sp * 0.5

## kernel_panic's pulse: everything with LINE OF SIGHT to it takes the hit, so
## standing behind a wall is the only answer. This is the payoff for terrain
## existing, and it is why the line-of-sight walk had to be built.
func _pulse(i: int, dt: float) -> void:
	_ai_aim[i].x -= dt
	if _ai_aim[i].x > 0.0:
		return
	_ai_aim[i].x = PULSE_PERIOD
	_fx.append([FxKind.PULSE, enemies.pos[i], Vector2.RIGHT, 700.0, FX_LIFE * 8.0, Color(2.2, 0.5, 0.4)])
	# Everything with line of sight takes the hit — every LIVE slot is checked
	# on its own, so cover is per player.
	for s in SessionRules.MAX_PLAYERS:
		if slot_state[s] == SlotState.LIVE \
				and terrain.has_line_of_sight(enemies.pos[i], player_pos[s]):
			_damage_player(s, PULSE_DAMAGE * SessionRules.security_dmg_mult(security_level),
				enemies.pos[i])

## Holds its distance and shoots, leading the player.
func _ranged(i: int, sp: float, to_player: Vector2, dt: float) -> Vector2:
	if enemy_types[enemies.type_index[i]].id == &"kernel_panic":
		_pulse(i, dt)
	_ai_timer[i] -= dt
	if _ai_timer[i] <= 0.0:
		_ai_timer[i] = RANGED_COOLDOWN
		_fire_hostile(enemies.pos[i])
	var d := to_player.length()
	if d < 0.001:
		return Vector2.ZERO
	var toward := to_player / d
	if d > RANGED_STANDOFF + 60.0:
		return _approach_dir(i, to_player) * sp
	if d < RANGED_STANDOFF - 60.0:
		return -toward * sp
	return Vector2.ZERO

func _fire_hostile(from: Vector2, direction: Vector2 = Vector2.ZERO) -> void:
	# Lead the TARGET player, so standing still is punished and moving is rewarded.
	var lead := player_pos[_target_slot] + player_vel[_target_slot] * 0.35
	var dir := (lead - from).normalized() if direction == Vector2.ZERO else direction
	var h := hostiles.spawn(from, dir * HOSTILE_SPEED, 1.0, HOSTILE_RADIUS, 0)
	if h >= 0:
		_hostile_life[h] = 4.0
		feel.emit_voice(Feel.VOICE_RANGED)

## Hostile shots: move, expire, die on terrain, and hit exactly one thing.
func _step6b_hostiles(dt: float) -> void:
	var i := 0
	while i < hostiles.count:
		hostiles.pos[i] += hostiles.vel[i] * dt
		_hostile_life[i] -= dt
		var gone := _hostile_life[i] <= 0.0 or terrain.is_solid(hostiles.pos[i])
		# A shot hits exactly one thing: the first LIVE slot it touches, in slot
		# order.
		if not gone:
			for s in SessionRules.MAX_PLAYERS:
				if slot_state[s] != SlotState.LIVE:
					continue
				if hostiles.pos[i].distance_to(player_pos[s]) \
						< HOSTILE_RADIUS + PLAYER_RADIUS:
					# From a point back along the shot: it is on the player now.
					_damage_player(s, HOSTILE_DAMAGE * SessionRules.security_dmg_mult(security_level),
						player_pos[s] - hostiles.vel[i])
					gone = true
					break
		if gone:
			_hostile_life[i] = _hostile_life[hostiles.count - 1]
			hostiles.despawn(i)
			continue        # despawn swaps the last element in; do NOT advance
		i += 1

## Hangs back and heals the swarm, which makes it a priority target you have to
## dig for — a target-selection decision the game does not otherwise have.
##
## Healing rather than shielding, deliberately. A damage-reduction shield has to
## be read inside HitQueue.drain_pass for EVERY enemy on every hit, whether or
## not a support is alive; healing is a bounded write from the support's own
## step and touches nothing else. Both produce the same decision for the player
## and only one of them taxes the drain.
func _support(i: int, sp: float, to_player: Vector2, dt: float) -> Vector2:
	var n := grid.query_radius_into(enemies.pos[i], SUPPORT_RADIUS, _buf,
		Grid.M_ENEMY)
	for k in mini(n, _buf.size()):
		var j := Grid.index_of(_buf[k])
		if j == i or enemies.state[j] != Population.ALIVE:
			continue
		# The cap is the HP its type and subnet gave it at spawn, so a healer can
		# restore an enemy but never inflate one.
		var before := enemies.integrity[j]
		enemies.integrity[j] = minf(_spawn_hp[j],
			enemies.integrity[j] + SUPPORT_HEAL * dt)
		if enemies.integrity[j] > before: feel.emit_voice(Feel.VOICE_SUPPORT)
		# Remembered for the draw: a heal nobody can see is a fight the player
		# is losing for reasons they cannot name. Last one wins — the link is a
		# tell that healing IS happening and where, not an audit of every
		# recipient.
		_ai_aim[i] = enemies.pos[j]
	var d := to_player.length()
	if d < 0.001:
		return Vector2.ZERO
	var toward := to_player / d
	if d > SUPPORT_STANDOFF + 40.0:
		return _approach_dir(i, to_player) * sp
	if d < SUPPORT_STANDOFF - 40.0:
		return -toward * sp
	return Vector2.ZERO

## Drops out of the field, travels unseen, surfaces on you.
##
## The SURFACING tell is not decoration. An enemy that appears on top of you
## with no warning is the thing players correctly call cheap; the tell is what
## makes it a punishment for tunnel vision rather than an ambush nobody could
## have avoided.
func _ambush(i: int, sp: float, to_player: Vector2, dt: float) -> Vector2:
	_ai_timer[i] -= dt
	match _ai_phase[i]:
		AM_SUBMERGED:
			_submerged[i] = 1
			if _ai_timer[i] <= 0.0:
				_ai_phase[i] = AM_SURFACING
				_ai_timer[i] = AMBUSH_SURFACING
				return Vector2.ZERO
			return to_player.normalized() * sp * AMBUSH_SPEED
		AM_SURFACING:
			_submerged[i] = 1
			if _ai_timer[i] <= 0.0:
				_ai_phase[i] = AM_ACTIVE
				feel.emit_voice(Feel.VOICE_AMBUSHER)
				_ai_timer[i] = AMBUSH_ACTIVE
				_submerged[i] = 0
			# Still, and visible as a tell, while it comes up.
			return Vector2.ZERO
		_:
			_submerged[i] = 0
			if _ai_timer[i] <= 0.0:
				if enemy_types[enemies.type_index[i]].id == &"null_ptr":
					_leave_afterimage(enemies.pos[i])
				_ai_phase[i] = AM_SUBMERGED
				_ai_timer[i] = AMBUSH_UNDER
				_submerged[i] = 1
			return to_player.normalized() * sp

## Steer at where the player is GOING, plus a tangential bias so it arcs around
## rather than converging head-on.
##
## This is what makes terrain bite: a flanker closes the lane you were kiting
## toward, and a wall behind you turns that into a real mistake. Against a
## stationary player the lead term vanishes and it degenerates to a chase, which
## is correct — there is no escape to cut off.
func _flank(i: int, sp: float, to_player: Vector2) -> Vector2:
	var pv := player_vel[_target_slot]
	var lead := to_player + pv * FLANK_LEAD
	if lead.length_squared() < 0.0001:
		return to_player.normalized() * sp
	var dir := lead.normalized()
	# Tangential component scaled by how fast the player is ACTUALLY moving:
	# circling a stationary target is just a worse chase.
	var speed_frac := clampf(pv.length() / 220.0, 0.0, 1.0)
	var arcing := speed_frac > FLANK_COMMIT_BIAS
	if arcing and _flank_arcing[i] == 0: feel.emit_voice(Feel.VOICE_FLANKER)
	_flank_arcing[i] = 1 if arcing else 0
	var tangent := Vector2(-dir.y, dir.x)
	# Arc the way the player is GOING. Either perpendicular is a valid tangent
	# and the wrong one swings out behind them — which is a chase with extra
	# steps, and at this magnitude it could even cancel the lead entirely.
	if tangent.dot(pv) < 0.0:
		tangent = -tangent
	return (dir + tangent * FLANK_TANGENT * speed_frac).normalized() * sp

func _clear_slow(i: int) -> void:
	_slow_left[i] = 0.0
	_slow_factor[i] = 1.0

func apply_slow(i: int, factor: float, seconds: float) -> void:
	if _slow_left[i] <= 0.0 or factor < _slow_factor[i]:
		_slow_factor[i] = factor
	_slow_left[i] = maxf(_slow_left[i], seconds)

## Zone effects, one array index per entity per tick.
func _step2b_zones(dt: float) -> void:
	_zone_slow_player.fill(0)
	terrain.step_temp_zones(dt)
	# Every LIVE slot stands in its own zone, independently.
	for s in SessionRules.MAX_PLAYERS:
		if slot_state[s] != SlotState.LIVE:
			continue
		var pz := terrain.zone_at(player_pos[s])
		if pz < 0:
			pz = terrain.temp_zone_at(player_pos[s])
		if pz == Terrain.Kind.HAZARD:
			# Deliberately NOT through the contact-damage path: iframes exist to
			# stop a swarm chewing through you on touch, and a hazard you are
			# standing in is not a contact event. Armour and defence still apply.
			player_health[s] -= _mitigated(s, Terrain.HAZARD_DPS * dt)
			if player_health[s] <= 0.0 and not won:
				_die(s)
		elif pz == Terrain.Kind.SLOW:
			_zone_slow_player[s] = 1
	var zo: Vector2 = terrain.origin
	var zw: int = terrain.w
	var zh: int = terrain.h
	var zone: PackedByteArray = terrain.zone
	var zrect: PackedInt32Array = terrain.zone_rect
	var zinv := 1.0 / Terrain.CELL
	for i in enemies.count:
		if _slow_left[i] > 0.0:
			_slow_left[i] -= dt
		# Out of the grid stops the PLAYER touching it; it does not stop the
		# floor. This pass queues damage and corruption purely by index, and
		# corruption is the flip channel — so without this an arriving ICE could
		# flip mid-entrance, invisible, and the flip guard, the boss spawn and
		# the win condition all key off EnemyTable.ICE.
		if _arriving[i] > 0.0 or _submerged[i] != 0 or (not _sentinel_exposed and enemies.type_index[i] == _boss_row):
			continue
		# The baked zone grid, indexed INLINE: six hundred calls into
		# terrain.zone_at a tick were most of this step's cost, and the lookup
		# is a floor, a bounds check and one byte read.
		var ep := enemies.pos[i]
		var zx := int(floor((ep.x - zo.x) * zinv))
		var zy := int(floor((ep.y - zo.y) * zinv))
		if zx < 0 or zy < 0 or zx >= zw or zy >= zh:
			continue
		match int(zone[zy * zw + zx]) - 1:
			Terrain.Kind.HAZARD:
				queue.append(HitQueue.Kind.DAMAGE, -1, i, enemies.generation[i],
					Terrain.HAZARD_DPS * dt)
			Terrain.Kind.SLOW:
				apply_slow(i, Terrain.SLOW_FACTOR, 0.5)
			Terrain.Kind.CORRUPTION:
				# A dormant zone (its flip budget spent) corrupts nothing until
				# it has recharged. The budget gates the CORRUPTION, not an
				# adjudication already made: a group crossing the threshold on
				# the same tick all flip, and the zone goes dormant after.
				var zr := zrect[zy * zw + zx]
				if zr >= 0 and zr < _zone_recharge.size() and _zone_recharge[zr] > 0.0:
					continue
				queue.append(HitQueue.Kind.CORRUPTION, -1, i,
					enemies.generation[i], Terrain.CORRUPTION_PER_SEC * dt)

func _steps78_drain() -> void:
	for pass_i in CASCADE_PASSES:
		if queue.count == 0 and queue.hit_count == 0:
			break
		# Shield admission also covers direct/index-based queued effects.
		if not _sentinel_exposed:
			var keep := 0
			for q in queue.count:
				if queue.target[q] >= 0 and queue.target[q] < enemies.count and _boss_shielded(queue.target[q]): continue
				queue.kind[keep] = queue.kind[q]
				queue.source_exploit[keep] = queue.source_exploit[q]
				queue.target[keep] = queue.target[q]
				queue.target_generation[keep] = queue.target_generation[q]
				queue.amount[keep] = queue.amount[q]
				keep += 1
			queue.count = keep
		var track_worm := subnet == 2 and _worm_regens_left > 0
		var worm_before: Dictionary
		if track_worm:
			worm_before = {}
			for i in enemies.count:
				if _is_boss_type(enemies.type_index[i]): worm_before[i] = enemies.integrity[i]
		var resolved_n := queue.drain_pass(enemies, thresholds, _spawn_hp,
			_execute_by_exploit, _execute_immune_type)
		if track_worm:
			for i in worm_before:
				if enemies.integrity[i] < worm_before[i]: _worm_boss_hit_this_interval = true

		# Flash every target hit in THIS pass. Deduplicate hit SFX by weight
		# class per pass (Sfx rate-limits per id anyway) and skip owner/damage
		# lookups for unowned (-1) botnet/zone hits.
		var hit_n := queue.hit_count
		if hit_n > 0:
			var hit_t := queue.hit_target
			var hit_ex := queue.hit_exploit
			var ecnt := enemies.count
			var etypes := enemies.type_index
			var epos_h := enemies.pos
			var evel_h := enemies.vel
			var hit_sound_mask := 0
			var hit_mask := 0
			var show_nums := _numbers_pref
			for k in hit_n:
				var ht := hit_t[k]
				if ht < 0 or ht >= ecnt:
					continue
				var he := hit_ex[k]
				var hs := _owner_slot(he) if he >= 0 else -1
				if hs >= 0:
					hit_mask |= 1 << hs
				var ti_h := etypes[ht]
				if _hit_flash[ht] < 0.5:
					var incoming := epos_h[ht] - player_pos[hs] if hs >= 0 else -evel_h[ht]
					feel.add_impact(epos_h[ht], incoming, _enemy_color[ti_h])
				_hit_flash[ht] = 1.0
				hit_sound_mask |= 1 << _hit_weight[ti_h]
				if show_nums and he >= 0:
					var hr := _resolved(he)
					var dmg: float = hr.damage if hr != null else 0.0
					if dmg >= 1.0:
						feel.add_number(epos_h[ht], "%d" % int(dmg),
							Color(1.0, 1.9, 1.4))
			for w in 3:
				if (hit_sound_mask & (1 << w)) != 0:
					feel.emit(HIT_SOUNDS[w])
			if hit_mask != 0:
				for s in SessionRules.MAX_PLAYERS:
					if (hit_mask & (1 << s)) != 0:
						_fire_trigger_for(s, Module.TriggerKind.ON_HIT)

		# Break only when nothing resolved AND nothing new is queued. Breaking on
		# resolved_n alone discarded the events ON_HIT had just appended one line
		# above, so ON_HIT contributed nothing in any tick whose pass killed
		# nothing — the ordinary case the trigger exists for.
		if resolved_n == 0 and queue.count == 0:
			break

		# Consume each verdict as it is dispatched (sparse resolved_ids in
		# ascending index order, avoiding an O(enemies.count) scan per pass).
		if resolved_n > 0:
			var rids := queue.resolved_ids
			for rk in resolved_n:
				var i := rids[rk]
				var o := queue.outcome[i]
				if o == HitQueue.Outcome.NONE:
					continue
				queue.outcome[i] = HitQueue.Outcome.NONE
				if o == HitQueue.Outcome.DEAD and enemies.state[i] == Population.DEAD:
					_on_death(i)
				elif o == HitQueue.Outcome.FLIPPED and enemies.state[i] == Population.FLIPPED:
					_on_flip(i)

func _on_death(i: int) -> void:
	# Credited to the OWNER of the killing exploit. An unowned kill — a botnet
	# aura, a hazard, the collapse — credits nobody: -1 decodes to no slot.
	var killer_gid := queue.killer_exploit[i]
	var ks := _owner_slot(killer_gid)
	if ks >= 0:
		kills[ks] += 1
	if killer_gid >= 0 and killer_gid < _exploit_kills.size():
		_exploit_kills[killer_gid] += 1
	feel.emit("kill")
	feel.add_impact(enemies.pos[i], enemies.pos[i] - player_pos[ks] if ks >= 0 else -enemies.vel[i],
		enemy_types[enemies.type_index[i]].color, true)
	if _slow_left[i] > 0.0:
		var shatter_dmg: float = SHATTER_HP_FRAC * _spawn_hp[i]
		if shatter_dmg > 0.0:
			var origin := enemies.pos[i]
			var r2 := SHATTER_RADIUS * SHATTER_RADIUS
			var sn := grid.query_radius_into(origin, SHATTER_RADIUS, _buf, Grid.M_ENEMY)
			for k in mini(sn, _buf.size()):
				var e := Grid.index_of(_buf[k])
				if e == i or e < 0 or e >= enemies.count:
					continue
				if enemies.state[e] != Population.ALIVE or queue.adjudication[e] != HitQueue.OPEN:
					continue
				if _arriving[e] > 0.0 or _submerged[e] != 0 or _boss_shielded(e):
					continue
				if enemies.pos[e].distance_squared_to(origin) <= r2:
					queue.append(HitQueue.Kind.DAMAGE, killer_gid, e, enemies.generation[e], shatter_dmg)
					if killer_gid >= 0 and killer_gid < _exploit_dmg.size():
						_exploit_dmg[killer_gid] += shatter_dmg
		_fx.append([FxKind.BLAST, enemies.pos[i], Vector2.RIGHT, SHATTER_RADIUS, FX_LIFE * 1.6, Color(0.4, 1.9, 2.2)])
		feel.emit("shatter")
	if enemies.type_index[i] == _fork_bomb_index \
			and _split_gen[i] < SPLIT_GENERATIONS:
		# Flagged, not spawned: this runs inside the drain, and spawning here
		# pulls entities out from under a pass still adjudicating them.
		_pending_splits.append([enemies.pos[i], _split_gen[i] + 1,
			maxf(_spawn_hp[i] * 0.5, 8.0)])
	if enemies.type_index[i] == _courier_index and _rewarded[i] == 0:
		_rewarded[i] = 1
		if not sandbox_mode:
			caches.spawn_chest(enemies.pos[i], subnet)
		salvage += 150 * subnet
		_fx.append([FxKind.BLAST, enemies.pos[i], Vector2.RIGHT, 100.0, FX_LIFE * 2.0, Color(2.0, 1.65, 0.35)])
		feel.emit("courier_kill")
		emit_signal("theatre_alert", "DATA COURIER INTERCEPTED")
		emit_signal("stats_changed")
	if _is_miniboss(enemies.type_index[i]) and _rewarded[i] == 0:
		# The strongest reward the game has, and deliberately so: it makes
		# engaging a real decision, and hands a struggling build the thing it
		# actually needs, which is more build.
		_rewarded[i] = 1
		salvage += MINIBOSS_SALVAGE
		# A chest and a level both rewrite the board; the Test Bench gets neither.
		if not sandbox_mode:
			caches.spawn_chest(enemies.pos[i], subnet)
			pending_levels += 1
		# Before _offer_cards, which sets `paused` — the release lives above the
		# guard now, so this survives either way, but the ordering keeps the
		# emphasis on the kill rather than on the card screen opening.
		feel.add_trauma(0.45)
		feel.emit("miniboss_kill")
		_hitstop()
		_settle_offers()
	if _is_boss_kill(i) and phase == Phase.FIGHTING and not won:
		# kills is incremented FIRST: banking before it meant the kill that ends
		# a winning run was never persisted, so entering the boss at 399 kills
		# won, displayed 400, and saved 399 — silently missing the beam unlock.
		# The `not won` guard keeps a second dispatch from re-banking the run.
		feel.add_trauma(0.8)
		_boss_sound(2)
		_hitstop()
		salvage += 500 + (RouteTable.BOSS_SALVAGE[route_active] if route_active >= 0 else 0)
		if subnet < SpawnDirector.CAMPAIGN_SUBNETS:
			# CLEARED, not advanced. The advance is the player's move now: walk
			# to the gate. Safe to set inside the drain because it is a flag and
			# a bool — nothing is spawned, freed, or moved.
			phase = Phase.CLEARED
			feel.emit("gate_open")
			terrain.open_gate()
			terrain.build_distance_field()
			collapse_left = _collapse_seconds()
			_bank_progress(true)
		else:
			won = true
			feel.emit("win")
			_bank_progress(true)
			_terminal(NetworkSession.Outcome.WIN)
	_drop_shards(i)
	# ON_KILL fires only the OWNER's build, and lifesteal heals only the owner.
	if ks >= 0:
		_fire_trigger_for(ks, Module.TriggerKind.ON_KILL)
		var killer := _resolved(killer_gid)
		if killer != null and killer.lifesteal > 0.0:
			_heal_player(ks, killer.lifesteal)

## A flipped enemy drops the same shards a killed one does, so a corruption
## build does not starve its own level-ups in proportion to how well it works.
func _on_flip(i: int) -> void:
	# Credited to the flipping exploit's owner; an environmental flip (-1) or an
	# unset sentinel (-2) credits nobody and fires nobody's ON_FLIP.
	var flipper_gid := queue.flipper_exploit[i]
	var fs := _owner_slot(flipper_gid)
	if fs >= 0:
		flips[fs] += 1
		if flipper_gid >= 0 and flipper_gid < _exploit_flips.size():
			_exploit_flips[flipper_gid] += 1
		_fire_trigger_for(fs, Module.TriggerKind.ON_FLIP)
	elif queue.flipper_exploit[i] == -1:
		# An environmental flip charges the corruption zone the enemy stands
		# in; at the budget the zone goes dormant for ZONE_RECHARGE.
		var zr := terrain.zone_rect_at(enemies.pos[i])
		if zr >= 0 and zr < _zone_flips.size():
			_zone_flips[zr] += 1
			if _zone_flips[zr] >= Terrain.ZONE_FLIP_BUDGET:
				_zone_recharge[zr] = Terrain.ZONE_RECHARGE
	feel.emit("flip")
	_drop_shards(i)
	if botnet.count >= mini(_botnet_cap(), MAX_BOTNET):
		return
	var src := _resolved(queue.flipper_exploit[i])
	var corr := 6.0
	if src != null:
		corr = maxf(src.corruption, 1.0)
	var best_ratio := BOTNET_BASE_RATIO
	var best_life := BOTNET_BASE_LIFETIME
	for r in resolved:
		if r != null and not r.inert:
			if r.botnet_damage_ratio > best_ratio:
				best_ratio = r.botnet_damage_ratio
			if r.botnet_lifetime > best_life:
				best_life = r.botnet_lifetime
	var bi := botnet.spawn(enemies.pos[i], Vector2.ZERO, 1.0, ENEMY_RADIUS, 0)
	if bi >= 0:
		_botnet_ratio[bi] = best_ratio * corr
		_botnet_life[bi] = best_life

## The botnet is ONE shared pool, so its cap SUMS over every slot's build — the
## one offensive stat that folds across players rather than per owner.
func _botnet_cap() -> int:
	var cap := BOTNET_BASE_CAP + (4 if route_active == 2 else 0)
	for s in SessionRules.MAX_PLAYERS:
		if slot_state[s] == SlotState.LIVE and _program[s] == "virus":
			cap += 4
	for r in resolved:
		if r != null:
			cap += int(r.botnet_cap)
	return cap

func _drop_shards(i: int) -> void:
	var t = enemy_types[enemies.type_index[i]]
	for s in t.shard_value + (1 if route_active == 0 else 0):
		shards.spawn(enemies.pos[i] + Vector2(_rng.randf_range(-8, 8),
			_rng.randf_range(-8, 8)), Vector2.ZERO, 1.0, 4.0, 0)

## Bring distant stragglers back around the player.
##
## MOVED, not despawned and respawned. The player-visible outcome is what was
## asked for — an enemy that fell behind reappears on the spawn ring with the
## damage you already did to it — but a despawn swap-removes the tail into the
## freed slot and every parallel array has to follow it. Moving the entity keeps
## its slot, so integrity, spawn HP, slow, knockback, AI phase and arrival timer
## all come along for free and there is no relocation to get wrong.
##
## Runs after recycle so it never touches a slot that is about to be freed.
func _step9c_reapproach() -> void:
	# FIGHTING only. Nothing is spawning during the collapse, and teleporting
	# the leftovers around a player walking to the gate would be nonsense.
	if phase != Phase.FIGHTING or sandbox_mode:
		return
	var moved := 0
	for i in enemies.count:
		if moved >= RECYCLE_PER_TICK:
			break
		if enemies.state[i] != Population.ALIVE:
			continue
		# Set-pieces are never moved: a boss that blinks across the arena is a
		# boss the player cannot fight deliberately. Worms are a chain sampled
		# off a head trail, so moving one segment tears the body apart.
		var ti3 := enemies.type_index[i]
		if _is_boss_type(ti3) or _is_miniboss(ti3) or ti3 == _courier_index:
			continue
		if _worm_id[i] != 0 or _arriving[i] > 0.0:
			continue
		# Beyond the recycle radius of EVERY LIVE slot — the nearest one, chosen
		# in _behave this tick, decides — and brought back around that slot. An
		# enemy that was not behaved this tick (driven straight into this step)
		# has no cached choice and is scanned afresh.
		var ns := _enemy_target[i]
		if ns < 0:
			ns = _nearest_live(enemies.pos[i])
		if ns < 0 or player_pos[ns].distance_to(enemies.pos[i]) < RECYCLE_RADIUS:
			continue
		var a5 := _rng.randf() * TAU
		# teleport, not a bare pos write: this is the ONE discontinuous move in
		# the tick, and leaving prev_pos behind draws the straggler streaking the
		# full width of the arena for exactly one frame.
		enemies.teleport(i, _spawn_at(player_pos[ns]
			+ DetMath.unit(a5) * SPAWN_RING))
		enemies.vel[i] = Vector2.ZERO
		enemies.force[i] = Vector2.ZERO
		_knock[i] = Vector2.ZERO
		# A charger mid-commit would otherwise arrive already winding up at a
		# player who never saw it approach.
		_clear_ai(i)
		moved += 1

func _step9_recycle() -> void:
	# A dead head takes its remaining segments with it: a headless chain has no
	# path to follow and would drift as a line of stragglers.
	var orphaned := {}
	for i in enemies.count:
		if enemies.state[i] != Population.ALIVE and _worm_id[i] != 0 and _worm_seg[i] == 0:
			orphaned[_worm_id[i]] = true
	if not orphaned.is_empty():
		for i in enemies.count:
			if orphaned.has(_worm_id[i]):
				enemies.state[i] = Population.DEAD
		for id in orphaned:
			_worm_trail.erase(id)
			_worm_cursor.erase(id)

	var i := 0
	while i < enemies.count:
		# FLIPPED retires the enemy slot too — it became a botnet node. Freeing
		# only DEAD leaves flipped entities in the swarm forever.
		if enemies.state[i] != Population.ALIVE:
			# Population.despawn swap-removes the tail into slot i, so every
			# parallel array must move with it — the same rule the projectile
			# block below states. Six of these were missing: a compacted enemy
			# inherited a stranger's spawn HP (which execute_below reads as its
			# maximum), slow, knockback, split generation and reward flag.
			_relocate_enemy(i, enemies.count - 1)
			enemies.despawn(i)
		else:
			i += 1
	i = 0
	while i < projectiles.count:
		if projectiles.state[i] != Population.ALIVE:
			# Population.despawn swap-removes the tail into slot i, so every
			# parallel array must move with it. Omitting this let a surviving
			# projectile inherit a dead one's owner exploit (wrong damage and
			# wrong lifesteal attribution) and its exhausted pierce.
			var last := projectiles.count - 1
			_proj_owner[i] = _proj_owner[last]
			_proj_pierce[i] = _proj_pierce[last]
			_proj_last[i] = _proj_last[last]
			_proj_dist_left[i] = _proj_dist_left[last]
			_proj_target[i] = _proj_target[last]
			_proj_target_gen[i] = _proj_target_gen[last]
			_proj_reacquire[i] = _proj_reacquire[last]
			# These three were already absent, so a compacted mine lost its fuse
			# and became an inert zero-velocity projectile. Rare with one mine at
			# a time; routine now that split_count lays three.
			_mine_left[i] = _mine_left[last]
			_orbit_left[i] = _orbit_left[last]
			_orbit_phase[i] = _orbit_phase[last]
			projectiles.despawn(i)
		else:
			i += 1
	i = 0
	while i < shards.count:
		if shards.state[i] != Population.ALIVE:
			shards.despawn(i)
		else:
			i += 1
	i = 0
	while i < botnet.count:
		if _botnet_life[i] <= 0.0:
			_botnet_life[i] = _botnet_life[botnet.count - 1]
			_botnet_ratio[i] = _botnet_ratio[botnet.count - 1]
			botnet.despawn(i)
		else:
			i += 1

# ---------------------------------------------------------------- campaign ---

## Enemy integrity for this run: the subnet/elapsed curve times the party
## factor. The party factor reads the IMMUTABLE roster size, so a death or a
## disconnect never makes the remaining players' enemies softer.
func _hp_mult() -> float:
	return SpawnDirector.hp_mult(subnet, director.elapsed) \
		* SpawnDirector.party_hp_mult(_players) * SpawnDirector.HP_ROWS \
		* SessionRules.security_hp_mult(security_level)

func _collapse_seconds() -> float:
	return SessionRules.security_collapse_seconds(security_level)

func _refresh_thresholds() -> void:
	var f := SpawnDirector.threshold_mult(subnet) * (0.75 if route_active == 2 else 1.0)
	for i in enemy_types.size():
		thresholds[i] = enemy_types[i].corruption_threshold * f

## Banking is SIMULATION state: a bank event advances the banked watermark on
## EVERY peer, so the manifests agree, and only the LOCAL slot's delta is then
## persisted — a remote slot's progress is never written into this process's
## save. Two events exist. A subnet clear (or the win) banks EVERY participant:
## each watermark advances everywhere and each process persists its own slot.
## Salvage is shared, so every slot banks the same pool; kills and flips are
## each slot's own.
func _bank_progress(with_salvage: bool) -> void:
	for slot in SessionRules.MAX_PLAYERS:
		if loadouts[slot] == null:
			continue
		_bank_slot(slot, with_salvage)

## Salvage earned since the highest per-slot bank watermark in this run. Paid
## rerolls may spend only this unbanked margin, so persistent save.json is never
## debited on a later clear or loss.
func spendable_salvage() -> int:
	var max_banked := 0
	for s in SessionRules.MAX_PLAYERS:
		if loadouts[s] == null:
			continue
		max_banked = maxi(max_banked, int(_banked[s][&"salvage"]))
	return maxi(0, salvage - max_banked)

## One slot's bank event — its death — seen identically by every peer: the
## slot's watermark advances on all of them, and the process that owns the slot
## persists the delta. Nothing here branches on which peer this is except the
## write to disk.
func _bank_slot(slot: int, with_salvage: bool) -> void:
	var b: Dictionary = _banked[slot]
	if slot == local_slot and not sandbox_mode:
		var ds := maxi(0, salvage - int(b[&"salvage"])) if with_salvage else 0
		var banked_ds := roundi(float(ds) * SessionRules.security_salvage_mult(security_level))
		SaveGame.bank(banked_ds, kills[slot] - int(b[&"kills"]),
			flips[slot] - int(b[&"flips"]))
	if with_salvage:
		b[&"salvage"] = maxi(int(b[&"salvage"]), salvage)
	b[&"kills"] = kills[slot]
	b[&"flips"] = flips[slot]

## Carried forward: the loadout, the level, the XP, and whatever integrity the
## last subnet left. Reset: the clock, the wave table, and every live entity.
## The partial heal rewards the clear without erasing the damage a bad subnet
## did, so chip damage still accumulates across a campaign.
const SUBNET_CLEAR_HEAL := 0.30

## The arena comes apart from the far side inward, and the ground it takes is
## lethal. Runs only while CLEARED, so it costs a fighting subnet nothing.
func _step2d_collapse(dt: float) -> void:
	if phase != Phase.CLEARED:
		return
	collapse_left = maxf(0.0, collapse_left - dt)
	var threshold: int
	if collapse_left > 0.0:
		# Arena phase: the frontier walks in from the far side to the gate.
		var frac := collapse_left / _collapse_seconds()
		threshold = int(float(terrain.max_dist) * frac)
		_corridor_collapse_ticks = 0
	else:
		# Corridor phase: the arena is gone, so the threshold slides past zero
		# into the corridor's negative keys over CORRIDOR_COLLAPSE_TICKS, eating
		# the way out from the mouth so no slot can idle there forever.
		_corridor_collapse_ticks += 1
		var cfrac := clampf(float(_corridor_collapse_ticks)
			/ float(Terrain.CORRIDOR_COLLAPSE_TICKS), 0.0, 1.0)
		threshold = -int(round(float(terrain.corridor_collapse_len + 1) * cfrac))
	terrain.collapse_to(threshold)
	for c in terrain.just_voided:
		if _falling.size() >= MAX_FALLING:
			break
		var cx := c % terrain.w
		var cy := c / terrain.w
		_falling.append([terrain.origin + Vector2(float(cx), float(cy)) * CELL,
			0.0])

	# The route is LOCAL presentation: it lights the way home for this screen.
	var lp := player_pos[local_slot]
	var pc := terrain.cell_index(lp)
	if pc != _route_cell:
		_route_cell = pc
		_route = terrain.route_from(lp)

	# Lethal means lethal: no iframes, no mitigation. Armour does not help when
	# the floor is gone. Every LIVE slot is judged on its own ground — including
	# one still idling in the corridor when the collapse reaches it.
	for s in SessionRules.MAX_PLAYERS:
		if slot_state[s] == SlotState.LIVE and not won \
				and terrain.is_void(player_pos[s]):
			_die(s)
	# Anything still out there goes with it. A voided worm head also retires
	# its remaining body segments and trail so no orphaned chain lingers.
	var orphaned_worms := {}
	for i in range(enemies.count - 1, -1, -1):
		if terrain.is_void(enemies.pos[i]):
			if _worm_id[i] != 0 and _worm_seg[i] == 0:
				orphaned_worms[_worm_id[i]] = true
			# Reverse iteration does NOT make this tail-only: the predicate is
			# conditional, so a middle enemy in the void is despawned and the
			# tail swaps down over it. This site relocated nothing at all, which
			# during CLEARED — when a mini-boss can be mid-arrival — stranded
			# every parallel array.
			_relocate_enemy(i, enemies.count - 1)
			enemies.despawn(i)
	if not orphaned_worms.is_empty():
		for i in range(enemies.count - 1, -1, -1):
			if orphaned_worms.has(_worm_id[i]):
				_relocate_enemy(i, enemies.count - 1)
				enemies.despawn(i)
		for wid in orphaned_worms:
			_worm_trail.erase(wid)
			_worm_cursor.erase(wid)

## Blocks are only live while you are fighting. Not during the collapse: the walk
## to the gate is already the objective, and a second one competing with it makes
## both worse.
##
## The condition is phase ALONE. `paused`, `alive` and `won` do not belong in it
## — _physics_process returns before any step when any of those is set, so this
## function does not run at all then and a card screen simply freezes a live
## block where it stands. Naming them here would read as a despawn-on-pause rule
## that never fires.
func _step2e_blocks(dt: float) -> void:
	# A block pays out offers, which would edit the build under test.
	if sandbox_mode:
		return
	# A live block is HELD by the nearest LIVE slot; a block about to spawn is
	# placed around the next slot in the cycle without advancing the cursor on
	# non-spawning ticks (which would otherwise break 2P/4P parity).
	var anchor := -1
	if blocks.alive:
		anchor = _nearest_live(blocks.pos)
	elif phase == Phase.FIGHTING and blocks.elapsed + dt >= blocks.next_at:
		anchor = _next_live_cycle()
	else:
		var live := _live_slots()
		if live.is_empty():
			return
		anchor = live[0]
	if anchor < 0:
		return
	if blocks.tick(dt, player_pos[anchor], phase == Phase.FIGHTING,
			Callable(terrain, "nearest_open"), _block_rng):
		_block_payout(_nearest_live(blocks.pos))

## What a completed hold pays, in priority order, to the HOLDER — the LIVE slot
## nearest the block when it completed.
func _block_payout(holder: int) -> void:
	if holder < 0:
		return
	var pairs := _fusion_pairs(holder)

	# The offer is SIMULATION state, entered unconditionally. It used to depend on
	# fusion_offered.get_connections() being non-empty, so a headless peer with no
	# UI and a peer with the screen open would diverge on whether the offer even
	# happened. Presentation OBSERVES the pending offer; it does not gate it, and
	# resolution is a deterministic input (auto-resolving on timeout), never a
	# live signal connection.
	if not pairs.is_empty():
		_open_offer(holder, OfferKind.FUSION, pairs)
		return

	var seed_m := _targeted_module(holder)
	if seed_m != null and _card_rng[holder].randf() < TARGETED_ODDS:
		_offer_cards(holder, CardMode.SEEDED, seed_m)
		return

	var roll: float = _card_rng[holder].randf()
	if roll < 0.40:
		salvage += 150 * subnet          # subnet starts at 1
		emit_signal("stats_changed")
	elif roll < 0.70:
		_block_heal(holder)
	else:
		_offer_cards(holder, CardMode.RANK_ONLY)

## The heal branch of a payout: heal the holder when they can use it, otherwise
## the value goes into the SHARED salvage pool so a full-health holder does not
## waste the block for the whole party. Returns true when a heal was applied.
func _block_heal(holder: int) -> bool:
	# player_health is the mutable pool; _eff_integrity() is the CAP it is
	# measured against. There is no `integrity` member.
	var cap := _eff_integrity(holder)
	if _is_live(holder) and player_health[holder] < cap:
		_heal_player(holder, cap * 0.25)
		emit_signal("stats_changed")
		return true
	salvage += 150 * subnet
	emit_signal("stats_changed")
	return false

## The module that would do the most for the build right now: one that completes
## a recipe a row is a single module short of, or failing that one that fills a
## slot keeping a row inert. Both loops filter against offers.banished[slot] and
## _eligible_pool(slot, OfferKind.SEEDED), skipping banished or ineligible
## candidates and continuing to search.
func _targeted_module(slot: int) -> Module:
	var lo: Loadout = loadouts[slot]
	if lo == null:
		return null
	var elig := _eligible_pool(slot, OfferKind.SEEDED)
	var elig_by_id := {}
	for entry in elig:
		var m: Module = entry[0]
		if m != null:
			elig_by_id[m.id] = m
	for ex in lo.exploits:
		var want := RecipeTable.near_miss(ex)
		if want == &"" or not elig_by_id.has(want):
			continue
		var cand: Module = elig_by_id[want]
		if offers.is_banished(slot, _encode_card(cand)):
			continue
		return cand
	# Nothing is one short: fall back to anything that un-inerts a row.
	for ex in lo.exploits:
		if not ex.is_incomplete():
			continue
		var need := Module.Slot.VECTOR if ex.vector == null else Module.Slot.TRIGGER
		for m in _unlocked[slot]:
			if m.slot != need or not elig_by_id.has(m.id):
				continue
			if offers.is_banished(slot, _encode_card(m)):
				continue
			return m
	return null

## All LIVE footprints fit inside the powered pad. No unopened arena exists
## to wander into: the destination is generated only after the vote commits.
func teleporter_gathered() -> int:
	var count := 0
	var radius := Terrain.GATE_RADIUS - PLAYER_RADIUS
	for slot in _live_slots():
		if player_pos[slot].distance_squared_to(terrain.teleporter_pos()) <= radius * radius:
			count += 1
	return count

func _step2c_gate() -> void:
	if phase != Phase.CLEARED or route_pending or transfer_ticks > 0:
		return
	var g := terrain.gate()
	if g == null or not g.open or not _any_live():
		return
	if teleporter_gathered() == _live_slots().size():
		_open_route_vote()

func _make_subnet_terrain(number: int, route: int) -> Terrain:
	var seed_value: int = int(_session.descriptor["seed"]) + _SEED_TERRAIN + (number - 1) * 104729
	var variant: int = RouteTable.LAYOUT[route] if route >= 0 else 0
	var ground := Terrain.new(ARENA_SIZE, 1, seed_value, number, variant)
	ground.generate(seed_value, Vector2.ZERO)
	return ground

func _step_transfer() -> void:
	if transfer_ticks <= 0: return
	if not _any_live() or won or _session.ended:
		transfer_ticks = 0
		return
	if paused:
		return
	transfer_ticks -= 1
	if transfer_ticks == 36:
		route_active = route_selected
		_advance_subnet()
		feel.emit("teleport_arrive")
		emit_signal("stats_changed")

func spawned_total() -> int:
	return _spawned_before + director.spawned

func _advance_subnet() -> void:
	if subnet >= SpawnDirector.CAMPAIGN_SUBNETS: return
	room_claimed = false
	ops_state = 0
	ops_progress = 0.0
	ops_pulse = 0.0
	ops_alarm = 0.0
	blocks.reset()
	_spawned_before += director.spawned
	subnet += 1
	_reset_boss()
	phase = Phase.FIGHTING
	collapse_left = 0.0
	_corridor_collapse_ticks = 0
	_route = PackedInt32Array()
	_route_cell = -1
	terrain.clear_temp_zones()
	_falling.clear()
	# Shards do NOT follow you. Arriving on a fresh subnet standing in the last
	# one's loose XP is both free levels and visually wrong.
	for i in range(shards.count - 1, -1, -1):
		shards.despawn(i)
	for i in range(enemies.count - 1, -1, -1):
		enemies.despawn(i)
	for i in range(projectiles.count - 1, -1, -1):
		projectiles.despawn(i)
	for i in range(hostiles.count - 1, -1, -1):
		hostiles.despawn(i)
	for i in range(botnet.count - 1, -1, -1):
		botnet.despawn(i)
	_pending_splits.clear()
	_worm_trail.clear()
	_worm_cursor.clear()
	# Every LIVE slot is healed by the clear, and any DEAD co-op teammate is
	# rebooted at 50% integrity for the next subnet so an early death does not
	# force 15+ minutes of spectating across subsequent subnets.
	for s in SessionRules.MAX_PLAYERS:
		if slot_state[s] == SlotState.LIVE:
			var cap := _eff_integrity(s)
			_heal_player(s, cap * SUBNET_CLEAR_HEAL)
		elif slot_state[s] == SlotState.DEAD:
			slot_state[s] = SlotState.LIVE
			var cap := _eff_integrity(s)
			player_health[s] = cap * 0.50
			_low_armed[s] = 1
			player_iframe[s] = IFRAMES
			if lockstep != null:
				for pt in range(lockstep.executed, lockstep.executed + lockstep.delay):
					if not lockstep.has_record(s, pt):
						lockstep.prime_slot(s, pt, pt)
	director.reset()
	director.rate_mult = _compute_rate_mult()
	_refresh_thresholds()
	terrain = _make_subnet_terrain(subnet, route_active)
	var error := terrain.validate_spawners(PLAYER_RADIUS)
	if not terrain.generation_error.is_empty(): error = terrain.generation_error
	if not error.is_empty():
		_refuse_generation(error)
		return
	_allocate_zone_state()
	_skill_cd.fill(0.0)
	_skill_active.fill(0.0)
	_skill_dir.fill(Vector2.RIGHT)
	_virus_aura_acc.fill(0.0)
	_flags.fill(0)
	for s in _live_slots():
		player_pos[s] = terrain.spawner_pos(0, s)
		player_prev_pos[s] = player_pos[s]
		player_render_pos[s] = player_pos[s]
		player_vel[s] = Vector2.ZERO
		inputs[s] = Vector2.ZERO
	_populate_caches()
	for field in _flow: field._ready = false
	_refresh_live_cache()
	emit_signal("stats_changed")

# ------------------------------------------------------------ progression ---

## XP to clear ONE level. Level 1 seeds `xp_needed` from the same function, so
## the first level costs what the curve says it costs rather than a literal that
## drifts out of step with it.
##
## 1.8, not the 1.0 this started at: a build now matures across a whole campaign
## rather than inside one five-minute subnet, so the curve has three times the
## wall-clock to spend itself over. It was briefly 2.4, which starved the build
## badly enough that the autopiloted run died in subnet 01 every time.
const XP_SLOWDOWN := 1.8

static func _xp_for(lvl: int) -> int:
	# Early builds keep their existing costs. The late surcharge spreads
	# high-XP party builds across the campaign; see docs/progression-bosses-music.md.
	# Bound arithmetic before multiplication, including malformed caller input.
	var supported := clampi(lvl, 1, 1000000)
	var late := maxi(0, supported - 20)
	return int(round(float(5 + 3 * (supported - 1)) * XP_SLOWDOWN)) + (late * late + 1) / 2

func _gain_xp(n: int, collector: int = -1) -> void:
	# No levels in the Test Bench: a draft would edit the build under test.
	if sandbox_mode:
		feel.emit("pickup")
		return
	var scale: int = XP_SCALE
	if collector >= 0 and collector < _sheet.size():
		scale += roundi((float(_sheet[collector].get(&"xp_gain", 1.0)) - 1.0) * float(XP_SCALE))
	if turbo_mode:
		scale += SessionRules.TURBO_XP_BONUS
	var total: int = _xp_rem + n * scale
	var whole: int = total / XP_SCALE
	_xp_rem = total % XP_SCALE
	xp += whole
	feel.emit("pickup")
	while xp >= xp_needed:
		xp -= xp_needed
		level += 1
		feel.emit("level_up")
		# Was 20 + 12(n-1), taken from the spec. That curve assumed 10-14
		# kills/sec; the actual weapons produce ~0.5-4, so it stalled the run at
		# level 4. Measured against real play instead of derived from a rate.
		#
		# The x1.5 on top of that measured curve is a deliberate slowdown: at
		# 5 + 3(n-1) a good build was fully assembled inside the first minute,
		# which spent every card before the run had any difficulty to spend
		# them against.
		xp_needed = _xp_for(level)
		pending_levels += 1
		_fire_trigger(Module.TriggerKind.ON_LEVEL_UP)
	_settle_offers()
	emit_signal("stats_changed")

## The unlocked table, plus every fused module `lo` currently holds, excluding
## banished card codes. Fused modules are never in ModuleTable — they enter the
## pool only by being owned, and legal_targets then offers the single slot
## holding one, as a rank-up.
func _card_pool_for(lo: Loadout, unlocked: Array, banished_codes: PackedInt32Array) -> Array:
	var pool := []
	if lo == null:
		return pool
	var seen := {}
	for m in unlocked:
		var code := _encode_card(m)
		if banished_codes.has(code):
			continue
		var targets := lo.legal_targets(m)
		if targets.is_empty():
			continue          # nothing legal: not worth a card slot
		seen[m.id] = true
		pool.append([m, targets])
	for ex in lo.exploits:
		if not ex.head_is_fused() or seen.has(ex.vector.module.id):
			continue
		var code := _encode_card(ex.vector.module)
		if banished_codes.has(code):
			continue
		var ft := lo.legal_targets(ex.vector.module)
		if ft.is_empty():
			continue          # already at max rank
		seen[ex.vector.module.id] = true
		pool.append([ex.vector.module, ft])
	return pool

## Mode-aware eligible card pool shared by initial draws, queue promotion,
## rerolls, banishes, targeted seeds, and open-card snapshot validation.
func _eligible_pool_for(lo: Loadout, unlocked: Array,
		banished_codes: PackedInt32Array, kind: int) -> Array:
	var pool := _card_pool_for(lo, unlocked, banished_codes)
	if kind == OfferKind.RANK_ONLY:
		var ranked := []
		for entry in pool:
			var only := []
			for t in entry[1]:
				if t.action == Loadout.Rule.RANK_UP:
					only.append(t)
			if not only.is_empty():
				ranked.append([entry[0], only])
		if not ranked.is_empty():
			return ranked
	return pool

func _eligible_pool(slot: int, kind: int) -> Array:
	return _eligible_pool_for(loadouts[slot], _unlocked[slot], offers.banished[slot], kind)

func _card_pool(slot: int) -> Array:
	return _card_pool_for(loadouts[slot], _unlocked[slot], offers.banished[slot])

# ------------------------------------------------------- offer machinery ---

## Encode a card as a table index: a module's index in the cached table, a
## fused module as FUSED_BASE - recipe index, the salvage card as -1.
func _encode_card(m: Module) -> int:
	if m == null:
		return OfferManager.SALVAGE_CODE
	if _module_index.has(m.id):
		return int(_module_index[m.id])
	if _recipe_index.has(m.id):
		return FUSED_BASE - int(_recipe_index[m.id])
	return OfferManager.SALVAGE_CODE

## The Module a card index names, or null for the salvage card or a bad index.
func _decode_card(code: int) -> Module:
	if code >= 0 and code < _modules.size():
		return _modules[code]
	if code <= FUSED_BASE:
		var ri := FUSED_BASE - code
		if ri >= 0 and ri < _recipes.size():
			return _recipes[ri].fused
	return null

## The index of a target in a legal_targets list, by FIELDS: the list is
## rebuilt on every query, so identity never matches. -1 when absent.
static func _target_index(targets: Array, t) -> int:
	if t == null:
		return -1
	for k in targets.size():
		var c = targets[k]
		if c.exploit == t.exploit and c.slot == t.slot and c.action == t.action:
			return k
	return -1

func _live_mask() -> PackedByteArray:
	var mask := PackedByteArray()
	mask.resize(SessionRules.MAX_PLAYERS)
	for s in SessionRules.MAX_PLAYERS:
		mask[s] = 1 if slot_state[s] == SlotState.LIVE else 0
	return mask

func _fusion_pairs(slot: int) -> PackedInt32Array:
	var pairs := PackedInt32Array()
	var lo: Loadout = loadouts[slot]
	if lo == null:
		return pairs
	for m in lo.matched_recipes():
		if lo.can_fuse(m[0], m[1].fused):
			var ri := int(_recipe_index.get(m[1].fused.id, -1))
			if ri >= 0:
				pairs.append(int(m[0]))
				pairs.append(ri)
	return pairs

func _enqueue_offer(slot: int, row: Dictionary) -> void:
	var timeout := int(_session.descriptor.get("choice_timeout", 0))
	if offers.enqueue(slot, row, tick, timeout):
		paused = true
		if slot == local_slot:
			_emit_local_offer()

## Issue an offer to a slot: opened at once if the slot has none open, queued
## behind the open one otherwise. Sequence numbers are allocated when a row
## enters open[slot] or mutates in place.
func _open_offer(slot: int, kind: int, contents: PackedInt32Array,
		rarities: PackedInt32Array = PackedInt32Array(), in_round: bool = false) -> void:
	var row := OfferManager.make_row(kind, contents, rarities, in_round)
	_enqueue_offer(slot, row)
	_settle_offers()

## Pop and revalidate the front queued offer for `slot`, then install it in
## `offers.open[slot]` with a fresh sequence number and deadline.
func _promote_next(slot: int) -> void:
	var q: Array = offers.queue[slot]
	if q.is_empty():
		return
	var row: Dictionary = q.pop_front()
	var kind := int(row["kind"])
	var in_round := bool(row.get("in_round", false))
	if kind == OfferKind.FUSION:
		var pairs := _fusion_pairs(slot)
		if not pairs.is_empty():
			row["contents"] = pairs
			row["rarities"] = PackedInt32Array()
		else:
			var new_kind := OfferKind.LEVEL if in_round else OfferKind.RANK_ONLY
			var draw := _draw_cards(slot, new_kind)
			row = OfferManager.make_row(new_kind, draw["contents"], draw["rarities"], in_round)
	elif kind == OfferKind.LEVEL or kind == OfferKind.SEEDED or kind == OfferKind.RANK_ONLY:
		var elig := _eligible_pool(slot, kind)
		var elig_codes := {}
		for entry in elig:
			elig_codes[_encode_card(entry[0])] = true
		var contents: PackedInt32Array = (row["contents"] as PackedInt32Array).duplicate()
		var rarities: PackedInt32Array = (row["rarities"] as PackedInt32Array).duplicate()
		if rarities.size() != contents.size():
			rarities.resize(contents.size())
		var seen := {}
		for k in contents.size():
			var code := int(contents[k])
			if code == OfferManager.SALVAGE_CODE:
				rarities[k] = OfferManager.Rarity.STANDARD
				continue
			if offers.is_banished(slot, code) or not elig_codes.has(code) or seen.has(code):
				var exclude := PackedInt32Array()
				for m in contents.size():
					if m != k and contents[m] != OfferManager.SALVAGE_CODE:
						exclude.append(contents[m])
				var rep := _draw_replacement(slot, kind, exclude)
				contents[k] = rep.x
				rarities[k] = rep.y
			if contents[k] != OfferManager.SALVAGE_CODE:
				seen[contents[k]] = true
		row["contents"] = contents
		row["rarities"] = rarities
	row["paid_rerolls"] = 0
	var timeout := int(_session.descriptor.get("choice_timeout", 0))
	offers.open_now(slot, row, tick, timeout)
	paused = true
	if slot == local_slot:
		_emit_local_offer()

## Resolve the slot's open offer and promote the next queued one, if any.
func _resolve_offer(slot: int) -> void:
	offers.open[slot] = {}
	if not (offers.queue[slot] as Array).is_empty():
		_promote_next(slot)
	elif slot == local_slot:
		_emit_local_offer()
	_settle_offers()

## Apply a slot's choice record against its open offer. A record naming any
## other sequence, an out-of-range card, or an out-of-range target is NO
## choice: it is consumed and the offer stays open.
func _apply_choice(slot: int, card: int, target: int, offer: int) -> void:
	var open: Dictionary = offers.open[slot]
	if open.is_empty() or offer != int(open["seq"]):
		return
	var kind := int(open["kind"])
	var contents: PackedInt32Array = open["contents"]
	if kind == OfferKind.ROUTE:
		if card < 0 or card >= 3 or not route_pending or target != -1 or route_voters[slot] == 0 or route_votes[slot] >= 0:
			return
		route_votes[slot] = card
		_resolve_offer(slot)
		_finish_route_vote()
		emit_signal("stats_changed")
		return
	if kind == OfferKind.FUSION:
		if card == OfferManager.CHOICE_DECLINE:
			if bool(open.get("in_round", false)):
				var draw := _draw_cards(slot, OfferKind.LEVEL)
				var row := OfferManager.make_row(OfferKind.LEVEL, draw["contents"], draw["rarities"], true)
				var timeout := int(_session.descriptor.get("choice_timeout", 0))
				offers.open_now(slot, row, tick, timeout)
				if slot == local_slot:
					_emit_local_offer()
				emit_signal("stats_changed")
				return
			salvage += OfferManager.DECLINE_SALVAGE
			_resolve_offer(slot)
			emit_signal("stats_changed")
			return
		if card >= 0 and card * 2 + 1 < contents.size():
			var ex_i := contents[card * 2]
			var ri := contents[card * 2 + 1]
			if ri < 0 or ri >= _recipes.size():
				return
			var lo: Loadout = loadouts[slot]
			if lo == null or not lo.can_fuse(ex_i, _recipes[ri].fused):
				return
			var fused_mod: Module = _recipes[ri].fused
			lo.fuse(ex_i, fused_mod)
			if slot == local_slot and not sandbox_mode:
				SaveGame.record_fusion(fused_mod.id)
			_recompile(slot)
			hitstop_ticks = maxi(hitstop_ticks, SessionRules.HITSTOP_TICKS)
			feel.emit("fusion_complete")
			feel.add_trauma(0.55)
			var gold := Color(1.8, 1.45, 0.35)
			_fx.append([FxKind.PULSE, player_pos[slot], Vector2.RIGHT, 220.0, FX_LIFE * 3.0, gold])
			_fx.append([FxKind.BLAST, player_pos[slot], Vector2.RIGHT, 110.0, FX_LIFE * 2.0, gold])
			emit_signal("fusion_compiled", fused_mod.display_name)
			_resolve_offer(slot)
			emit_signal("stats_changed")
			return
		return
	# Card offers: LEVEL, SEEDED, RANK_ONLY.
	if card == OfferManager.CHOICE_DECLINE:
		salvage += OfferManager.DECLINE_SALVAGE
		_resolve_offer(slot)
		emit_signal("stats_changed")
		return
	if card == OfferManager.CHOICE_REROLL:
		if target != -1:
			return
		if offers.rerolls_left[slot] > 0:
			offers.rerolls_left[slot] -= 1
		else:
			var paid := int(open.get("paid_rerolls", 0))
			if paid >= OfferManager.PAID_REROLL_MAX:
				return
			var cost := OfferManager.reroll_cost(paid)
			if spendable_salvage() < cost:
				return
			salvage -= cost
			open["paid_rerolls"] = paid + 1
		var draw := _draw_cards(slot, kind)
		open["contents"] = draw["contents"]
		open["rarities"] = draw["rarities"]
		open["seq"] = offers.allocate_seq(slot)
		var timeout := int(_session.descriptor.get("choice_timeout", 0))
		open["deadline"] = (tick + timeout) if timeout > 0 else -1
		if slot == local_slot:
			_emit_local_offer()
		emit_signal("stats_changed")
		return
	if card == OfferManager.CHOICE_BANISH:
		if offers.banishes_left[slot] <= 0 or target < 0 or target >= contents.size():
			return
		var code := int(contents[target])
		if not OfferManager.is_banishable_code(code, _modules.size(), _recipes.size()):
			return
		offers.add_banish(slot, code)
		offers.banishes_left[slot] -= 1
		var exclude := PackedInt32Array()
		for k in contents.size():
			if k != target and contents[k] != OfferManager.SALVAGE_CODE:
				exclude.append(contents[k])
		var rep := _draw_replacement(slot, kind, exclude)
		var next_contents := contents.duplicate()
		var rarities: PackedInt32Array = (open["rarities"] as PackedInt32Array).duplicate()
		if rarities.size() != next_contents.size():
			rarities.resize(next_contents.size())
		next_contents[target] = rep.x
		rarities[target] = rep.y
		open["contents"] = next_contents
		open["rarities"] = rarities
		open["seq"] = offers.allocate_seq(slot)
		var timeout := int(_session.descriptor.get("choice_timeout", 0))
		open["deadline"] = (tick + timeout) if timeout > 0 else -1
		if slot == local_slot:
			_emit_local_offer()
		emit_signal("stats_changed")
		return
	if card >= 0 and card < contents.size():
		var m := _decode_card(contents[card])
		if m == null:
			salvage += OfferManager.FALLBACK_SALVAGE
		else:
			var lo: Loadout = loadouts[slot]
			var targets := lo.legal_targets(m)
			if target < 0 or target >= targets.size():
				return
			var t = targets[target]
			var rarities: PackedInt32Array = open.get("rarities", PackedInt32Array())
			var rarity := int(rarities[card]) if card < rarities.size() else OfferManager.Rarity.STANDARD
			var overflow := lo.place_at(m, t.exploit, t.slot, rarity + 1)
			if overflow > 0:
				salvage += overflow * OfferManager.OVERFLOW_SALVAGE
			_recompile(slot)
		_resolve_offer(slot)
		emit_signal("stats_changed")
		return

## Resolve a slot's open offer to its FIRST option: card zero into its first
## legal target, or the first fusion match. Used by deadlines and by slot exit.
func _apply_first(slot: int) -> void:
	var open: Dictionary = offers.open[slot]
	if open.is_empty():
		return
	var seq := int(open["seq"])
	var kind := int(open["kind"])
	_apply_choice(slot, 0, -1 if kind == OfferKind.ROUTE or kind == OfferKind.FUSION else 0, seq)
	# A first card with no legal target (an empty pool) is a decline.
	if not (offers.open[slot] as Dictionary).is_empty() \
			and int(offers.open[slot]["seq"]) == seq:
		_apply_choice(slot, OfferManager.CHOICE_DECLINE, -1, seq)

## Any slot unresolved at its deadline takes its first option. Solo has no
## timeout; a session's is a descriptor parameter.
func _resolve_deadlines() -> void:
	for s in SessionRules.MAX_PLAYERS:
		var open: Dictionary = offers.open[s]
		if open.is_empty():
			continue
		var dl := int(open["deadline"])
		if dl >= 0 and tick >= dl:
			_apply_first(s)

## A slot that dies or parks with offers pending resolves every one of them to
## its first option at once, so it can never hold a round open.
func _resolve_offer_on_slot_exit(slot: int) -> void:
	# Freeze eligibility at open. An uncast departing ballot takes option 0;
	# a committed ballot survives. Returns never acquire another ballot.
	if route_pending and route_voters[slot] != 0 and route_votes[slot] < 0:
		route_votes[slot] = 0
		var open: Dictionary = offers.open[slot]
		if not open.is_empty() and int(open["kind"]) == OfferKind.ROUTE:
			_resolve_offer(slot)
		var queued: Array = offers.queue[slot]
		offers.queue[slot] = queued.filter(func(row): return int(row["kind"]) != OfferKind.ROUTE)
	var guard := 0
	while not (offers.open[slot] as Dictionary).is_empty() and guard < 64:
		_apply_first(slot)
		guard += 1
	(offers.queue[slot] as Array).clear()
	_settle_offers()
	_finish_route_vote()

## The round bookkeeping and the pause flag, from primitive state. A round is
## finished when no LIVE slot holds an `in_round` offer open or queued; then one
## owed level is spent and, if more are owed, the next round opens on this same
## tick. `paused` is simply "somebody has an offer open".
func _settle_offers() -> void:
	if offers.round_open and not _any_level_pending():
		offers.round_open = false
		pending_levels = maxi(0, pending_levels - 1)
	if pending_levels > 0 and not offers.round_open:
		_open_round()
	paused = _any_open_offer()

func _any_open_offer() -> bool:
	return offers.has_any_open(_live_mask())

func _any_level_pending() -> bool:
	return offers.has_any_in_round(_live_mask())

## Open a level-up ROUND: enroll every LIVE slot with `in_round = true` (FUSION
## if any recipe is ready and legal, else LEVEL) BEFORE calling _settle_offers().
func _open_round() -> void:
	var live := _live_slots()
	if live.is_empty():
		return
	offers.round_open = true
	for s in live:
		var pairs := _fusion_pairs(s)
		if not pairs.is_empty():
			var row := OfferManager.make_row(OfferKind.FUSION, pairs, PackedInt32Array(), true)
			_enqueue_offer(s, row)
		else:
			var draw := _draw_cards(s, OfferKind.LEVEL)
			var row := OfferManager.make_row(OfferKind.LEVEL, draw["contents"], draw["rarities"], true)
			_enqueue_offer(s, row)
	_settle_offers()

## Rebuild the local slot's presentation payloads from its open offer and emit
## the matching notice, so the overlay follows primitive state — after an open,
## a resolve, a restore or a rebind alike.
func _emit_local_offer() -> void:
	var open: Dictionary = offers.open[local_slot]
	_pending_fusions = []
	if open.is_empty():
		emit_signal("offer_waiting", _unresolved_count())
		return
	var contents: PackedInt32Array = open["contents"]
	var kind := int(open["kind"])
	if kind == OfferKind.ROUTE:
		emit_signal("route_offered")
		return
	if kind == OfferKind.FUSION:
		var matches := []
		var k := 0
		while k * 2 + 1 < contents.size():
			var ri := contents[k * 2 + 1]
			if ri >= 0 and ri < _recipes.size():
				matches.append([contents[k * 2], _recipes[ri]])
			k += 1
		_pending_fusions = matches
		emit_signal("fusion_offered", matches)
		return
	var cards := []
	var lo: Loadout = loadouts[local_slot]
	var rarities: PackedInt32Array = open.get("rarities", PackedInt32Array())
	var max_rarity := OfferManager.Rarity.STANDARD
	for idx in contents.size():
		var code := contents[idx]
		var m := _decode_card(code)
		var r := int(rarities[idx]) if idx < rarities.size() else OfferManager.Rarity.STANDARD
		if r > max_rarity:
			max_rarity = r
		cards.append([m, lo.legal_targets(m) if m != null else [], r])
	if max_rarity == OfferManager.Rarity.EPIC:
		feel.emit("card_epic")
	elif max_rarity == OfferManager.Rarity.RARE:
		feel.emit("card_rare")
	emit_signal("level_up_offered", cards)

## How many LIVE slots still hold an open offer — the "waiting for N" count.
func _unresolved_count() -> int:
	var n := 0
	for s in SessionRules.MAX_PLAYERS:
		if slot_state[s] == SlotState.LIVE \
				and not (offers.open[s] as Dictionary).is_empty():
			n += 1
	return n

## Draw 3 encoded card codes and their deterministic rarities for `slot` from
## its mode-aware eligible pool.
func _draw_cards(slot: int, kind: int, seed_module: Module = null) -> Dictionary:
	var pool := _eligible_pool(slot, kind)
	# Seeded so a run reproduces exactly from a bug report, and from the OWNING
	# slot's stream so one player's card screen cannot perturb another's draws.
	for i in range(pool.size() - 1, 0, -1):
		var j: int = _card_rng[slot].randi_range(0, i)
		var tmp = pool[i]; pool[i] = pool[j]; pool[j] = tmp
	if kind == OfferKind.SEEDED and seed_module != null:
		# Front of the deck, not an extra card: the screen still shows three.
		for i in pool.size():
			if pool[i][0] != null and pool[i][0].id == seed_module.id:
				var tmp2 = pool[0]; pool[0] = pool[i]; pool[i] = tmp2
				break
	var out := PackedInt32Array()
	for entry in pool:
		if out.size() >= 3:
			break
		out.append(_encode_card(entry[0]))
	while out.size() < 3:
		out.append(OfferManager.SALVAGE_CODE)
	var rarities := PackedInt32Array()
	for code in out:
		rarities.append(OfferManager.roll_rarity(code, _card_rng[slot]))
	return {"contents": out, "rarities": rarities}

## Draw one replacement card code + rarity from `_eligible_pool(slot, kind)`,
## excluding `exclude` (typically the other shown card codes).
func _draw_replacement(slot: int, kind: int, exclude: PackedInt32Array) -> Vector2i:
	var pool := _eligible_pool(slot, kind)
	var candidates := PackedInt32Array()
	for entry in pool:
		var code := _encode_card(entry[0])
		if code == OfferManager.SALVAGE_CODE or exclude.has(code):
			continue
		candidates.append(code)
	if candidates.is_empty():
		return Vector2i(OfferManager.SALVAGE_CODE, OfferManager.Rarity.STANDARD)
	var pick := candidates[_card_rng[slot].randi_range(0, candidates.size() - 1)]
	return Vector2i(pick, OfferManager.roll_rarity(pick, _card_rng[slot]))

## Offer one slot a card draw of the given mode. Level-up ROUNDS go through
## _open_round; this is the per-slot path a block payout takes, and the one the
## suites drive directly.
func _offer_cards(slot: int, mode: int = CardMode.NORMAL,
		seed_module: Module = null) -> void:
	var kind := OfferKind.LEVEL
	if mode == CardMode.SEEDED:
		kind = OfferKind.SEEDED
	elif mode == CardMode.RANK_ONLY:
		kind = OfferKind.RANK_ONLY
	var draw := _draw_cards(slot, kind, seed_module)
	_open_offer(slot, kind, draw["contents"], draw["rarities"], false)

# --------------------------------------------- the local choice surface ---
#
# The UI calls these. None of them changes the simulation: each STAGES a
# choice record for the local slot's open offer, which the next submit carries
# into the ring and the tick applies when it executes. That is what makes a
# card pick a deterministic input rather than a callback.

func choose_card(m, target) -> void:
	var open: Dictionary = offers.open[local_slot]
	if open.is_empty() or int(open["kind"]) in [OfferKind.FUSION, OfferKind.ROUTE]:
		return
	var contents: PackedInt32Array = open["contents"]
	var want := _encode_card(m)
	var card := -1
	for k in contents.size():
		if contents[k] == want:
			card = k
			break
	if card < 0:
		return
	var ti := -1
	if m != null:
		ti = _target_index((loadouts[local_slot] as Loadout).legal_targets(m), target)
		if ti < 0:
			return
	_local_choice = Vector3i(card, ti, int(open["seq"]))

func decline_card() -> void:
	var open: Dictionary = offers.open[local_slot]
	if open.is_empty() or int(open["kind"]) in [OfferKind.FUSION, OfferKind.ROUTE]:
		return
	_local_choice = Vector3i(OfferManager.CHOICE_DECLINE, -1, int(open["seq"]))

func reroll_offer() -> void:
	var open: Dictionary = offers.open[local_slot]
	if open.is_empty() or int(open["kind"]) in [OfferKind.FUSION, OfferKind.ROUTE]:
		return
	_local_choice = Vector3i(OfferManager.CHOICE_REROLL, -1, int(open["seq"]))

func banish_card(card_index: int) -> void:
	var open: Dictionary = offers.open[local_slot]
	if open.is_empty() or int(open["kind"]) in [OfferKind.FUSION, OfferKind.ROUTE]:
		return
	var contents: PackedInt32Array = open["contents"]
	if card_index < 0 or card_index >= contents.size():
		return
	if not OfferManager.is_banishable_code(contents[card_index], _modules.size(), _recipes.size()):
		return
	_local_choice = Vector3i(OfferManager.CHOICE_BANISH, card_index, int(open["seq"]))

func choose_fusion(index: int) -> void:
	var open: Dictionary = offers.open[local_slot]
	if open.is_empty() or int(open["kind"]) != OfferKind.FUSION:
		return
	_local_choice = Vector3i(index, -1, int(open["seq"]))

func decline_fusion() -> void:
	var open: Dictionary = offers.open[local_slot]
	if open.is_empty() or int(open["kind"]) != OfferKind.FUSION:
		return
	_local_choice = Vector3i(OfferManager.CHOICE_DECLINE, -1, int(open["seq"]))

func is_round_fusion_open() -> bool:
	var open: Dictionary = offers.open[local_slot]
	return not open.is_empty() and int(open["kind"]) == OfferKind.FUSION \
		and bool(open.get("in_round", false))

func time_left() -> float:
	var limit := SessionRules.TURBO_SUBNET_SECONDS if turbo_mode else SpawnDirector.SUBNET_SECONDS
	return maxf(0.0, limit - director.elapsed)

# --------------------------------------------------------------- rendering ---

## Canvas order, low to high: the backdrop's ground at -10, this node's floor
## and effects at 0, then shards, enemies and botnet, then projectiles — and
## the Props layer above the lot. Everything an entity pool uses has to stay
## below PROPS_Z or walls stop occluding the swarm; test_draw_order pins it.
const PROPS_Z := 8

func _make_mm(size: float, z: int) -> MultiMeshInstance2D:
	var quad := QuadMesh.new()
	quad.size = Vector2(size, size)
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_2D
	mm.use_colors = true
	mm.use_custom_data = true      # carries the glyph index
	mm.mesh = quad
	var node := MultiMeshInstance2D.new()
	node.multimesh = mm
	node.z_index = z
	var mat := ShaderMaterial.new()
	mat.shader = load("res://shaders/glyph.gdshader")
	node.material = mat
	add_child(node)
	return node

## Follows whatever terrain is installed, so a new run, a subnet advance and a
## snapshot restore all land on the right colour without telling anyone.
func _sync_environment() -> void:
	_world_env.background_color = \
		SubnetPalette.for_subnet(maxi(terrain.subnet_number, 1))["env_bg"]

## Neon on black. Glow comes from WorldEnvironment with HDR 2D rather than a
## CanvasLayer shader — one full-screen pass cannot do a separable blur without
## a BackBufferCopy, and this path is both cheaper and idiomatic.
func _build_environment() -> void:
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.glow_enabled = true
	env.glow_intensity = 1.6
	env.glow_bloom = 0.55
	env.glow_strength = 1.5
	env.glow_blend_mode = Environment.GLOW_BLEND_MODE_ADDITIVE
	env.glow_hdr_threshold = 0.4
	for i in 4:
		env.set("glow_levels/%d" % (i + 2), 1.0)
	var we := WorldEnvironment.new()
	we.environment = env
	add_child(we)
	_world_env = env
	_sync_environment()

	# The two canvases either side of everything else. Named, because "what
	# occludes what" is spread across four z_index numbers in three files and a
	# name is the only handle on it from outside.
	var grid_lines := Node2D.new()
	grid_lines.name = "Backdrop"
	grid_lines.set_script(load("res://scripts/run/backdrop.gd"))
	grid_lines.z_index = -10
	add_child(grid_lines)
	grid_lines.set("target", self)

	var panels := Node2D.new()
	panels.name = "ZonePanels"
	panels.set_script(load("res://scripts/run/zone_panels.gd"))
	panels.z_index = -5 # above circuitry, below zone tints and missing ground
	add_child(panels)
	panels.set("target", self)

	var teleporter := Node2D.new()
	teleporter.name = "Teleporter"
	teleporter.set_script(load("res://scripts/run/teleporter.gd"))
	teleporter.z_index = -2
	teleporter.set("target", self)
	add_child(teleporter)

	_clarity = Node2D.new()
	_clarity.name = "Clarity"
	_clarity.z_index = CLARITY_Z
	add_child(_clarity)
	_clarity.draw.connect(_draw_clarity)

	# Above every entity pool: walls, rails and gate posts are things you walk
	# BEHIND, and sharing this node's canvas drew them under the swarm.
	var props := Node2D.new()
	props.name = "Props"
	props.set_script(load("res://scripts/run/props.gd"))
	props.z_index = PROPS_Z
	add_child(props)
	props.set("target", self)

## Only enemies and projectiles need per-frame colour and glyph (the
## corruption lerp; a slot that is a packet, a mine or an orbiter). Shards and
## botnet nodes are one colour and one glyph for the life of the pool, and
## MultiMesh instance buffers persist — so those are written once here instead
## of ~4000 setter calls every frame.
func _prime_constant_instances(node: MultiMeshInstance2D, glyph: float, c: Color) -> void:
	var mm := node.multimesh
	for i in mm.instance_count:
		mm.set_instance_color(i, c)
		mm.set_instance_custom_data(i, Color(glyph, 0.0, 0.0, 0.0))

func _build_renderers() -> void:
	_mm_enemy = _make_mm(30.0, 2)
	_mm_enemy.multimesh.instance_count = MAX_ENEMIES
	_mm_proj = _make_mm(13.0, 3)
	_mm_proj.multimesh.instance_count = MAX_PROJECTILES
	_mm_shard = _make_mm(9.0, 1)
	_mm_shard.multimesh.instance_count = MAX_SHARDS
	_mm_botnet = _make_mm(26.0, 2)
	_mm_botnet.multimesh.instance_count = MAX_BOTNET

	_prime_constant_instances(_mm_shard, 16.0, Color(0.5, 1.3, 1.7))
	_prime_constant_instances(_mm_botnet, 17.0, Color(1.6, 0.5, 1.6))

func _update_renderers() -> void:
	const ISO_Y := ISO_K * 0.5
	const CORR_COL := Color(1.5, 0.25, 1.5)
	const FLASH_COL := Color(2.4, 2.4, 2.4)
	const FROST_COL := Color(0.55, 1.75, 2.3)
	const PROJ_COL_DEFAULT := Color(1.1, 1.7, 1.4)
	const PROJ_COL_ORBIT := Color(0.7, 2.0, 1.5)
	const SHARD_COL_0 := Color(0.45, 1.5, 0.95)
	const SHARD_COL_1 := Color(0.35, 1.85, 2.2)
	const SHARD_COL_2 := Color(2.1, 1.65, 0.35)
	const INV17 := 1.0 / 17.0
	const INV13 := 1.0 / 13.0
	const HALF_PI := PI * 0.5

	var alpha := _alpha
	var mm := _mm_enemy.multimesh
	var ecnt := enemies.count
	mm.visible_instance_count = ecnt
	var ep := enemies.prev_pos
	var ec := enemies.pos
	var evel := enemies.vel
	var etype := enemies.type_index
	var ecorr := enemies.corruption
	var ehp := enemies.integrity
	var order := _order
	var thr := thresholds
	var imb := _is_miniboss_type
	var ecol := _enemy_color
	var eshaded := _enemy_shaded_color
	var eglyph := _enemy_glyph
	var ebeh := _enemy_behaviour
	var wseg := _worm_seg
	var wid := _worm_id
	var esub := _submerged
	var earr := _arriving
	var eflash := _hit_flash
	var eslow := _slow_left
	var flash_mix := 0.75 * _flash_pref
	var eshp := _spawn_hp
	var brow := _boss_row
	var fb_idx := _fork_bomb_index
	var sub_n := subnet
	var ch_beh := EnemyTable.Behaviour.CHARGER
	for n in ecnt:
		var i: int = order[n]
		var ti := etype[i]
		var boss := ti == brow
		var mini_boss := imb[ti] != 0
		var s: float = (2.4 if sub_n != 2 or wseg[i] == 0 else 1.5) if boss else 1.0
		if mini_boss:
			s = 1.5
			if ti == fb_idx:
				s -= 0.18 * _split_gen[i]
		if esub[i] != 0:
			s = 0.0
		elif earr[i] > 0.0:
			if earr[i] > ARRIVAL_POP:
				s = 0.0
			else:
				var k: float = 1.0 - earr[i] / ARRIVAL_POP
				s *= 1.0 + 0.35 * sin(k * PI) - (1.0 - k) * 0.15
				s *= k * (2.0 - k)
		var p := ep[i].lerp(ec[i], alpha)
		mm.set_instance_transform_2d(n, Transform2D(Vector2(s, 0.0), Vector2(0.0, s),
			Vector2((p.x - p.y) * ISO_K, (p.x + p.y) * ISO_Y)))
		var corr := ecorr[i]
		var is_worm_seg := wid[i] != 0 and wseg[i] != 0
		var col: Color
		if corr <= 0.0 and not is_worm_seg:
			col = eshaded[ti]
		else:
			var frac: float = clampf(corr / maxf(thr[ti], 0.001), 0.0, 1.0)
			var shade := 1.15 * (0.82 - 0.07 * mini(wseg[i], 4)) if is_worm_seg else 1.15
			col = ecol[ti].lerp(CORR_COL, frac) * shade if frac > 0.0 else ecol[ti] * shade
		# Frost marks a target whose kill will SHATTER.
		if eslow[i] > 0.0:
			col = col.lerp(FROST_COL, 0.45)
		var fl := eflash[i]
		if fl > 0.0:
			col = col.lerp(FLASH_COL, fl * flash_mix)
		mm.set_instance_color(n, col)
		var heading: Vector2 = evel[i]
		if ebeh[ti] == ch_beh and _ai_phase[i] == CH_DASH:
			heading = _ai_aim[i]
		var angle := Vector2((heading.x - heading.y) * ISO_K, (heading.x + heading.y) * ISO_Y).angle() + HALF_PI if heading.length_squared() > 0.01 else 0.0
		var integrity := 1.0
		if boss or mini_boss:
			integrity = clampf(ehp[i] / maxf(eshp[i], 0.001), 0.0, 1.0)
		mm.set_instance_custom_data(n, Color(eglyph[ti], angle, float(i % 17) * INV17, integrity))

	mm = _mm_proj.multimesh
	var pcnt := projectiles.count
	mm.visible_instance_count = pcnt
	var beat := 0.5 + 0.5 * sin(Time.get_ticks_msec() * 0.006)
	var mine_col := Color(2.0, 1.1, 0.4).lerp(Color(2.2, 1.3, 0.5), beat)
	var pp := projectiles.prev_pos
	var pc := projectiles.pos
	var pvel := projectiles.vel
	var pmine := _mine_left
	var porbit := _orbit_left
	var powner := _proj_owner
	var dim_allies := _players > 1
	var ally_alpha := _ally_fx_pref
	var own_slot := local_slot
	for i in pcnt:
		var projectile_scale := 1.0
		var glyph := 14.0
		var col := PROJ_COL_DEFAULT
		var angle: float
		if pmine[i] > 0.0:
			glyph = 4.0
			projectile_scale = 1.55
			angle = 0.0
			col = mine_col
		else:
			var pv := pvel[i]
			angle = Vector2((pv.x - pv.y) * ISO_K, (pv.x + pv.y) * ISO_Y).angle() + HALF_PI
			if porbit[i] > 0.0:
				glyph = 15.0
				projectile_scale = 1.5
				col = PROJ_COL_ORBIT
		var p := pp[i].lerp(pc[i], alpha)
		mm.set_instance_transform_2d(i, Transform2D(Vector2(projectile_scale, 0.0), Vector2(0.0, projectile_scale),
			Vector2((p.x - p.y) * ISO_K, (p.x + p.y) * ISO_Y)))
		mm.set_instance_custom_data(i, Color(glyph, angle, float(i % 13) * INV13, 0.0))
		if dim_allies and powner[i] >= 0 and powner[i] / GID_STRIDE != own_slot:
			col.a *= ally_alpha
		mm.set_instance_color(i, col)

	mm = _mm_shard.multimesh
	var scnt := shards.count
	mm.visible_instance_count = scnt
	var sp := shards.prev_pos
	var sc := shards.pos
	var st := shards.type_index
	var prev_scnt := _shard_mm_count
	for i in scnt:
		var cpos := sc[i]
		var ppos := sp[i]
		var tier := st[i]
		if i < prev_scnt and ppos == cpos and _shard_mm_pos[i] == cpos and _shard_mm_tier[i] == tier:
			continue
		var p := cpos if ppos == cpos else ppos.lerp(cpos, alpha)
		var sh_scale := 1.0 if tier == 0 else (1.35 if tier == 1 else 1.75)
		mm.set_instance_transform_2d(i, Transform2D(Vector2(sh_scale, 0.0), Vector2(0.0, sh_scale),
			Vector2((p.x - p.y) * ISO_K, (p.x + p.y) * ISO_Y)))
		if i >= prev_scnt or _shard_mm_tier[i] != tier:
			var sh_col := SHARD_COL_0 if tier == 0 else (SHARD_COL_1 if tier == 1 else SHARD_COL_2)
			mm.set_instance_color(i, sh_col)
			_shard_mm_tier[i] = tier
		_shard_mm_pos[i] = p
	_shard_mm_count = scnt

	mm = _mm_botnet.multimesh
	var bcnt := botnet.count
	mm.visible_instance_count = bcnt
	var bp := botnet.prev_pos
	var bc := botnet.pos
	for i in bcnt:
		var p := bp[i].lerp(bc[i], alpha)
		mm.set_instance_transform_2d(i, Transform2D(Vector2.RIGHT, Vector2.DOWN,
			Vector2((p.x - p.y) * ISO_K, (p.x + p.y) * ISO_Y)))

## Counting sort into screen-depth bands. O(n) with no comparisons, which is
## what makes per-entity depth ordering affordable at the enemy cap.
func _depth_sort() -> void:
	var n := enemies.count
	if n == 0:
		return
	for b in DEPTH_BANDS + 1:
		_band_count[b] = 0
	# Banded around the VIEW slot: draw order is a property of this screen,
	# and this screen may be looking through a teammate.
	var lp := player_pos[view_slot]
	var lo := lp.x + lp.y - 1800.0
	var span := 3600.0
	for i in n:
		var key := clampi(int((enemies.pos[i].x + enemies.pos[i].y - lo) / span * DEPTH_BANDS),
			0, DEPTH_BANDS - 1)
		_band_count[key] += 1
	var acc := 0
	for b in DEPTH_BANDS:
		var c := _band_count[b]
		_band_count[b] = acc
		acc += c
	for i in n:
		var key2 := clampi(int((enemies.pos[i].x + enemies.pos[i].y - lo) / span * DEPTH_BANDS),
			0, DEPTH_BANDS - 1)
		_order[_band_count[key2]] = i
		_band_count[key2] += 1

## One falling chunk of floor, as an extruded box.
##
## Same face convention as props.gd and backdrop.gd — near face at y = max, the
## darker turned-away face at x = max — because a chunk lit from a different sun
## than the ground it just left is the one thing that would break the illusion
## it exists to sell.
##
## `drop` is a SCREEN-space offset. The projection has no vertical axis, so
## falling is not a world-space move: it is the whole shape sliding down the
## screen, which is exactly how height is expressed everywhere else here.
func _draw_chunk(at: Vector2, drop: float, fade: float) -> void:
	var d := Vector2(0.0, drop)
	var up := Vector2(0.0, -FALL_HEIGHT)
	var g00 := to_iso(at) + d
	var g10 := to_iso(at + Vector2(CELL, 0.0)) + d
	var g11 := to_iso(at + Vector2(CELL, CELL)) + d
	var g01 := to_iso(at + Vector2(0.0, CELL)) + d
	# Reddened, because the arena is: these are pieces of the floor the player
	# has been watching go hot for the whole countdown.
	var pal := SubnetPalette.for_subnet(maxi(subnet, 1))
	var top := Color(pal["chunk_top"], 0.85 * fade)
	var near := Color(pal["chunk_near"], 0.85 * fade)
	var side := Color(pal["chunk_side"], 0.85 * fade)
	var edge := Color(pal["chunk_edge"], 0.75 * fade)
	draw_colored_polygon(PackedVector2Array([g01, g11, g11 + up, g01 + up]), near)
	draw_colored_polygon(PackedVector2Array([g10, g11, g11 + up, g10 + up]), side)
	draw_colored_polygon(PackedVector2Array([
		g00 + up, g10 + up, g11 + up, g01 + up]), top)
	draw_polyline(PackedVector2Array([
		g00 + up, g10 + up, g11 + up, g01 + up, g00 + up]), edge, 1.2)

## The world rectangle the camera can actually see, plus a margin.
##
## Everything below draws from map-sized data — terrain rects, voided row-runs,
## the route — and at five times the arena most of that is off-screen. Culling
## to this is the difference between drawing what the player can see and drawing
## the whole subnet every frame.
##
## Derived by unprojecting the viewport's half-diagonal: to_iso shears, so a
## screen rectangle is a rotated rectangle in world space, and its bounding box
## is what a cheap test needs.
func _visible_world_rect() -> Rect2:
	# The bounding box of the unprojected screen is the MAX of the four
	# unprojected corners on each axis, not the sum of two of their absolute
	# values. Summing double-counts whenever the projection carries a term of
	# the same sign into both corners: it was ~19% loose on the isometric and
	# 2.4x loose under a sheared one, and everything it feeds — the backdrop
	# lattice, the props walk and the voided-ground runs — draws every extra
	# unit of it. Presentation only; all three callers are _draw.
	# Scaled against the resting zoom, so a pulled-back camera widens the cull.
	var zoom := _camera.zoom if _camera != null else Vector2(ZOOM_NORMAL, ZOOM_NORMAL)
	var vp := get_viewport_rect().size * 0.6 * ZOOM_NORMAL \
		/ Vector2(maxf(zoom.x, 0.1), maxf(zoom.y, 0.1))
	var w0 := from_iso(Vector2(vp.x, vp.y))
	var w1 := from_iso(Vector2(vp.x, -vp.y))
	var half := Vector2(maxf(absf(w0.x), absf(w1.x)), maxf(absf(w0.y), absf(w1.y)))
	return Rect2(player_pos[view_slot] - half, half * 2.0)

## Ground the collapse has already taken, as horizontal RUNS of cells, clipped
## to the view.
##
## Runs, not cells: late in a collapse the arena is thousands of voided cells
## and one quad each is thousands of draw calls a frame. Merging each row's
## contiguous span turns a solid region into a handful of quads, and the region
## IS solid — the collapse eats by distance from the gate, so what it takes is
## contiguous almost everywhere.
func _void_runs(view: Rect2) -> Array:
	var out := []
	if terrain.voided.is_empty():
		return out
	var a := terrain.cell_xy(view.position)
	var b := terrain.cell_xy(view.end)
	var x0 := maxi(a.x, 0)
	var x1 := mini(b.x, terrain.w - 1)
	var y0 := maxi(a.y, 0)
	var y1 := mini(b.y, terrain.h - 1)
	for y in range(y0, y1 + 1):
		var row := y * terrain.w
		var run := -1
		# One past the end, so a run touching the right edge is still closed.
		for x in range(x0, x1 + 2):
			var on := x <= x1 and terrain.voided[row + x] != 0
			if on and run < 0:
				run = x
			elif not on and run >= 0:
				out.append(Vector3i(run, x - 1, y))
				run = -1
	return out

## The route home as world-space cell centres, culled to the view.
func _route_points(view: Rect2) -> PackedVector2Array:
	var out := PackedVector2Array()
	for k in _route.size():
		var i := _route[k]
		var p := terrain.origin + Vector2(
			float(i % terrain.w) + 0.5, float(i / terrain.w) + 0.5) * Terrain.CELL
		if view.has_point(p):
			out.append(p)
	return out

## A cell-aligned world rect as its four projected corners. Under to_iso an AABB
## is a sheared parallelogram, never a rect.
func _ground_quad(a: Vector2, b: Vector2) -> PackedVector2Array:
	return PackedVector2Array([
		to_iso(a), to_iso(Vector2(b.x, a.y)), to_iso(b), to_iso(Vector2(a.x, b.y))])

func _draw() -> void:
	_draw_network_ops()
	var view := _visible_world_rect()
	# Terrain first, so it sits under every entity.
	#
	# Drawn from `rects` rather than per-cell: the draw count is the number of
	# obstacles (a few dozen) rather than the number of solid cells (up to
	# eleven hundred). A world-space AABB under to_iso is a sheared
	# parallelogram, never a rect, so each is its four projected corners.
	# The whole arena reddens once it starts coming apart, so the change of state
	# is legible before the first tile actually goes.
	if phase == Phase.CLEARED:
		var heat := 1.0 - collapse_left / _collapse_seconds()
		var ar := terrain.arena()
		draw_colored_polygon(_ground_quad(ar.position, ar.end),
			Color(1.0, 0.15, 0.12, 0.05 + 0.17 * heat))

		# Ground that has already gone. Opaque, and nothing drawn on top of it:
		# it swallows the backdrop's lattice, and the lattice stopping IS the
		# edge of the world. An outline along each run's near edge was tried and
		# removed — the collapse frontier faces whichever way the gate does, so
		# lighting one side of it banded the interior into scanlines and marked
		# the wrong edge on three arenas out of four.
		for run in _void_runs(view):
			var a := terrain.origin + Vector2(float(run.x), float(run.z)) * CELL
			var b := terrain.origin + Vector2(float(run.y + 1), float(run.z + 1)) * CELL
			draw_colored_polygon(_ground_quad(a, b), Color(0.015, 0.008, 0.02))

		# The floor coming apart, as SOLID CHUNKS rather than squares blinking
		# out. Each voided cell falls away under gravity, tumbling out of the
		# world — which is what makes the arena read as a place with a
		# structure under it instead of a painted grid losing pixels.
		#
		# Drawn here, below the entity layer, because a chunk falling past the
		# player should go behind them.
		for fr in _falling:
			var ft: float = fr[1]
			var drop: float = 0.5 * FALL_GRAVITY * ft * ft
			var fade: float = clampf(1.0 - ft / FALL_LIFE, 0.0, 1.0)
			_draw_chunk(fr[0], drop, fade)

		# The way out, lit as TILES. A line from you to the gate is a claim the
		# geometry does not support — it points through walls. The gradient can
		# only ever tread on ground you can actually walk, and failing to reach
		# the gate now kills you, so this is the difference between a deadline
		# and an ambush.
		#
		# WHOLE cells, butted together. At two thirds of a cell they read as a
		# dotted line rather than a floor you follow, which at this alpha over a
		# reddened arena was very nearly nothing at all.
		var pulse := 0.75 + 0.25 * sin(Time.get_ticks_msec() * 0.005)
		var pts := _route_points(view)
		var half := Vector2(CELL, CELL) * 0.5
		for k in pts.size():
			# Brightest under your feet, fading toward the gate, so the wash
			# carries the direction of travel on its own.
			var f := 1.0 - float(k) / float(maxi(pts.size(), 1))
			draw_colored_polygon(_ground_quad(pts[k] - half, pts[k] + half),
				Color(0.35, 1.50, 1.00, (0.22 + 0.30 * f) * pulse))

	# Zones stay FLAT. They are conditions of the floor, not objects on it, and
	# giving them height would say you can stand behind one. Walls are objects
	# and are drawn by the Props layer, above every entity.
	for zi in terrain.rects.size():
		var entry: Array = terrain.rects[zi]
		var tr: Rect2 = entry[0]
		var kind: int = entry[1]
		if kind == Terrain.Kind.WALL or not view.intersects(tr):
			continue
		var quad := PackedVector2Array([
			to_iso(tr.position), to_iso(Vector2(tr.end.x, tr.position.y)),
			to_iso(tr.end), to_iso(Vector2(tr.position.x, tr.end.y))])
		match kind:
			Terrain.Kind.HAZARD:
				draw_colored_polygon(quad, Color(1.0, 0.30, 0.28, 0.15))
			Terrain.Kind.SLOW:
				draw_colored_polygon(quad, Color(0.40, 0.60, 1.0, 0.13))
			Terrain.Kind.CORRUPTION:
				# A dormant zone fades, brightening as it recharges.
				var charge := 1.0
				if zi < _zone_recharge.size() and _zone_recharge[zi] > 0.0:
					charge = 1.0 - _zone_recharge[zi] / Terrain.ZONE_RECHARGE
				draw_colored_polygon(quad, Color(0.85, 0.35, 1.0, 0.04 + 0.11 * charge))

	# The walkway's FLOOR. Its rails and the gate's posts stand up, so they are
	# the Props layer's; this is the ground between them.
	#
	# Culled to the view rather than limited to the current subnet: the whole
	# campaign is one map, and the walkway you are standing in belongs to the
	# arena BEHIND you the moment you cross.
	var walkway: Color = \
		SubnetPalette.for_subnet(maxi(terrain.subnet_number, 1))["walkway"]
	for gi in terrain.gates.size():
		var g: Terrain.Gate = terrain.gates[gi]
		if not g.corridor.has_area(): continue
		var along := Vector2(absf(g.dir.x), absf(g.dir.y))
		# Lapped one cell into the room at EACH end. The arena's own bright edge
		# runs right across the doorway otherwise, and a line across the mouth
		# reads as a barrier — which is the exact opposite of the point.
		var lap := along * Terrain.CELL
		var cr := Rect2(g.corridor.position - lap, g.corridor.size + lap * 2.0)
		if not view.intersects(cr):
			continue
		draw_colored_polygon(_ground_quad(cr.position, cr.end), walkway)

	# Orbiter trails, drawn from RENDER positions so the arc and the glyph
	# agree at every frame fraction. Mines and orbiters themselves are glyphs
	# in the projectile multimesh (see _update_renderers).
	for i in projectiles.count:
		if _orbit_left[i] <= 0.0:
			continue
		var owner_slot := _owner_slot(_proj_owner[i])
		if owner_slot < 0:
			continue
		var centre := player_render_pos[owner_slot]
		var here := _rp(projectiles, i)
		var arm := here - centre
		var pts := PackedVector2Array()
		for k in 7:
			pts.append(to_iso(centre + arm.rotated(-0.09 * float(k))))
		var trail_a := 0.35
		if _players > 1 and owner_slot != local_slot:
			trail_a *= _ally_fx_pref
		draw_polyline(pts, Color(0.5, 1.6, 1.2, trail_a), 1.5)

	# Telegraphs. A charger winding up and an ambusher surfacing are both about
	# to do something sudden, and both are only fair if you can see them coming.
	for i in enemies.count:
		var bh: int = enemy_types[enemies.type_index[i]].behaviour
		var tell := 0.0
		if bh == EnemyTable.Behaviour.CHARGER and _ai_phase[i] == CH_WINDUP:
			tell = 1.0 - _ai_timer[i] / CHARGE_WINDUP
		elif bh == EnemyTable.Behaviour.AMBUSHER and _ai_phase[i] == AM_SURFACING:
			tell = 1.0 - _ai_timer[i] / AMBUSH_SURFACING
		if tell <= 0.0:
			continue
		var origin := _rp(enemies, i)
		var tint := Color(2.0, 0.95, 0.35, 0.30 + 0.65 * tell)
		if bh == EnemyTable.Behaviour.CHARGER:
			var target_slot: int = _enemy_target[i]
			var toward := player_render_pos[target_slot] - origin if target_slot >= 0 else enemies.vel[i]
			var forward := toward.normalized() if toward.length_squared() > 0.01 else Vector2.RIGHT
			var side := Vector2(-forward.y, forward.x)
			# Sequential chevrons make both heading and imminent commitment clear.
			for mark in 4:
				var point := origin + forward * (23.0 + mark * 18.0)
				var lit := clampf(tell * 4.0 - mark, 0.0, 1.0)
				draw_polyline(PackedVector2Array([to_iso(point - forward * 7 + side * 7),
					to_iso(point), to_iso(point - forward * 7 - side * 7)]),
					Color(tint, 0.16 + 0.80 * lit), 1.0 + lit, true)
		else:
			# A surfacing threat converges on a point rather than indicating travel.
			var reach := 14.0 + 22.0 * (1.0 - tell)
			for corner in 4:
				var dir := Vector2.RIGHT.rotated(corner * PI * 0.5 + PI * 0.25)
				var tip := origin + dir * reach
				var tangent := Vector2(-dir.y, dir.x)
				draw_polyline(PackedVector2Array([to_iso(tip + tangent * 7 - dir * 5),
					to_iso(tip), to_iso(tip - tangent * 7 - dir * 5)]), tint, 2.0, true)

	# Support links, and the ranged aim tell. Both are the same argument the
	# charger and ambusher telegraphs above already make: a thing that happens
	# to you with no warning reads as cheap, and the counterplay only exists if
	# the cue does.
	for i in enemies.count:
		if _arriving[i] > 0.0 or _submerged[i] != 0:
			continue
		if subnet == 3 and _is_boss_type(enemies.type_index[i]) and _root_cause_phase > 0: continue
		var bh2: int = enemy_types[enemies.type_index[i]].behaviour
		if enemy_types[enemies.type_index[i]].id == &"kernel_panic" \
				and _ai_aim[i].x > 0.0 and _ai_aim[i].x < 0.85:
			# Local reactor buildup, not a radius claiming the LOS attack ends
			# here. Eight outward strokes fill just before the existing pulse.
			var charge := 1.0 - _ai_aim[i].x / 0.85
			var origin := _rp(enemies, i)
			for spoke in 8:
				var dir := Vector2.RIGHT.rotated(TAU * spoke / 8.0)
				var lit := clampf(charge * 8.0 - spoke, 0.0, 1.0)
				draw_line(to_iso(origin + dir * 22.0), to_iso(origin + dir * (30.0 + 16.0 * lit)),
					Color(2.0, 0.55, 0.35, 0.15 + 0.85 * lit), 1.0 + lit, true)
		if bh2 == EnemyTable.Behaviour.SUPPORT:
			if _ai_aim[i] != Vector2.ZERO:
				# Dashed rather than solid, so it reads as a beam being
				# maintained rather than as a wall.
				var a0 := to_iso(_rp(enemies, i))
				var b0 := to_iso(_ai_aim[i])
				var seg := 7
				for k2 in seg:
					if k2 % 2 == 1:
						continue
					var t0 := float(k2) / seg
					var t1 := float(k2 + 1) / seg
					draw_line(a0.lerp(b0, t0), a0.lerp(b0, t1),
						Color(0.5, 1.9, 1.0, 0.55), 1.5)
		elif bh2 == EnemyTable.Behaviour.RANGED:
			# The last fraction of the cooldown, so the tell is a wind-up and
			# not a permanent laser sight.
			var frac2: float = _ai_timer[i] / RANGED_COOLDOWN
			if frac2 > 0.0 and frac2 < 0.28:
				var k3: float = 1.0 - frac2 / 0.28
				var from2 := to_iso(_rp(enemies, i))
				# At the slot this enemy is actually hunting, not at whoever
				# holds this screen.
				var aim := _enemy_target[i] if i < _enemy_target.size() else -1
				if aim < 0 or aim >= SessionRules.MAX_PLAYERS or slot_state[aim] != SlotState.LIVE:
					aim = view_slot
				var to2 := to_iso(player_render_pos[aim])
				var lock_radius := 12.0 - 5.0 * k3
				draw_arc(from2, lock_radius, -PI * 0.5, -PI * 0.5 + TAU * k3, 16,
					Color(1.9, 0.5, 0.4, 0.85), 1.5, true)
				draw_line(from2, from2.lerp(to2, 0.35 + 0.5 * k3),
					Color(1.9, 0.5, 0.45, 0.30 + 0.45 * k3), 1.0 + k3)

	# Shot visuals, oldest fading out, one shape per kind. Drawn under the
	# ship. Fade is life / FX_LIFE clamped, so the longer-lived rings hold full
	# strength and then fade over their last FX_LIFE.
	for fx in _fx:
		var kind: int = fx[0]
		var at: Vector2 = fx[1]
		var dir: Vector2 = fx[2]
		var rad: float = fx[3]
		var f: float = clampf(fx[4] / FX_LIFE, 0.0, 1.0)
		var c: Color = fx[5]
		match kind:
			FxKind.RIPPLE:
				_draw_ring(at, rad * (1.0 - f * 0.25), Color(c.r, c.g, c.b, f * 0.85), 1.0 + 2.0 * f)
				_draw_ring(at, rad * (0.7 - f * 0.25), Color(c.r, c.g, c.b, f * 0.45), 1.0)
			FxKind.DASH:
				draw_line(to_iso(at + dir * 8.0), to_iso(at + dir * rad), Color(c.r, c.g, c.b, f * 0.18), 8.0 * f)
				draw_line(to_iso(at + dir * 8.0), to_iso(at + dir * rad), Color(c.r, c.g, c.b, f), 1.0 + 3.0 * f)
			FxKind.BOLT:
				var pts := PackedVector2Array()
				var seg := 6
				var n := Vector2(-dir.y, dir.x).normalized()
				for k in seg + 1:
					var t := float(k) / float(seg)
					var jitter := sin(t * 11.0 + float(k) * 2.3) * 7.0 * (1.0 if k > 0 and k < seg else 0.0)
					pts.append(to_iso(at + dir * t + n * jitter))
				draw_polyline(pts, Color(c.r, c.g, c.b, f * 0.18), 7.0 * f, true)
				draw_polyline(pts, Color(c.r, c.g, c.b, f), 1.0 + 2.0 * f, true)
				draw_polyline(pts, Color(1.8, 2.0, 2.0, f * 0.9), 1.0, true)
			FxKind.BEAM:
				var n2 := Vector2(-dir.y, dir.x)
				var w := BEAM_HALF_WIDTH * f
				var quad := PackedVector2Array([to_iso(at + n2 * w), to_iso(at + dir * rad + n2 * w),
					to_iso(at + dir * rad - n2 * w), to_iso(at - n2 * w)])
				draw_colored_polygon(quad, Color(c.r, c.g, c.b, 0.18 * f))
				for edge in [-1.0, 1.0]:
					draw_line(to_iso(at + n2 * w * edge), to_iso(at + dir * rad + n2 * w * edge),
						Color(c.r, c.g, c.b, f * 0.65), 1.0, true)
				draw_line(to_iso(at), to_iso(at + dir * rad), Color(1.7, 2.1, 2.0, f), 1.0 + 1.5 * f, true)
			FxKind.WEDGE:
				var pts2 := PackedVector2Array([to_iso(at)])
				for k in 13:
					var a := dir.angle() - CONE_HALF_ANGLE + 2.0 * CONE_HALF_ANGLE * float(k) / 12.0
					pts2.append(to_iso(at + Vector2(cos(a), sin(a)) * rad))
				draw_colored_polygon(pts2, Color(c.r, c.g, c.b, 0.10 * f))
				var rim := pts2.slice(1)
				draw_polyline(rim, Color(c.r, c.g, c.b, f * 0.85), 2.0, true)
				for ray in 5:
					var heading := dir.rotated(-CONE_HALF_ANGLE + 2.0 * CONE_HALF_ANGLE * ray / 4.0)
					draw_line(to_iso(at + heading * rad * 0.22), to_iso(at + heading * rad * 0.9),
						Color(c.r, c.g, c.b, f * 0.30), 1.0, true)
			FxKind.PULSE:
				_draw_ring(at, rad * (1.0 - f * 0.25), Color(c.r, c.g, c.b, f * 0.85), 1.0 + 2.0 * f)
				for k in 8:
					var a2 := TAU * float(k) / 8.0
					var sp := Vector2(cos(a2), sin(a2))
					draw_line(to_iso(at + sp * rad * (0.55 - 0.3 * f)), to_iso(at + sp * rad * (0.85 - 0.3 * f)),
						Color(c.r, c.g, c.b, f * 0.7), 1.0)
			FxKind.BLAST:
				_draw_ring(at, rad * (1.0 - f * 0.25), Color(c.r, c.g, c.b, f * 0.85), 1.0 + 2.0 * f)
				for k in 10:
					var a3 := TAU * float(k) / 10.0 + 0.3
					var sp2 := Vector2(cos(a3), sin(a3))
					draw_line(to_iso(at + sp2 * rad * 0.3), to_iso(at + sp2 * rad * (0.5 + 0.5 * (1.0 - f))),
						Color(c.r, c.g, c.b, f * 0.6), 1.0)

	_draw_boss_objectives()
	_draw_telegraphs(view)
	_draw_caches(view, 0.75 + 0.25 * sin(Time.get_ticks_msec() * 0.006))

	# Arrivals. Two phases: rings converging on the destination while glyph
	# columns rain down the isometric vertical, then a shockwave expanding out
	# of it as the body lands. Orange for a mini-boss, violet for ICE.
	for i in enemies.count:
		if _arriving[i] <= 0.0:
			continue
		var ai := to_iso(_rp(enemies, i))
		var is_ice := _is_boss_type(enemies.type_index[i])
		var tint := Color(1.7, 0.5, 2.2) if is_ice else Color(2.0, 0.9, 0.35)
		if _arriving[i] > ARRIVAL_POP:
			# CHARGE. k runs 0 -> 1 across the phase.
			var k: float = 1.0 - (_arriving[i] - ARRIVAL_POP) / ARRIVAL_CHARGE
			var reach: float = 150.0 if is_ice else 100.0
			# The ground decal, growing. This is where it will land, and it is
			# legible for most of a second before anything can hurt you.
			draw_circle(ai, 6.0 + 26.0 * k,
				Color(tint.r, tint.g, tint.b, 0.10 + 0.20 * k))
			# Three rings converging inward, staggered.
			for ring in 3:
				var rk: float = clampf(k * 1.35 - ring * 0.16, 0.0, 1.0)
				if rk <= 0.0:
					continue
				var rad: float = reach * (1.0 - rk) + 12.0
				var pts := PackedVector2Array()
				for step in 25:
					var a2 := TAU * step / 24.0
					pts.append(ai + Vector2(cos(a2), sin(a2) * 0.5) * rad)
				draw_polyline(pts,
					Color(tint.r, tint.g, tint.b, 0.65 * rk), 1.0 + 1.5 * rk)
			# Glyph rain down the screen vertical, seeded off the slot so each
			# arrival looks different but is stable frame to frame.
			for col in 5:
				var ox: float = float((i * 7 + col * 13) % 11 - 5) * 9.0
				var fall: float = fmod(k * 2.2 + float(col) * 0.31, 1.0)
				var y0: float = -120.0 + fall * 120.0
				draw_line(ai + Vector2(ox, y0), ai + Vector2(ox, y0 + 16.0),
					Color(tint.r, tint.g, tint.b, 0.55 * (1.0 - fall)), 2.0)
		else:
			# POP. A shockwave out of the landing point.
			var pk: float = 1.0 - _arriving[i] / ARRIVAL_POP
			var sw := PackedVector2Array()
			var srad: float = 20.0 + 190.0 * pk
			for step2 in 33:
				var a3 := TAU * step2 / 32.0
				sw.append(ai + Vector2(cos(a3), sin(a3) * 0.5) * srad)
			draw_polyline(sw, Color(2.4, 2.3, 2.2, 0.9 * (1.0 - pk)),
				1.0 + 3.0 * (1.0 - pk))
			draw_circle(ai, 34.0 * (1.0 - pk),
				Color(2.4, 2.3, 2.2, 0.5 * (1.0 - pk)))

	# Short, directional impacts. Destruction throws small armor chips;
	# surviving hits throw narrow sparks. The capped pool is presentation only.
	for impact in feel.impacts:
		var left: float = clampf(impact[3] / Feel.IMPACT_LIFE, 0.0, 1.0)
		var travel := 1.0 - left
		var incoming: Vector2 = impact[1]
		var hue: Color = impact[2]
		var shattered: bool = impact[4]
		for chip in (5 if shattered else 3):
			var direction := incoming.rotated((float(chip) - (2.0 if shattered else 1.0)) * 0.65)
			var reach := (32.0 if shattered else 21.0) * travel
			var point := to_iso(impact[0] + direction * (5.0 + reach))
			point.y -= sin(travel * PI) * (9.0 if shattered else 3.0)
			if shattered:
				var size := 1.0 + 1.8 * left
				draw_colored_polygon(PackedVector2Array([point + Vector2(-size, 0),
					point + Vector2(0, -size * 0.6), point + Vector2(size, 0), point + Vector2(0, size)]),
					Color(hue.r, hue.g, hue.b, left))
			else:
				draw_line(point, point - to_iso(direction).normalized() * (2.0 + 5.0 * left),
					Color(1.6, 1.7, 1.3, left), 1.0, true)

	# Damage numbers. ThemeDB.fallback_font ships with the engine and is not a
	# file in this repo, so the no-font-assets rule holds. Drawn in world space
	# under to_iso — they belong to an enemy at a place.
	if _numbers_pref and not feel.numbers.is_empty():
		var nf := ThemeDB.fallback_font
		for nrow in feel.numbers:
			var nf_a: float = clampf(nrow[3] / Feel.NUMBER_LIFE, 0.0, 1.0)
			var nc: Color = nrow[2]
			var nsize := 16 if String(nrow[1]).ends_with("!") else 13
			draw_string(nf, to_iso(nrow[0]), nrow[1],
				HORIZONTAL_ALIGNMENT_CENTER, -1, nsize,
				Color(nc.r, nc.g, nc.b, nf_a))

	# A compact interceptor: twin engine pods, a raised central hull, and a
	# white command core. Projection follows the weapon-facing vector.
	var pf := ThemeDB.fallback_font
	for e in player_draw_list():
		var ps: int = e[0]
		var c: Color = e[1]
		var opacity: float = e[2]
		if transfer_ticks > 36:
			opacity *= clampf(float(transfer_ticks - 36) / 28.0, 0.0, 1.0)
		elif transfer_ticks > 0:
			opacity *= 1.0 - float(transfer_ticks) / 36.0
		var thrust := clampf(player_vel[ps].length() / 180.0, 0.0, 1.0)
		_draw_player_craft(player_render_pos[ps], player_facing[ps], c, opacity,
			thrust * (0.9 + 0.1 * sin(Time.get_ticks_msec() * 0.03)), feel.recoil[ps])
		var tag: String = e[3]
		if tag != "":
			var width := pf.get_string_size(tag, HORIZONTAL_ALIGNMENT_LEFT, -1, 12).x
			draw_string(pf, to_iso(player_render_pos[ps]) + Vector2(-width * 0.5, -27.0),
				tag, HORIZONTAL_ALIGNMENT_LEFT, -1, 12, Color(c.r, c.g, c.b, opacity))

## A ground arc as projected points, from `a0` sweeping `sweep` radians.
func _arc_points(centre: Vector2, radius: float, a0: float, sweep: float,
		segments: int) -> PackedVector2Array:
	var pts := PackedVector2Array()
	for k in segments + 1:
		pts.append(to_iso(centre
			+ DetMath.unit(a0 + sweep * float(k) / float(segments)) * radius))
	return pts

## World-space warnings and objective progress, culled to the view.
func _draw_telegraphs(view: Rect2) -> void:
	var near := view.grow(320.0)
	var march := fmod(float(Time.get_ticks_msec()) * 0.06, 22.0)
	var charger := EnemyTable.Behaviour.CHARGER
	for i in enemies.count:
		var ti := enemies.type_index[i]
		if _arriving[i] > 0.0 or _submerged[i] != 0 or not near.has_point(enemies.pos[i]):
			continue
		if _enemy_behaviour[ti] == charger and _ai_phase[i] == CH_WINDUP:
			# The lane the dash will take, as far as it will carry. A charger
			# locks its heading as it commits, so until then it follows its target.
			var origin := _rp(enemies, i)
			var target := _enemy_target[i]
			var toward := player_render_pos[target] - origin if target >= 0 else _ai_aim[i]
			if toward.length_squared() < 0.01:
				continue
			var forward := toward.normalized()
			var reach := _enemy_speed[ti] * CHARGE_SPEED * CHARGE_DASH
			var tell := clampf(1.0 - _ai_timer[i] / CHARGE_WINDUP, 0.0, 1.0)
			var at := 18.0 + march
			while at < reach:
				draw_line(to_iso(origin + forward * at),
					to_iso(origin + forward * minf(at + 12.0, reach)),
					Color(2.2, 0.3, 0.25, 0.35 + 0.55 * tell), 1.5 + tell, true)
				at += 22.0
		elif enemy_types[ti].id == &"kernel_panic" \
				and _ai_aim[i].x > 0.0 and _ai_aim[i].x <= 1.0:
			# Growing outward as the pulse nears. A warning, not a range: the
			# pulse reaches everything with line of sight.
			var charge := 1.0 - _ai_aim[i].x
			draw_polyline(_arc_points(_rp(enemies, i), 28.0 + 100.0 * charge, 0.0, TAU, 36),
				Color(2.2, 0.35, 0.3, 0.35 + 0.55 * charge), 1.5 + 2.0 * charge, true)
	for entry in _skill_rings:
		var s: int = entry[0]
		var left: float = entry[1] / SKILL_RING_LIFE
		draw_polyline(_arc_points(player_render_pos[s], 20.0 + 80.0 * (1.0 - left), 0.0, TAU, 32),
			Color(slot_hue(s), left), 1.0 + 2.5 * left, true)
	if phase != Phase.FIGHTING:
		return
	if subnet == 1 and director.boss_spawned:
		for k in terrain.spire_points.size():
			if _spire_captured[k] == 0:
				_draw_pad_progress(near, terrain.spire_points[k], SENTINEL_CAPTURE_RADIUS,
					_spire_progress[k] / SENTINEL_CAPTURE_TIME, Color(0.45, 1.6, 2.1))
	if ops_state == 1 and not director.boss_spawned:
		_draw_pad_progress(near, ops_pos, OPS_RADIUS, ops_progress / 12.0,
			Color(0.45, 1.9, 1.9))

func _draw_pad_progress(view: Rect2, at: Vector2, radius: float, done: float,
		colour: Color) -> void:
	var f := clampf(done, 0.0, 1.0)
	if f <= 0.0 or not view.has_point(at):
		return
	draw_polyline(_arc_points(at, radius + 7.0, -PI * 0.5, TAU * f,
		maxi(2, int(48.0 * f))), colour, 4.0, true)

## The clarity canvas: nothing the swarm walks over may hide these.
func _draw_clarity() -> void:
	var view := _visible_world_rect().grow(48.0)
	# Hostile fire: a red and white ring round a hot core, with a tail pointing
	# back along its flight.
	for i in hostiles.count:
		var world := _rp(hostiles, i)
		if not view.has_point(world):
			continue
		var hpos := to_iso(world)
		var tail := to_iso(hostiles.vel[i]).normalized()
		_clarity.draw_line(hpos - tail * 20.0, hpos - tail * 8.0,
			Color(1.9, 0.3, 0.25, 0.35), 2.0, true)
		_clarity.draw_line(hpos - tail * 13.0, hpos, Color(2.0, 0.35, 0.3, 0.8), 3.0, true)
		_clarity.draw_circle(hpos, 6.5, Color(0.12, 0.0, 0.02, 0.8))
		_clarity.draw_arc(hpos, 8.0, 0.0, TAU, 14, Color(2.3, 0.25, 0.2), 2.0, true)
		_clarity.draw_arc(hpos, 5.5, 0.0, TAU, 12, Color(2.3, 2.2, 2.1), 1.2, true)
		_clarity.draw_circle(hpos, 2.0, Color(2.2, 1.5, 1.3))
	if slot_state[local_slot] != SlotState.LIVE or transfer_ticks > 0:
		return
	var at := player_render_pos[local_slot]
	var hue := slot_hue(local_slot)
	# The hitbox, true to size, and a chevron where the weapons point.
	_clarity.draw_polyline(_arc_points(at, PLAYER_RADIUS, 0.0, TAU, 24),
		Color(hue, 0.55), 1.0, true)
	var facing := player_facing[local_slot]
	var side := Vector2(-facing.y, facing.x)
	_clarity.draw_polyline(PackedVector2Array([to_iso(at + facing * 27.0 + side * 6.0),
		to_iso(at + facing * 34.0), to_iso(at + facing * 27.0 - side * 6.0)]),
		Color(hue, 0.8), 1.5, true)
	# Skill: the arc refills clockwise, then one bright ring says it is ready.
	var cd := _skill_cd[local_slot]
	if cd > 0.0:
		var filled := clampf(1.0 - cd / maxf(skill_cd_max(local_slot), 0.001), 0.0, 1.0)
		_clarity.draw_polyline(_arc_points(at, 21.0, -PI * 0.5, TAU * filled,
			maxi(2, int(32.0 * filled))), Color(0.5, 1.5, 1.9, 0.6), 2.0, true)
	if _skill_ready_pulse > 0.0:
		var p := _skill_ready_pulse / SKILL_READY_PULSE
		_clarity.draw_polyline(_arc_points(at, 21.0 + 18.0 * (1.0 - p), 0.0, TAU, 32),
			Color(1.6, 2.3, 2.3, p), 1.0 + 2.5 * p, true)
	# Where the recent hits came from.
	for entry in _hit_arcs:
		var left: float = entry[1] / HIT_ARC_LIFE
		_clarity.draw_polyline(
			_arc_points(at, 40.0, DetMath.angle(entry[0]) - 0.45, 0.9, 10),
			Color(2.3, 0.4, 0.3, left), 2.0 + 3.0 * left, true)

## Drawing only; local hull coordinates are forward/side in world space.
func _craft_polygon(at: Vector2, facing: Vector2, shape: PackedVector2Array,
		lift: float = 0.0) -> PackedVector2Array:
	var pts := PackedVector2Array()
	var side := Vector2(-facing.y, facing.x)
	for p in shape:
		pts.append(to_iso(at + facing * p.x + side * p.y) + Vector2(0.0, -lift))
	return pts

func _draw_player_craft(at: Vector2, facing: Vector2, c: Color, opacity: float,
		thrust: float, recoil: float = 0.0) -> void:
	var muzzle_at := at
	at -= facing * recoil * 2.5
	var hull := PackedVector2Array([Vector2(17, 0), Vector2(2, 7),
		Vector2(-12, 5), Vector2(-9, 0), Vector2(-12, -5), Vector2(2, -7)])
	var shadow := _craft_polygon(at, facing, hull, -3.0)
	draw_colored_polygon(shadow, Color(0.005, 0.012, 0.02, 0.75 * opacity))
	for side in [-1.0, 1.0]:
		var pod := PackedVector2Array([Vector2(5, side * 8), Vector2(-8, side * 13),
			Vector2(-15, side * 11), Vector2(-12, side * 6)])
		var pts := _craft_polygon(at, facing, pod, 2.0)
		draw_colored_polygon(pts, Color(c.r * 0.16, c.g * 0.16, c.b * 0.16, opacity))
		pts.append(pts[0])
		draw_polyline(pts, Color(c.r * 0.75, c.g * 0.75, c.b * 0.75, opacity), 1.1, true)
		var exhaust := _craft_polygon(at, facing, PackedVector2Array([
			Vector2(-13, side * 7), Vector2(-19 - 12 * thrust, side * 9),
			Vector2(-14, side * 11)]), 2.0)
		draw_colored_polygon(exhaust, Color(c.r, c.g, c.b, (0.25 + thrust * 0.5) * opacity))
	var body := _craft_polygon(at, facing, hull, 4.0)
	draw_colored_polygon(body, Color(0.035, 0.09, 0.10, opacity))
	body.append(body[0])
	draw_polyline(body, Color(c.r, c.g, c.b, opacity), 1.6, true)
	var spine := _craft_polygon(at, facing, PackedVector2Array([
		Vector2(15, 0), Vector2(-7, 0), Vector2(-11, 4)]), 4.0)
	draw_polyline(spine, Color(c.r * 0.5, c.g * 0.5, c.b * 0.5, opacity), 1.0, true)
	var core := _craft_polygon(at, facing, PackedVector2Array([
		Vector2(7, 0), Vector2(0, 3), Vector2(-4, 0), Vector2(0, -3)]), 4.0)
	draw_colored_polygon(core, Color(1.7, 2.0, 1.9, opacity))
	if recoil > 0.0:
		var muzzle := _craft_polygon(muzzle_at, facing, PackedVector2Array([
			Vector2(17, -2), Vector2(23 + recoil * 6, 0), Vector2(17, 2)]), 4.0)
		draw_colored_polygon(muzzle, Color(1.8, 2.0, 1.5, recoil * opacity))

func _draw_ring(centre: Vector2, radius: float, colour: Color, width: float) -> void:
	var pts := PackedVector2Array()
	for k in 33:
		var a := TAU * k / 32.0
		pts.append(to_iso(centre + Vector2(cos(a), sin(a)) * radius))
	draw_polyline(pts, colour, width)

func _draw_caches(view: Rect2, pulse: float) -> void:
	var cull := view.grow(64.0)
	var cn := mini(caches.cache_count, ArenaCaches.MAX_CACHES)
	for i in cn:
		if caches.cache_alive[i] == 0:
			continue
		var wp := caches.cache_pos[i]
		if not cull.has_point(wp):
			continue
		var p := to_iso(wp)
		var col := Color(0.35, 1.65, 1.25)
		draw_rect(Rect2(p - Vector2(12, 16), Vector2(24, 22)), Color(0.025, 0.07, 0.08, 0.95))
		draw_rect(Rect2(p - Vector2(12, 16), Vector2(24, 22)), col, false, 1.8)
		draw_line(p + Vector2(-8, -10), p + Vector2(8, -10), Color(col, 0.75), 1.5)
		draw_line(p + Vector2(-8, -4), p + Vector2(8, -4), Color(col, 0.75), 1.5)
		var frac := clampf(caches.cache_hp[i] / maxf(caches.cache_max_hp[i], 1.0), 0.0, 1.0)
		draw_rect(Rect2(p + Vector2(-13, -22), Vector2(26, 3)), Color(0.04, 0.1, 0.12))
		draw_rect(Rect2(p + Vector2(-13, -22), Vector2(26.0 * frac, 3)), col)
	var pn := mini(caches.pickup_count, ArenaCaches.MAX_PICKUPS)
	for i in pn:
		if caches.pickup_alive[i] == 0:
			continue
		var wp := caches.pickup_pos[i]
		if not cull.has_point(wp):
			continue
		var p := to_iso(wp)
		var col := Color(2.0, 1.65, 0.35)
		match int(caches.pickup_kind[i]):
			ArenaCaches.DropKind.REPAIR:
				col = Color(0.35, 2.0, 0.75)
			ArenaCaches.DropKind.MAGNET:
				col = Color(0.75, 1.35, 2.2)
			ArenaCaches.DropKind.EMP:
				col = Color(0.35, 1.9, 2.2)
			ArenaCaches.DropKind.SALVAGE:
				col = Color(2.0, 1.65, 0.35)
		_draw_ring(wp, 12.0 + 4.0 * pulse, Color(col, 0.65), 1.5)
		var sz := 6.5 + 1.5 * pulse
		draw_colored_polygon(PackedVector2Array([
			p + Vector2(0, -sz), p + Vector2(sz, 0),
			p + Vector2(0, sz), p + Vector2(-sz, 0)]), col)
	var chn := mini(caches.chest_count, ArenaCaches.MAX_CHESTS)
	for i in chn:
		if caches.chest_alive[i] == 0:
			continue
		var wp := caches.chest_pos[i]
		if not cull.has_point(wp):
			continue
		var p := to_iso(wp)
		var gold := Color(2.1, 1.65, 0.35)
		_draw_ring(wp, 22.0 + 6.0 * pulse, Color(gold, 0.85), 2.2)
		draw_rect(Rect2(p - Vector2(14, 14), Vector2(28, 20)), Color(0.12, 0.09, 0.02, 0.95))
		draw_rect(Rect2(p - Vector2(14, 14), Vector2(28, 20)), gold, false, 2.2)
		draw_line(p + Vector2(-14, -5), p + Vector2(14, -5), gold, 1.8)
		draw_rect(Rect2(p - Vector2(3, 8), Vector2(6, 7)), gold)

# ========================================================== state manifest ===
#
# ONE declaration of what the simulation IS, with explicit consumers. Every
# entry is [object_key, property, flags, slice_key, covers]:
#   object_key  which object holds it — see _manifest_object()
#   property    a var name, or "@name" for a DERIVED primitive built by
#               _derived_get / applied by _derived_set
#   flags       SNAPSHOT (serialize/restore visit it), HASH (_state_hash visits
#               it), VARLEN (a packed array whose length is not fixed)
#   slice_key   "" for the whole value, or a population key: the array is
#               sliced to that population's count for BOTH snapshot and hash,
#               never the full capacity — a restored peer's tails hold its own
#               pre-restore garbage
#   covers      the source vars a derived entry stands in for, so the
#               structural suite can prove every var is classified exactly once
#
# NOT_IN_MANIFEST names every var in the nine simulation files that is NOT
# carried, each with the rule that reconstructs it. test_manifest parses those
# files and fails on a var that is in neither list, or in both.
#
# Snapshots are PRIMITIVES ONLY and decode with bytes_to_var, never
# bytes_to_var_with_objects. restore_state is TRANSACTIONAL: it validates every
# field — type, fixed size, slice length, count range, enum value — before it
# writes a single one, and a payload past SNAPSHOT_MAX is refused before any
# allocation.

const SNAPSHOT := 1
const HASH := 2
const VARLEN := 4
const SH := SNAPSHOT | HASH

var STATE_FIELDS: Array = []
var NOT_IN_MANIFEST: Dictionary = {}

## Which source file each object key's vars live in, for the structural suite.
const MANIFEST_FILES := {
	"run": "run", "rng_route": "run", "rng_sim": "run", "rng_block": "run",
	"rng_card0": "run", "rng_card1": "run", "rng_card2": "run", "rng_card3": "run",
	"enemies": "population", "projectiles": "population", "shards": "population",
	"botnet": "population", "hostiles": "population",
	"terrain": "terrain", "blocks": "blocks", "caches": "caches", "offers": "offer_manager",
	"director": "director", "director_rng": "director",
	"flow0": "flow_field", "flow1": "flow_field", "flow2": "flow_field",
	"flow3": "flow_field", "lockstep": "lockstep",
}

func _build_manifest() -> void:
	var f: Array = []
	for prop in ["_sentinel_spires_left", "_sentinel_exposed", "_spire_progress", "_spire_captured",
			"_worm_regens_left", "_worm_regen_timer", "_worm_boss_hit_this_interval", "_root_cause_phase"]:
		f.append(["run", prop, SH, "", []])
	for prop in ["ops_state", "ops_pos", "ops_start", "ops_end", "ops_progress",
			"ops_pulse", "ops_alarm", "route_active", "route_pending", "route_votes",
			"route_candidates", "route_voters", "route_selected", "transfer_ticks", "room_claimed"]:
		f.append(["run", prop, SH, "", []])
	f.append(["rng_route", "state", SH, "", ["_route_rng"]])
	# --- populations: sliced to count -----------------------------------------
	for pk in ["enemies", "projectiles", "shards", "botnet", "hostiles"]:
		f.append([pk, "count", SH, "", []])
		f.append([pk, "_next_generation", SH, "", []])
		for prop in ["pos", "prev_pos", "vel", "force", "integrity", "corruption",
				"type_index", "radius", "generation", "state"]:
			f.append([pk, prop, SH, pk, []])
	# --- per-entity parallel arrays on the run --------------------------------
	# _hit_flash is NOT here: it is presentation (a white hit-flash, read only
	# by _draw), decayed in _age_fx under _present with the VARIABLE frame delta,
	# so it decays by wall-clock time and differs across peers. Hashing it made
	# every co-op session desync the moment two peers' frame timing drifted —
	# see NOT_IN_MANIFEST. It stays a per-enemy parallel array (relocated on
	# despawn, reset on spawn) purely so the flash tracks the right enemy.
	for prop in ["_worm_id", "_worm_seg", "_spawn_hp", "_slow_left", "_slow_factor",
			"_knock", "_split_gen", "_rewarded", "_arriving",
			"_submerged", "_ai_phase", "_ai_timer", "_ai_aim"]:
		f.append(["run", prop, SH, "enemies", []])
	for prop in ["_proj_owner", "_proj_pierce", "_proj_last", "_proj_dist_left",
			"_proj_target", "_proj_target_gen", "_proj_reacquire", "_mine_left",
			"_orbit_left", "_orbit_phase"]:
		f.append(["run", prop, SH, "projectiles", []])
	for prop in ["_botnet_ratio", "_botnet_life"]:
		f.append(["run", prop, SH, "botnet", []])
	f.append(["run", "_hostile_life", SH, "hostiles", []])
	# --- worms, players, builds, offers --------------------------------------
	f.append(["run", "@worms", SH | VARLEN, "", ["_worm_trail", "_worm_cursor"]])
	f.append(["run", "_next_worm_id", SH, "", []])
	for prop in ["slot_state", "player_pos", "player_prev_pos", "player_vel",
			"player_facing", "player_health", "player_iframe", "player_shield",
			"_parked_health", "_low_armed", "_zone_slow_player", "kills", "flips",
			"inputs", "aims", "_skill_cd", "_skill_active", "_skill_dir",
			"_virus_aura_acc", "_flags"]:
		f.append(["run", prop, SH, "", []])
	f.append(["run", "@loadouts", SH, "", ["loadouts"]])
	f.append(["offers", "seq", SH, "", []])
	f.append(["offers", "@offers", SH | VARLEN, "", ["open", "queue"]])
	f.append(["offers", "round_open", SH, "", []])
	f.append(["offers", "rerolls_left", SH, "", []])
	f.append(["offers", "banishes_left", SH, "", []])
	f.append(["offers", "banished", SH, "", []])
	f.append(["run", "@banked", SH, "", ["_banked"]])
	f.append(["run", "@trigger_fires", SH | VARLEN, "", ["_trigger_fires"]])
	for prop in ["_fire_acc", "_fire_cd", "_ward_left", "_shield_left",
			"_zone_flips", "_zone_recharge"]:
		f.append(["run", prop, SH | (VARLEN if prop.begins_with("_zone_") else 0), "", []])
	# --- run scalars -----------------------------------------------------------
	for prop in ["tick", "level", "xp", "_xp_rem", "xp_needed", "pending_levels",
			"paused", "hitstop_ticks", "phase", "won", "subnet", "salvage",
			"_spawned_before", "collapse_left", "_corridor_collapse_ticks",
			"_steer_phase", "_cycle_cursor", "_magnet_slot", "_magnet_timer"]:
		f.append(["run", prop, SH, "", []])
	# --- terrain, blocks, caches, director, flow fields, streams ---------------
	f.append(["terrain", "current", SH, "", []])
	f.append(["terrain", "room_unlocked", SH, "", []])
	f.append(["terrain", "_collapse_idx", SH, "", []])
	f.append(["terrain", "@gate_open", SH, "", []])
	for prop in ["_tz_pos", "_tz_r2", "_tz_kind", "_tz_left"]:
		f.append(["terrain", prop, SH | VARLEN, "", []])
	for prop in ["alive", "pos", "progress", "elapsed", "next_at"]:
		f.append(["blocks", prop, SH, "", []])
	f.append(["caches", "@caches", SH, "", [
		"cache_pos", "cache_hp", "cache_max_hp", "cache_alive", "cache_drop", "cache_count",
		"pickup_pos", "pickup_kind", "pickup_life", "pickup_alive", "pickup_count",
		"chest_pos", "chest_subnet", "chest_alive", "chest_count"]])
	for prop in ["elapsed", "spawned", "dropped", "boss_spawned", "ring_done",
			"stampede_done", "courier_done", "miniboss_fired", "rate_mult"]:
		f.append(["director", prop, SH, "", []])
	f.append(["director", "@milli", SH | VARLEN, "", ["_milli"]])
	f.append(["director_rng", "state", SH, "", ["rng"]])
	for s in SessionRules.MAX_PLAYERS:
		var fk := "flow%d" % s
		f.append([fk, "_dist", SH | VARLEN, "", []])
		for prop in ["_ox", "_oy", "_centre", "_ready"]:
			f.append([fk, prop, SH, "", []])
	f.append(["rng_sim", "state", SH, "", ["_rng"]])
	f.append(["rng_block", "state", SH, "", ["_block_rng"]])
	for s in SessionRules.MAX_PLAYERS:
		f.append(["rng_card%d" % s, "state", SH, "", ["_card_rng"]])
	# --- the ring window: recovery continuity only, never hashed --------------
	f.append(["lockstep", "@ring", SNAPSHOT | VARLEN, "",
		["_moves", "_aims", "_cards", "_targets", "_offers", "_flags", "_tick_tag", "_have"]])
	STATE_FIELDS = f

	NOT_IN_MANIFEST = {
		"run": {
			"_chase_jostling": "presentation: emission edges only, cleared on restore",
			"_flank_arcing": "presentation: emission edges only, cleared on restore",
			"_boss_row": "derived: EnemyTable.boss_index(subnet), refreshed on restore",
			"_worm_boss_regen_flash": "presentation: frame-aged; cleared on restore",
			"enemies": "container; its fields are listed by population key",
			"projectiles": "container", "shards": "container", "botnet": "container",
			"hostiles": "container", "grid": "container; rebuilt before first read",
			"terrain": "container", "blocks": "container", "caches": "container; its fields are carried by @caches",
			"offers": "state carried by OfferManager in STATE_FIELDS", "queue": "container",
			"turbo_mode": "immutable descriptor configuration",
			"security_level": "immutable descriptor configuration",
			"_exploit_dmg": "presentation-only end-screen telemetry",
			"_exploit_kills": "presentation-only end-screen telemetry",
			"_exploit_flips": "presentation-only end-screen telemetry",
			"_courier_index": "constant",
			"director": "container", "lockstep": "container",
			"_flow": "container; each field is listed under flowN",
			"_enemy_target": "scratch: decided in _behave before any read each tick",
			"_live_pos": "per-tick cache packed in _step2_integrate",
			"_live_of": "per-tick cache packed in _step2_integrate",
			"_execute_by_exploit": "derived: _rebuild_execute_table on recompile",
			"_homing_sin": "derived: _rebuild_execute_table on recompile",
			"_homing_cos": "derived: _rebuild_execute_table on recompile",
			"_is_miniboss_type": "constant per enemy type",
			"_execute_immune_type": "constant per enemy type",
			"_pending_fusions": "presentation: derived from offers.open by _emit_local_offer",
			"_stalled_ticks": "transport liveness, local",
			"_stalled_total": "diagnostics: counted above the guard, never read by it",
			"_stall_slots": "diagnostics: attributed above the guard, never read by it",
			"_netlog": "diagnostics: reports the tick, never read by it",
			"_local_choice": "local staged input, not yet a record",
			"_skill_pressed_local": "local latched skill input, cleared on submit",
			"_rec_moves": "take buffer", "_rec_aims": "take buffer", "_rec_cards": "take buffer",
			"_rec_targets": "take buffer", "_rec_offers": "take buffer", "_rec_flags": "take buffer",
			"_modules": "constant table cache", "_module_index": "constant",
			"_recipes": "constant table cache", "_recipe_index": "constant",
			"_tracer_index": "constant",
			"_target_slot": "scratch: set at the top of _behave",
			"_hit_weight": "constant per enemy type",
			"_no_grid": "rebuilt whole in _step3_rebuild before the grid reads it",
			"_pending_splits": "filled and drained within one tick",
			"_fork_bomb_index": "constant", "_packet_filter_index": "constant",
			"player_render_pos": "presentation", "_alpha": "presentation",
			"_sheet": "derived from descriptor counters and program",
			"alive": "derived: _any_live() after restore",
			"_route": "local presentation; recomputed from player_pos[local_slot]",
			"_route_cell": "local presentation; reset so the route recomputes",
			"feel": "presentation", "_shake_pref": "preference",
			"_numbers_pref": "preference", "_falling": "presentation",
			"_hit_flash": "presentation: a per-enemy white hit-flash, read only by _draw and decayed in _age_fx under _present with the variable frame delta — must never be hashed or snapshotted",
			"_beam_hits": "beam selection scratch, presentation-free but never carried",
			"_beam_keys": "beam selection scratch",
			"_vignette": "presentation", "_fx": "presentation",
			"_aim_mode_pref": "preference: shapes only the record this peer stages",
			"_flash_pref": "preference", "_ally_fx_pref": "preference",
			"sandbox_mode": "solo Test Bench configuration; a session refuses it",
			"_sandbox": "solo Test Bench bookkeeping; never snapshotted or hashed",
			"_hit_arcs": "presentation: frame-aged in _present",
			"_skill_rings": "presentation: frame-aged in _present",
			"_skill_ready_pulse": "presentation: frame-aged in _present",
			"_skill_was_cooling": "presentation: ready-pulse edge latch",
			"_clarity": "presentation",
			"_order": "rebuilt whole in _depth_sort",
			"_band_count": "scratch for _depth_sort",
			"thresholds": "derived: _refresh_thresholds from subnet",
			"enemy_types": "constant", "resolved": "derived: _recompile on restore",
			"_enemy_speed": "constant", "_enemy_behaviour": "constant",
			"_enemy_color": "constant", "_enemy_shaded_color": "constant",
			"_enemy_glyph": "constant", "_enemy_contact_dmg": "constant",
			"_merge_head": "scratch", "_merge_next": "scratch",
			"_merge_cx": "scratch", "_merge_cy": "scratch",
			"_merge_touched": "scratch", "_merge_elig": "scratch",
			"_shard_mm_pos": "presentation", "_shard_mm_tier": "presentation",
			"_shard_mm_count": "presentation",
			"_buf": "scratch", "_counts": "scratch", "_pos_arrays": "scratch",
			"_skips": "scratch", "_unlocked": "derived from the descriptor counters",
			"input_override": "test seam", "aim_override": "test seam", "skill_override": "test seam",
			"_program": "derived from immutable descriptor roster",
			"_mouse_iso": "local presentation: the cursor",
			"_mouse_aim_left": "local presentation: mouse aim countdown",
			"external_drive": "test seam", "inputs": "",
			"_mm_enemy": "presentation", "_mm_proj": "presentation",
			"_mm_shard": "presentation", "_mm_botnet": "presentation",
			"_camera": "presentation", "_session": "immutable descriptor",
			"_world_env": "presentation: background colour follows the terrain's subnet",
			"view_slot": "presentation: the slot this screen looks through",
			"_spectate": "presentation: the chosen spectate target",
			"_transport": "the network, polled above the guard; never simulation",
			"_pending_park": "host bookkeeping above the guard; the ABSENT tick it names is the state",
			"_pending_absent": "roster change keyed by tick, applied above the guard",
			"_pending_present": "roster change keyed by tick, applied above the guard; a returnee's buffered PRESENT",
			"_pending_hello": "host: reconnects awaiting a boundary; transport, never simulation",
			"_reconnect_attempts": "client link retry count; transport, never simulation",
			"_reconnect_frames": "client link retry frame count; transport, never simulation",
			"last_snapshot": "host: the bytes it last serialised; the wire, never simulation",
			"last_snapshot_tick": "host: the boundary of last_snapshot; the wire, never simulation",
			"local_slot": "this process's identity", "_players": "immutable roster size",
			"pickup_radius": "derived from the descriptor counters",
			"user_paused": "local overlay",
			"STATE_FIELDS": "the manifest itself", "NOT_IN_MANIFEST": "the manifest itself",
		},
		"population": {"capacity": "constant"},
		"terrain": {
			"origin": "immutable: Terrain.plan from the seed", "size": "immutable",
			"w": "immutable", "h": "immutable", "solid": "derived from descriptor seed, subnet, route and room_unlocked",
			"zone": "derived from subnet generation", "zone_rect": "derived from subnet generation", "rects": "derived from subnet generation",
			"arenas": "derived from subnet seed",
			"subnet_number": "derived from run.subnet", "layout_id": "derived from route_active",
			"room_rect": "derived from subnet generation", "room_link": "derived from subnet generation",
			"generation_error": "generation diagnostic",
			"spire_points": "derived: generation-time capture anchors",
			"_spawners": "immutable: reserved entry positions derived during generate",
			"gates": "immutable layout; open flags carried by @gate_open",
			"_blocks": "derived from gate state: set_gate_open_flags rebuilds",
			"_has_blocks": "derived from _blocks", "_bx0": "derived from _blocks",
			"_by0": "derived from _blocks", "_bx1": "derived from _blocks",
			"_by1": "derived from _blocks",
			"dist_from_gate": "derived: restore_collapse when CLEARED",
			"max_dist": "derived", "voided": "derived: restore_collapse voids the prefix",
			"_collapse_order": "derived", "_collapse_dist": "derived",
			"corridor_collapse_len": "derived",
			"just_voided": "filled and drained within one tick",
		},
		"blocks": {},
		"caches": {},
		"offer_manager": {},
		"director": {"waves": "constant"},
		"flow_field": {"_queue": "scratch"},
		"grid": {
			"cell_size": "rebuilt before first read", "_inv_cell": "constant",
			"_enemies_only": "rebuilt", "_cols": "rebuilt",
			"_rows": "rebuilt", "_ncells": "rebuilt", "_origin": "rebuilt",
			"_max_cols": "constant", "_max_rows": "constant", "_max_cells": "constant",
			"_cell_start": "rebuilt", "_cell_count": "rebuilt", "_cursor": "rebuilt",
			"_touched": "rebuilt", "_touched_n": "rebuilt", "_items": "rebuilt",
			"_item_pos": "rebuilt", "_item_mask": "rebuilt", "_item_cell": "rebuilt",
		},
		"hit_queue": {
			"kind": "begin_tick before first read", "source_exploit": "begin_tick",
			"target": "begin_tick", "target_generation": "begin_tick",
			"amount": "begin_tick", "count": "begin_tick",
			"dropped": "diagnostic counter, local", "_capacity": "constant",
			"drained_events": "per-tick diagnostic; never carried",
			"adjudication": "begin_tick", "outcome": "begin_tick",
			"killer_exploit": "begin_tick", "flipper_exploit": "begin_tick",
			"hit_exploit": "per pass", "hit_target": "per pass", "hit_count": "per pass",
			"execute_best": "per pass", "execute_by": "per pass",
			"_marked_ids": "per pass", "_marked_n": "per pass",
			"_exec_ids": "per pass", "_exec_n": "per pass",
			"resolved_ids": "per pass", "resolved_count": "per pass",
		},
		"lockstep": {
			"executed": "set from the snapshot label: after_tick + 1",
			"delay": "immutable descriptor", "_required": "derived: _sync_ring_roster",
			"_present_mask": "derived: _sync_ring_roster",
			"_live_mask": "derived: _sync_ring_roster", "_players": "constant",
			"_checksums": "arrival state: peer reports, never simulation",
			"_first_desync_tick": "derived from _checksums",
		},
	}
	# `inputs` IS carried; the empty reason above is a guard against listing it
	# twice by accident and is removed here.
	(NOT_IN_MANIFEST["run"] as Dictionary).erase("inputs")

func _manifest_object(key: String) -> Variant:
	match key:
		"run": return self
		"enemies": return enemies
		"projectiles": return projectiles
		"shards": return shards
		"botnet": return botnet
		"hostiles": return hostiles
		"terrain": return terrain
		"blocks": return blocks
		"caches": return caches
		"offers": return offers
		"director": return director
		"director_rng": return director.rng
		"lockstep": return lockstep
		"rng_route": return _route_rng
		"rng_sim": return _rng
		"rng_block": return _block_rng
	if key.begins_with("rng_card"):
		return _card_rng[int(key.substr(8))]
	if key.begins_with("flow"):
		return _flow[int(key.substr(4))]
	return null

func _population_of(key: String) -> Population:
	return _manifest_object(key) as Population

## The value an entry carries right now: the property, or the derived primitive,
## sliced to its population's count where the entry says so.
func _manifest_get(entry: Array) -> Variant:
	var obj = _manifest_object(entry[0])
	var prop: String = entry[1]
	var v = _derived_get(entry[0], prop) if prop.begins_with("@") else obj.get(prop)
	var slice_key: String = entry[3]
	if slice_key != "":
		var n := _population_of(slice_key).count
		v = v.slice(0, n)
	return v

# ------------------------------------------------------ derived primitives ---

func _derived_get(key: String, prop: String) -> Variant:
	match prop:
		"@worms":
			var ids := PackedInt32Array()
			for id in _worm_trail.keys():
				ids.append(int(id))
			ids.sort()
			var cursors := PackedInt32Array()
			var trails := PackedVector2Array()
			for id in ids:
				cursors.append(int(_worm_cursor[id]))
				trails.append_array(_worm_trail[id])
			return [ids, cursors, trails]
		"@loadouts":
			var stride := GID_STRIDE * Exploit.SLOT_COUNT
			var codes := PackedInt32Array(); codes.resize(SessionRules.MAX_PLAYERS * stride)
			codes.fill(-1)
			var ranks := PackedInt32Array(); ranks.resize(codes.size())
			var fused := PackedByteArray(); fused.resize(SessionRules.MAX_PLAYERS * GID_STRIDE)
			for s in SessionRules.MAX_PLAYERS:
				var lo: Loadout = loadouts[s]
				if lo == null:
					continue
				for e in mini(lo.exploits.size(), GID_STRIDE):
					var ex: Exploit = lo.exploits[e]
					fused[s * GID_STRIDE + e] = 1 if ex.head_is_fused() else 0
					for si in Exploit.SLOT_COUNT:
						var em: EquippedModule = ex.at(si)
						if em == null:
							continue
						var k := s * stride + e * Exploit.SLOT_COUNT + si
						codes[k] = _encode_card(em.module)
						ranks[k] = int(em.rank)
			return [codes, ranks, fused]
		"@offers":
			return offers.encode_rows()
		"@caches":
			return caches.to_dict()
		"@banked":
			var n := SessionRules.MAX_PLAYERS
			var bs := PackedInt32Array(); bs.resize(n)
			var bk := PackedInt32Array(); bk.resize(n)
			var bf := PackedInt32Array(); bf.resize(n)
			for s in n:
				var b: Dictionary = _banked[s]
				bs[s] = int(b[&"salvage"]); bk[s] = int(b[&"kills"]); bf[s] = int(b[&"flips"])
			return [bs, bk, bf]
		"@trigger_fires":
			var keys := PackedInt32Array()
			for k in _trigger_fires.keys():
				keys.append(int(k))
			keys.sort()
			var vals := PackedInt32Array()
			for k in keys:
				vals.append(int(_trigger_fires[k]))
			return [keys, vals]
		"@gate_open":
			return terrain.gate_open_flags()
		"@milli":
			var out := PackedInt32Array()
			for m in director._milli:
				out.append(int(m))
			return out
		"@ring":
			return lockstep.snapshot_window(tick)
	return null

func _derived_set(key: String, prop: String, v) -> void:
	match prop:
		"@worms":
			_worm_trail.clear()
			_worm_cursor.clear()
			var ids: PackedInt32Array = v[0]
			var cursors: PackedInt32Array = v[1]
			var trails: PackedVector2Array = v[2]
			for k in ids.size():
				_worm_cursor[ids[k]] = cursors[k]
				_worm_trail[ids[k]] = trails.slice(k * WORM_TRAIL_LEN, (k + 1) * WORM_TRAIL_LEN)
		"@loadouts":
			var stride := GID_STRIDE * Exploit.SLOT_COUNT
			var codes: PackedInt32Array = v[0]
			var ranks: PackedInt32Array = v[1]
			for s in SessionRules.MAX_PLAYERS:
				var lo: Loadout = loadouts[s]
				if lo == null:
					continue
				var exploits := []
				var last := -1
				for e in GID_STRIDE:
					var ex := Exploit.new()
					var any := false
					for si in Exploit.SLOT_COUNT:
						var k := s * stride + e * Exploit.SLOT_COUNT + si
						var m := _decode_card(codes[k])
						if m == null:
							continue
						var em := EquippedModule.new(m)
						em.rank = ranks[k]
						ex.set_at(si, em)
						any = true
					exploits.append(ex)
					if any:
						last = e
				lo.exploits = exploits.slice(0, last + 1)
		"@offers":
			offers.decode_rows(v)
		"@caches":
			caches.from_dict(v)
		"@banked":
			for s in SessionRules.MAX_PLAYERS:
				_banked[s] = {&"salvage": v[0][s], &"kills": v[1][s], &"flips": v[2][s]}
		"@trigger_fires":
			_trigger_fires.clear()
			var keys: PackedInt32Array = v[0]
			var vals: PackedInt32Array = v[1]
			for k in keys.size():
				_trigger_fires[keys[k]] = vals[k]
		"@gate_open":
			terrain.set_gate_open_flags(v)
		"@milli":
			var out := []
			for m in v:
				out.append(int(m))
			director._milli = out
		"@ring":
			pass    # merged in _after_restore, once executed is set

## Shape-check a derived value against what this run would produce, so a
## hostile payload cannot smuggle a wrong type or an inconsistent pair of
## parallel arrays into the apply pass.
func _derived_valid(prop: String, v) -> bool:
	var cur: Variant = _derived_get("", prop)
	if prop == "@gate_open":
		return typeof(v) == typeof(cur) and v.size() <= 2
	if prop == "@milli":
		if typeof(v) != typeof(cur) or v.size() != cur.size():
			return false
		for m in v:
			if m < 0:
				return false
		return true
	if prop == "@ring":
		return Lockstep.validate_window(v)
	if prop == "@caches":
		return typeof(v) == TYPE_DICTIONARY and ArenaCaches.validate_state(v)
	if typeof(v) != TYPE_ARRAY or v.size() != cur.size():
		return false
	for k in v.size():
		if typeof(v[k]) != typeof(cur[k]):
			return false
	match prop:
		"@worms":
			if v[0].size() != v[1].size() or v[2].size() != v[0].size() * WORM_TRAIL_LEN:
				return false
			for wid in v[0]:
				if wid <= 0:
					return false
			for cursor in v[1]:
				if cursor < 0 or cursor >= WORM_TRAIL_LEN:
					return false
			for pt in v[2]:
				if not (pt as Vector2).is_finite():
					return false
			return true
		"@loadouts":
			if v[0].size() != cur[0].size() or v[1].size() != cur[1].size() \
					or v[2].size() != cur[2].size():
				return false
			for r in v[1]:
				if r < 0 or r > 99:
					return false
			return true
		"@offers":
			for s in SessionRules.MAX_PLAYERS:
				var entry: Dictionary = v[s]
				if entry.size() != 2 or not entry.has("open") or not entry.has("queue"):
					return false
				var o = entry["open"]
				var q = entry["queue"]
				if typeof(o) != TYPE_DICTIONARY or typeof(q) != TYPE_ARRAY:
					return false
				if (q as Array).size() > 64:
					return false
				if not (o as Dictionary).is_empty() and not _valid_offer_row_shape(o):
					return false
				for qrow in (q as Array):
					if typeof(qrow) != TYPE_DICTIONARY or (qrow as Dictionary).is_empty():
						return false
					if not _valid_offer_row_shape(qrow):
						return false
			return true
		"@banked":
			return v[0].size() == SessionRules.MAX_PLAYERS \
				and v[1].size() == v[0].size() and v[2].size() == v[0].size()
		"@trigger_fires":
			return v[0].size() == v[1].size()
	return true

# ------------------------------------------------------- hash / snapshot ---

## A checksum of executed simulation state: every HASH entry, sliced to its
## live prefix, in manifest order, hashed by its raw bytes. Arrival state (the
## ring) is excluded, so two peers with identical simulations but different
## in-flight records agree.
func _state_hash() -> int:
	var vals := []
	for entry in STATE_FIELDS:
		if (int(entry[2]) & HASH) == 0:
			continue
		vals.append(_manifest_get(entry))
	return hash(var_to_bytes(vals))

## The whole SNAPSHOT-flagged manifest, labelled with the tick whose record was
## applied last, as primitives. Carries the ring's (tick, tick + delay] window
## so the restoring peer resumes at tick + 1 with every record it needs.
func serialize_state(after_tick: int) -> PackedByteArray:
	var fields := []
	for entry in STATE_FIELDS:
		if (int(entry[2]) & SNAPSHOT) == 0:
			continue
		if entry[1] == "@ring":
			fields.append(lockstep.snapshot_window(after_tick))
		else:
			fields.append(_manifest_get(entry))
	return var_to_bytes({"v": SessionRules.SNAPSHOT_VERSION, "tick": after_tick,
		"fields": fields})

## Restore from a peer's bytes. Everything is validated into a pending list
## FIRST — root shape, version, label, field count, each field's type and
## size, every population count against its capacity, every sliced array
## against its count, every enum — and only then written. On any violation the
## live run is untouched and false is returned. Derived state is rebuilt after
## the write: builds recompiled, terrain blockers and collapse re-derived, the
## ring merged without overwriting delivered records, the local offer re-emitted.
func restore_state(bytes: PackedByteArray, after_tick: int) -> bool:
	if bytes.size() > SessionRules.SNAPSHOT_MAX or bytes.is_empty():
		return false
	var raw = bytes_to_var(bytes)
	if typeof(raw) != TYPE_DICTIONARY:
		return false
	if int(_num(raw.get("v", -1))) != SessionRules.SNAPSHOT_VERSION:
		return false
	if int(_num(raw.get("tick", -1))) != after_tick:
		return false
	var fields = raw.get("fields", null)
	if typeof(fields) != TYPE_ARRAY:
		return false
	var entries := []
	for entry in STATE_FIELDS:
		if (int(entry[2]) & SNAPSHOT) != 0:
			entries.append(entry)
	if fields.size() != entries.size():
		return false
	# Pass 1: population counts, which every sliced length is checked against.
	var counts := {}
	for k in entries.size():
		var e: Array = entries[k]
		if e[1] == "count" and MANIFEST_FILES.get(e[0], "") == "population":
			var v = fields[k]
			if typeof(v) != TYPE_INT:
				return false
			var cap: int = _population_of(e[0]).capacity
			if v < 0 or v > cap:
				return false
			counts[e[0]] = v
	# Pass 2: every field's shape and value.
	for k in entries.size():
		var e: Array = entries[k]
		var prop: String = e[1]
		var v = fields[k]
		if prop.begins_with("@"):
			if not _derived_valid(prop, v):
				return false
			continue
		var cur: Variant = _manifest_object(e[0]).get(prop)
		if typeof(v) != typeof(cur):
			return false
		var slice_key: String = e[3]
		if slice_key != "":
			if v.size() != int(counts[slice_key]):
				return false
		elif _is_packed(v) and (int(e[2]) & VARLEN) == 0 and v.size() != cur.size():
			return false
		if not _valid_value(e[0], prop, v):
			return false
	# Validate related fields together before constructing or writing anything.
	var state := {}
	for k in entries.size(): state[entries[k][0] + "." + entries[k][1]] = fields[k]
	if not _valid_route_state(state) or not _valid_boss_state(state) or not _valid_offer_state(state, after_tick): return false
	var incoming_subnet: int = state["run.subnet"]
	var incoming_route: int = state["run.route_active"]
	var ground := terrain
	if incoming_subnet != subnet or incoming_route != route_active or state["terrain.room_unlocked"] != terrain.room_unlocked:
		ground = _make_subnet_terrain(incoming_subnet, incoming_route)
		if state["terrain.room_unlocked"]: ground.unlock_room()
	if not ground.generation_error.is_empty(): return false
	if state["run._zone_flips"].size() != ground.rects.size() or state["run._zone_recharge"].size() != ground.rects.size(): return false
	if state["terrain.@gate_open"].size() != ground.gates.size(): return false
	# Pass 3: write. Nothing above mutated the run.
	terrain = ground
	for k in entries.size():
		var e: Array = entries[k]
		var prop: String = e[1]
		var v = fields[k]
		if prop.begins_with("@"):
			_derived_set(e[0], prop, v)
			continue
		var obj = _manifest_object(e[0])
		var slice_key: String = e[3]
		if slice_key != "":
			var arr = obj.get(prop)
			for i in v.size():
				arr[i] = v[i]
			obj.set(prop, arr)
		else:
			obj.set(prop, v)
	_after_restore(after_tick, raw)
	return true

static func _num(v) -> float:
	if typeof(v) != TYPE_FLOAT and typeof(v) != TYPE_INT:
		return -1.0
	var f := float(v)
	return f if is_finite(f) else -1.0

static func _is_packed(v) -> bool:
	var t := typeof(v)
	return t == TYPE_PACKED_BYTE_ARRAY or t == TYPE_PACKED_INT32_ARRAY \
		or t == TYPE_PACKED_INT64_ARRAY or t == TYPE_PACKED_FLOAT32_ARRAY \
		or t == TYPE_PACKED_FLOAT64_ARRAY or t == TYPE_PACKED_VECTOR2_ARRAY

## Enum and range rules for the fields that have them. Anything a later step
## indexes with must be in range HERE, or a hostile count becomes a crash.
func _valid_value(key: String, prop: String, v) -> bool:
	var file: String = MANIFEST_FILES.get(key, "")
	if file == "population":
		match prop:
			"state":
				for b in v:
					if b > Population.FLIPPED:
						return false
			"type_index":
				if key == "enemies":
					for t in v:
						if t < 0 or t >= enemy_types.size():
							return false
			"_next_generation":
				return v >= 1
		return true
	if key == "run":
		match prop:
			"ops_state":
				return v >= 0 and v <= 2
			"route_active", "route_selected":
				return v >= -1 and v < RouteTable.NAMES.size()
			"transfer_ticks":
				return v >= 0 and v <= 90
			"route_candidates":
				return _valid_route_candidates(v)
			"route_voters":
				for eligible in v:
					if eligible > 1: return false
			"route_votes":
				for vote in v:
					if vote < -1 or vote > 2:
						return false
			"ops_progress":
				return is_finite(v) and v >= 0.0 and v <= 12.0
			"ops_pulse", "ops_alarm":
				return is_finite(v) and v >= 0.0 and v <= 5.0
			"ops_pos", "ops_start", "ops_end":
				return v.is_finite() and Rect2(-ARENA_SIZE * 0.5, ARENA_SIZE).has_point(v)
			"slot_state":
				for b in v:
					if b > SlotState.ABSENT:
						return false
			"phase":
				return v >= Phase.FIGHTING and v <= Phase.CLEARED
			"subnet":
				return v >= 1 and v <= SpawnDirector.CAMPAIGN_SUBNETS
			"level":
				return v >= 1 and v <= 1000000
			"_xp_rem":
				return typeof(v) == TYPE_INT and v >= 0 and v < XP_SCALE
			"pending_levels":
				return v >= 0 and v <= 1000000
			"salvage":
				return v >= 0
			"tick":
				return v >= 0
			"_worm_id":
				for w in v:
					if w < 0:
						return false
			"_skill_cd":
				for x in v:
					if not is_finite(x) or x < 0.0 or x > 30.0:
						return false
			"_skill_active":
				for x in v:
					if not is_finite(x) or x < 0.0 or x > 10.0:
						return false
			"_skill_dir":
				for d in v:
					if not d.is_finite() or d.length_squared() > 1.01:
						return false
			"_virus_aura_acc":
				for x in v:
					if not is_finite(x) or x < 0.0 or x > 1.0:
						return false
			"_flags":
				for b in v:
					if b > 1:
						return false
			"_magnet_slot":
				return typeof(v) == TYPE_INT and v >= -1 and v < SessionRules.MAX_PLAYERS
			"_magnet_timer":
				return is_finite(v) and v >= 0.0 and v <= 10.0
	if key == "offers":
		match prop:
			"seq":
				for x in v:
					if x < 0 or x >= OfferManager.SEQ_MAX:
						return false
			"rerolls_left":
				var rcap := OfferManager.starting_rerolls(SaveGame.BUFF_MAX) + 1
				for x in v:
					if x < 0 or x > rcap:
						return false
			"banishes_left":
				var bcap := OfferManager.starting_banishes(SaveGame.BUFF_MAX)
				for x in v:
					if x < 0 or x > bcap:
						return false
			"banished":
				if typeof(v) != TYPE_ARRAY or (v as Array).size() != SessionRules.MAX_PLAYERS:
					return false
				var max_len := _modules.size() + _recipes.size()
				for s in SessionRules.MAX_PLAYERS:
					if typeof(v[s]) != TYPE_PACKED_INT32_ARRAY:
						return false
					var arr: PackedInt32Array = v[s]
					if arr.size() > max_len:
						return false
					var seen := {}
					for code in arr:
						if not OfferManager.is_banishable_code(code, _modules.size(), _recipes.size()):
							return false
						if seen.has(code):
							return false
						seen[code] = true
		return true
	if key == "director" and prop == "rate_mult":
		var max_rate := SessionRules.MAX_PLAYERS * 1.25 * SessionRules.TURBO_RATE_MULT * SessionRules.security_rate_mult(SessionRules.MAX_SECURITY) + 0.01
		return is_finite(v) and v >= 0.85 and v <= max_rate
	if key == "terrain":
		match prop:
			"current":
				return v >= 0 and v < terrain.arenas.size()
			"_collapse_idx":
				return v >= 0
			"_tz_pos", "_tz_r2", "_tz_kind", "_tz_left":
				return v.size() <= Terrain.MAX_TEMP_ZONES
	if key.begins_with("flow") and prop == "_dist":
		return v.size() == 0 or v.size() == FlowField.SIDE * FlowField.SIDE
	return true

## Rebuild everything the manifest deliberately does not carry, in dependency
## order, and re-arm the ring at the tick after the snapshot.
func _after_restore(after_tick: int, raw: Dictionary) -> void:
	_clear_voice_edges()
	_boss_row = EnemyTable.boss_index(subnet)
	_worm_boss_regen_flash = 0.0
	_hit_arcs.clear()
	_skill_rings.clear()
	_skill_ready_pulse = 0.0
	_skill_was_cooling = false
	tick = after_tick
	lockstep.executed = after_tick + 1
	_sync_ring_roster()
	# Merge the carried window; records already delivered here are kept.
	var entries := []
	for entry in STATE_FIELDS:
		if (int(entry[2]) & SNAPSHOT) != 0:
			entries.append(entry)
	for k in entries.size():
		if entries[k][1] == "@ring":
			lockstep.merge_window(raw["fields"][k], after_tick)
	_recompile()
	_refresh_thresholds()
	# Temp zones' parallel arrays must agree; a bad payload passed the length
	# rule per array, so trim to the shortest rather than index past one.
	var tzn: int = mini(mini(terrain._tz_pos.size(), terrain._tz_r2.size()),
		mini(terrain._tz_kind.size(), terrain._tz_left.size()))
	terrain._tz_pos.resize(tzn); terrain._tz_r2.resize(tzn)
	terrain._tz_kind.resize(tzn); terrain._tz_left.resize(tzn)
	if phase == Phase.CLEARED:
		terrain.restore_collapse(terrain._collapse_idx)
	else:
		terrain._clear_collapse_state()
	_route = PackedInt32Array()
	_route_cell = -1
	_pending_splits.clear()
	_enemy_target.fill(-1)
	_refresh_live_cache()
	_depth_sort()
	player_render_pos = player_pos.duplicate()
	alive = _any_live()
	# The restored world's verdict replaces this peer's own: a false ending is
	# gone, and a peer repaired INTO the host's terminal state now holds the
	# same candidate, so the next check can agree. Nothing is emitted — only
	# END ends a session.
	if won:
		_session.end_outcome = NetworkSession.Outcome.WIN
	elif not alive:
		_session.end_outcome = NetworkSession.Outcome.LOSS
	else:
		_session.end_outcome = NetworkSession.Outcome.NONE
	_emit_local_offer()
	emit_signal("stats_changed")


# ------------------------------------------------ network operations / votes ---
func program_name(slot: int) -> String:
	for row in _session.descriptor.get("roster", []):
		if int(row["slot"]) == slot:
			return ProgramTable.NAMES[ProgramTable.index(row.get("program", "operator"))]
	return "OFFLINE"

func _ops_near(at: Vector2, radius: float) -> PackedInt32Array:
	var near := PackedInt32Array()
	for s in SessionRules.MAX_PLAYERS:
		if slot_state[s] == SlotState.LIVE and player_pos[s].distance_squared_to(at) <= radius * radius:
			# A wall cannot contribute a remote hack or a shield tether.
			if _ops_clear_line(player_pos[s], at):
				near.append(s)
	return near

func _ops_clear_line(a: Vector2, b: Vector2, margin: float = 0.0) -> bool:
	var steps := maxi(1, int(ceil(a.distance_to(b) / 16.0)))
	for i in range(steps + 1):
		var p := a.lerp(b, float(i) / float(steps))
		if terrain.is_solid(p):
			return false
		if margin > 0.0:
			for offset in [Vector2(-margin, -margin), Vector2(margin, -margin), Vector2(margin, margin), Vector2(-margin, margin)]:
				if terrain.is_solid(p + offset):
					return false
	return true

func _place_network_op() -> void:
	var live := _live_slots()
	if live.is_empty():
		return
	var at: Vector2 = player_pos[live[0]]
	# Pick a visible, walkable straight approach. Failed placement retries on
	# a later tick; it never creates an objective behind an impassable wall.
	for direction in [Vector2.RIGHT, Vector2.DOWN, Vector2.LEFT, Vector2.UP]:
		var p: Vector2 = at + direction * 320.0
		var end: Vector2 = p + direction * 240.0 if subnet == 3 else p
		if not terrain.arena().grow(-100.0).has_point(end):
			continue
		if not _ops_clear_line(at, end, 24.0):
			continue
		ops_pos = p
		ops_start = p
		ops_end = end
		ops_state = 1
		return

func _step_network_ops(dt: float) -> void:
	if (phase == Phase.FIGHTING or phase == Phase.CLEARED) and terrain.room_unlocked and not room_claimed:
		for s in _live_slots():
			if player_pos[s].distance_squared_to(terrain.room_rect.get_center()) < 90.0 * 90.0:
				room_claimed = true
				salvage += 100
				for live_slot in _live_slots(): _offer_cards(live_slot, CardMode.RANK_ONLY, null)
				feel.emit("gate_open")
				emit_signal("stats_changed")
				break
	if phase != Phase.FIGHTING or director.boss_spawned:
		return
	if ops_state == 0:
		if director.elapsed >= 20.0 and tick % 60 == 0:
			_place_network_op()
		return
	var near := _ops_near(ops_pos, OPS_RADIUS)
	if ops_state == 1:
		if near.is_empty():
			return # progress persists; leaving costs time and forfeits protection
		var rate := 1.0 + 0.40 * float(near.size() - 1)
		ops_progress = minf(12.0, ops_progress + dt * rate)
		if subnet == 3:
			ops_pos = ops_start.lerp(ops_end, ops_progress / 12.0)
		# Holding ground attracts a bounded reinforcement every four seconds.
		ops_alarm += dt
		if ops_alarm >= 4.0:
			ops_alarm -= 4.0
			var p := _spawn_at(ops_pos + Vector2(220.0, -180.0))
			var hp: float = enemy_types[0].integrity * _hp_mult() * (RouteTable.HP[route_active] if route_active >= 0 else 1.0)
			var i := enemies.spawn(p, Vector2.ZERO, hp, ENEMY_RADIUS, 0)
			if i >= 0:
				_spawn_enemy_state(i, hp, enemy_types[0].behaviour)
				director.spawned += 1
			else:
				director.dropped += 1
		if ops_progress >= 12.0:
			ops_state = 2
			terrain.unlock_room() # latch BEFORE rewards can open an offer
			salvage += 75
			if subnet != 2:
				for s in _live_slots():
					_offer_cards(s, CardMode.RANK_ONLY, null)
				if subnet == 3:
					for s in _live_slots():
						_heal_player(s, _eff_integrity(s) * 0.20)
			emit_signal("stats_changed")
	elif subnet == 2:
		# Captured relay: nearby players share a shield recharge and combine
		# their uplinks into a stronger automated pulse. Still useful solo.
		ops_pulse += dt
		if ops_pulse < 1.0:
			return
		ops_pulse -= 1.0
		var linked := _ops_near(ops_pos, RELAY_RADIUS)
		if linked.is_empty():
			return
		for s in linked:
			player_shield[s] = maxf(player_shield[s], minf(18.0, player_shield[s] + 2.0 * linked.size()))
		for i in enemies.count:
			if enemies.state[i] != Population.ALIVE or _arriving[i] > 0.0 or _submerged[i] != 0 or _boss_shielded(i):
				continue
			if enemies.pos[i].distance_squared_to(ops_pos) <= RELAY_RADIUS * RELAY_RADIUS:
				queue.append(HitQueue.Kind.DAMAGE, -1, i, enemies.generation[i], 6.0 * linked.size())

func _open_route_vote() -> void:
	if route_pending or transfer_ticks > 0 or not _any_live() or won or _session.ended or phase != Phase.CLEARED or subnet >= SpawnDirector.CAMPAIGN_SUBNETS:
		return
	route_pending = true
	route_votes.fill(-1)
	route_voters.fill(0)
	var pool := range(RouteTable.NAMES.size())
	for i in 3:
		var pick := _route_rng.randi_range(0, pool.size() - 1)
		route_candidates[i] = pool[pick]
		pool.remove_at(pick)
	for s in _live_slots(): route_voters[s] = 1
	for s in _live_slots():
		_open_offer(s, OfferKind.ROUTE, route_candidates.duplicate())

func choose_route(index: int) -> void:
	var open: Dictionary = offers.open[local_slot]
	if open.is_empty() or int(open["kind"]) != OfferKind.ROUTE or index < 0 or index >= 3:
		return
	_local_choice = Vector3i(index, -1, int(open["seq"]))

func _finish_route_vote() -> void:
	if not route_pending:
		return
	var live := _live_slots()
	if live.is_empty() or won or _session.ended:
		route_pending = false
		return
	var counts := PackedInt32Array([0, 0, 0])
	for s in SessionRules.MAX_PLAYERS:
		if route_voters[s] == 0: continue
		if route_votes[s] < 0:
			return
		counts[route_votes[s]] += 1
	var best := maxi(counts[0], maxi(counts[1], counts[2]))
	var tied := PackedInt32Array()
	for i in 3:
		if counts[i] == best:
			tied.append(i)
	var winner: int = tied[0] if tied.size() == 1 else tied[_route_rng.randi_range(0, tied.size() - 1)]
	route_selected = route_candidates[winner]
	route_pending = false
	transfer_ticks = 90
	feel.emit("teleport_charge")

func _draw_network_ops() -> void:
	if terrain != null and terrain.room_unlocked and not room_claimed \
			and (phase == Phase.FIGHTING or phase == Phase.CLEARED):
		var archive_pos := terrain.room_rect.get_center()
		var archive_iso := to_iso(archive_pos)
		var ac := Color(0.45, 1.0, 0.78)
		_draw_ring(archive_pos, 90.0, Color(ac, 0.55), 2.0)
		draw_string(ThemeDB.fallback_font, archive_iso + Vector2(-46, -18), "ARCHIVE", HORIZONTAL_ALIGNMENT_LEFT, -1, 13, ac)
		var p_iso := to_iso(player_render_pos[view_slot])
		var delta := archive_iso - p_iso
		if delta.length() > 360.0:
			var dir := delta.normalized()
			var tip := p_iso + dir * 240.0
			var perp := Vector2(-dir.y, dir.x)
			draw_colored_polygon(PackedVector2Array([tip, tip - dir * 14.0 + perp * 8.0, tip - dir * 14.0 - perp * 8.0]), ac)
			draw_string(ThemeDB.fallback_font, tip - dir * 32.0 + Vector2(-34, 4),
				"ARCHIVE %dm" % int(player_pos[view_slot].distance_to(archive_pos)),
				HORIZONTAL_ALIGNMENT_LEFT, -1, 11, ac)
	if ops_state == 0 or phase != Phase.FIGHTING or director.boss_spawned:
		return
	var c := Color(0.3, 0.9, 0.95) if ops_state == 1 else Color(0.4, 1.0, 0.6)
	if ops_state == 2 and subnet != 2:
		return
	var p := to_iso(ops_pos)
	var half := Vector2(OPS_RADIUS, OPS_RADIUS)
	draw_colored_polygon(_ground_quad(ops_pos - half, ops_pos + half), Color(c, 0.08))
	var corners := _ground_quad(ops_pos - half, ops_pos + half)
	for i in 4:
		draw_line(corners[i], corners[(i + 1) % 4], Color(c, 0.6), 1.5)
	draw_rect(Rect2(p - Vector2(24, 38), Vector2(48, 42)), Color(0.025, 0.07, 0.1))
	draw_rect(Rect2(p - Vector2(24, 38), Vector2(48, 42)), c, false, 2.0)
	for i in 4:
		draw_line(p + Vector2(-16, -28 + i * 7), p + Vector2(16, -28 + i * 7), Color(c, 0.65), 2.0)
	draw_rect(Rect2(p + Vector2(-36, 15), Vector2(72, 5)), Color(0.04, 0.1, 0.13))
	draw_rect(Rect2(p + Vector2(-36, 15), Vector2(72 * ops_progress / 12.0, 5)), c)
	draw_string(ThemeDB.fallback_font, p + Vector2(-65, -51), OPS_NAMES[subnet - 1], HORIZONTAL_ALIGNMENT_LEFT, -1, 13, c)
	if subnet == 3:
		draw_line(to_iso(ops_pos), to_iso(ops_end), Color(c, 0.5), 2.0)
		draw_rect(Rect2(to_iso(ops_end) - Vector2(10, 10), Vector2(20, 20)), c, false, 2.0)
	if ops_state == 2 and subnet == 2:
		for s in _ops_near(ops_pos, RELAY_RADIUS):
			draw_line(p, to_iso(player_pos[s]), Color(c, 0.45), 2.0)

static func _valid_route_candidates(v: PackedInt32Array) -> bool:
	if v.size() != 3: return false
	for i in 3:
		if v[i] < 0 or v[i] >= RouteTable.NAMES.size(): return false
		for j in i:
			if v[i] == v[j]: return false
	return true

func _valid_route_state(state: Dictionary) -> bool:
	var pending: bool = state["run.route_pending"]
	var eligible: PackedByteArray = state["run.route_voters"]
	var votes: PackedInt32Array = state["run.route_votes"]
	var candidates: PackedInt32Array = state["run.route_candidates"]
	var transfer: int = state["run.transfer_ticks"]
	if transfer > 0 and (pending or state["run.route_selected"] < 0): return false
	if transfer > 0:
		if transfer > 36 and (state["run.phase"] != Phase.CLEARED or state["run.subnet"] >= SpawnDirector.CAMPAIGN_SUBNETS): return false
		if transfer <= 36 and (state["run.phase"] != Phase.FIGHTING or state["run.subnet"] < 2 or state["run.route_active"] != state["run.route_selected"]): return false
		var tally := PackedInt32Array([0, 0, 0])
		for s in SessionRules.MAX_PLAYERS:
			if eligible[s] != 0:
				if votes[s] < 0: return false
				tally[votes[s]] += 1
		var best := maxi(tally[0], maxi(tally[1], tally[2]))
		var winner: int = candidates.find(state["run.route_selected"])
		if best == 0 or winner < 0 or tally[winner] != best: return false
	if pending and (state["run.phase"] != Phase.CLEARED or state["run.subnet"] >= SpawnDirector.CAMPAIGN_SUBNETS or state["run.won"]): return false
	if state["terrain.current"] != 0: return false
	if state["run.room_claimed"] and not state["terrain.room_unlocked"]: return false
	var cand_offers: Array = state["offers.@offers"]
	var seen := PackedInt32Array([0, 0, 0, 0])
	for s in SessionRules.MAX_PLAYERS:
		var entry: Dictionary = cand_offers[s]
		var open: Dictionary = entry["open"]
		if not open.is_empty() and int(open["kind"]) == OfferKind.ROUTE:
			if not pending or eligible[s] == 0 or votes[s] >= 0 or (open["contents"] as PackedInt32Array) != candidates:
				return false
			seen[s] += 1
		for qrow in (entry["queue"] as Array):
			if int((qrow as Dictionary)["kind"]) == OfferKind.ROUTE:
				if not pending or eligible[s] == 0 or votes[s] >= 0 or ((qrow as Dictionary)["contents"] as PackedInt32Array) != candidates:
					return false
				seen[s] += 1
	var unresolved := 0
	for s in SessionRules.MAX_PLAYERS:
		if votes[s] >= 0 and eligible[s] == 0: return false
		if pending and eligible[s] != 0 and votes[s] < 0:
			if seen[s] != 1: return false
			unresolved += 1
	return not pending or unresolved > 0

static func _valid_offer_row_shape(row: Dictionary) -> bool:
	if row.size() != 7:
		return false
	if not (row.has("seq") and row.has("kind") and row.has("in_round")
			and row.has("contents") and row.has("rarities")
			and row.has("paid_rerolls") and row.has("deadline")):
		return false
	if typeof(row["seq"]) != TYPE_INT or typeof(row["kind"]) != TYPE_INT \
			or typeof(row["in_round"]) != TYPE_BOOL \
			or typeof(row["contents"]) != TYPE_PACKED_INT32_ARRAY \
			or typeof(row["rarities"]) != TYPE_PACKED_INT32_ARRAY \
			or typeof(row["paid_rerolls"]) != TYPE_INT \
			or typeof(row["deadline"]) != TYPE_INT:
		return false
	var seq: int = row["seq"]
	var kind: int = row["kind"]
	var paid: int = row["paid_rerolls"]
	if seq < 0 or seq >= OfferManager.SEQ_MAX:
		return false
	if kind < OfferKind.LEVEL or kind > OfferKind.ROUTE:
		return false
	if paid < 0 or paid > OfferManager.PAID_REROLL_MAX:
		return false
	return true

func _build_candidate_loadouts(v: Array) -> Array:
	var out := []
	out.resize(SessionRules.MAX_PLAYERS)
	var stride := GID_STRIDE * Exploit.SLOT_COUNT
	var codes: PackedInt32Array = v[0]
	var ranks: PackedInt32Array = v[1]
	for s in SessionRules.MAX_PLAYERS:
		if loadouts[s] == null:
			out[s] = null
			continue
		var lo := Loadout.new()
		lo.mult = (loadouts[s] as Loadout).mult.duplicate()
		var exploits := []
		var last := -1
		for e in GID_STRIDE:
			var ex := Exploit.new()
			var any := false
			for si in Exploit.SLOT_COUNT:
				var k := s * stride + e * Exploit.SLOT_COUNT + si
				var m := _decode_card(codes[k])
				if m == null:
					continue
				var em := EquippedModule.new(m)
				em.rank = ranks[k]
				ex.set_at(si, em)
				any = true
			exploits.append(ex)
			if any:
				last = e
		lo.exploits = exploits.slice(0, last + 1)
		out[s] = lo
	return out

func _valid_offer_state(state: Dictionary, incoming_tick: int) -> bool:
	var cand_loadouts := _build_candidate_loadouts(state["run.@loadouts"])
	var cand_slot_state: PackedByteArray = state["run.slot_state"]
	var cand_salvage: int = state["run.salvage"]
	var cand_banked_salvage: PackedInt32Array = (state["run.@banked"] as Array)[0]
	var cand_pending_levels: int = state["run.pending_levels"]
	var cand_paused: bool = state["run.paused"]
	var cand_seq: PackedInt32Array = state["offers.seq"]
	var cand_rows: Array = state["offers.@offers"]
	var cand_round_open: bool = state["offers.round_open"]
	var cand_banished: Array = state["offers.banished"]
	var timeout := int(_session.descriptor.get("choice_timeout", 0))

	for s in SessionRules.MAX_PLAYERS:
		var bs: int = cand_banked_salvage[s]
		if bs < 0 or bs > cand_salvage:
			return false
		var lo: Loadout = cand_loadouts[s]
		var barr: PackedInt32Array = cand_banished[s]
		if lo == null:
			if bs != 0 or not barr.is_empty():
				return false
		else:
			for code in barr:
				if code <= OfferManager.FUSED_BASE:
					var ri := OfferManager.FUSED_BASE - code
					if ri < 0 or ri >= _recipes.size():
						return false
					if lo.holds(_recipes[ri].fused.id) < 0:
						return false

	var any_open := false
	var any_in_round := false
	for s in SessionRules.MAX_PLAYERS:
		var entry: Dictionary = cand_rows[s]
		var open: Dictionary = entry["open"]
		var q: Array = entry["queue"]
		if cand_slot_state[s] != SlotState.LIVE:
			if not open.is_empty() or not q.is_empty():
				return false
			continue
		if not q.is_empty() and open.is_empty():
			return false
		var slot_in_round := 0
		var lo: Loadout = cand_loadouts[s]
		if not open.is_empty():
			any_open = true
			if bool(open["in_round"]):
				slot_in_round += 1
				any_in_round = true
			var seq: int = open["seq"]
			if seq < 1 or seq != cand_seq[s]:
				return false
			var dl: int = open["deadline"]
			if timeout > 0:
				if dl < incoming_tick or dl > incoming_tick + timeout:
					return false
			else:
				if dl != -1:
					return false
			var kind: int = open["kind"]
			var contents: PackedInt32Array = open["contents"]
			var rarities: PackedInt32Array = open["rarities"]
			var paid: int = open["paid_rerolls"]
			if kind == OfferKind.ROUTE:
				if bool(open["in_round"]) or contents.size() != 3 \
						or not rarities.is_empty() or paid != 0:
					return false
			elif kind == OfferKind.FUSION:
				if lo == null or contents.size() < 2 or (contents.size() % 2) != 0 \
						or not rarities.is_empty() or paid != 0:
					return false
				var k := 0
				while k < contents.size():
					var ex_i := contents[k]
					var ri := contents[k + 1]
					if ex_i < 0 or ex_i >= Loadout.MAX_EXPLOITS or ri < 0 or ri >= _recipes.size():
						return false
					if not lo.can_fuse(ex_i, _recipes[ri].fused):
						return false
					k += 2
			else:
				if lo == null or contents.size() != 3 or rarities.size() != 3:
					return false
				var elig := _eligible_pool_for(lo, _unlocked[s], cand_banished[s], kind)
				var elig_codes := {}
				for e in elig:
					elig_codes[_encode_card(e[0])] = true
				var seen_codes := {}
				for k in 3:
					var code := contents[k]
					var rar := rarities[k]
					if rar < OfferManager.Rarity.STANDARD or rar > OfferManager.Rarity.EPIC:
						return false
					if code == OfferManager.SALVAGE_CODE:
						if rar != OfferManager.Rarity.STANDARD:
							return false
						continue
					if not elig_codes.has(code) or seen_codes.has(code):
						return false
					seen_codes[code] = true
		for qrow in q:
			var qr: Dictionary = qrow
			if bool(qr["in_round"]):
				slot_in_round += 1
				any_in_round = true
			if int(qr["seq"]) != 0 or int(qr["deadline"]) != -1 or int(qr["paid_rerolls"]) != 0:
				return false
			var qkind: int = qr["kind"]
			var qcontents: PackedInt32Array = qr["contents"]
			var qrarities: PackedInt32Array = qr["rarities"]
			if qkind == OfferKind.ROUTE:
				if bool(qr["in_round"]) or qcontents.size() != 3 or not qrarities.is_empty():
					return false
			elif qkind == OfferKind.FUSION:
				if qcontents.size() < 2 or (qcontents.size() % 2) != 0 or not qrarities.is_empty():
					return false
				var k := 0
				while k < qcontents.size():
					var ex_i := qcontents[k]
					var ri := qcontents[k + 1]
					if ex_i < 0 or ex_i >= Loadout.MAX_EXPLOITS or ri < 0 or ri >= _recipes.size():
						return false
					k += 2
			else:
				if qcontents.size() != 3 or qrarities.size() != 3:
					return false
				var qseen := {}
				for k in 3:
					var code := qcontents[k]
					var rar := qrarities[k]
					if rar < OfferManager.Rarity.STANDARD or rar > OfferManager.Rarity.EPIC:
						return false
					if code == OfferManager.SALVAGE_CODE:
						if rar != OfferManager.Rarity.STANDARD:
							return false
						continue
					if not OfferManager.is_valid_card_code(code, _modules.size(), _recipes.size()):
						return false
					if qseen.has(code):
						return false
					qseen[code] = true
		if slot_in_round > 1:
			return false
	if cand_round_open != any_in_round:
		return false
	if cand_round_open and cand_pending_levels < 1:
		return false
	if cand_paused != any_open:
		return false
	return true

# --------------------------------------------------------- subnet bosses ---
func _is_boss_type(ti: int) -> bool:
	return ti == _boss_row

func _is_boss_kill(i: int) -> bool:
	return _is_boss_type(enemies.type_index[i]) and (subnet != 2 or _worm_seg[i] == 0)

func _boss_shielded(i: int) -> bool:
	return not _sentinel_exposed and enemies.type_index[i] == _boss_row

func _reset_boss() -> void:
	_boss_row = EnemyTable.boss_index(subnet)
	_sentinel_spires_left = 0
	_sentinel_exposed = true
	_spire_progress.fill(0)
	_spire_captured.fill(0)
	_worm_regens_left = 0
	_worm_regen_timer = 0.0
	_worm_boss_hit_this_interval = false
	_worm_boss_regen_flash = 0.0
	_root_cause_phase = 0

func _spawn_boss(ring_slot: int = 0) -> void:
	_reset_boss()
	var t = enemy_types[_boss_row]
	var a := _rng.randf() * TAU
	var at := _spawn_at(player_pos[ring_slot] + DetMath.unit(a) * 420.0)
	if subnet == 1:
		at = terrain.arena().get_center()
		_sentinel_spires_left = 4
		_sentinel_exposed = false
	if subnet == 2:
		var id := _next_worm_id
		_next_worm_id += 1
		var trail := PackedVector2Array()
		trail.resize(WORM_TRAIL_LEN)
		trail.fill(at)
		_worm_trail[id] = trail
		_worm_cursor[id] = 0
		for k in 8:
			_spawn_boss_segment(id, k, at, true)
		_worm_regens_left = WORM_REGEN_BUDGET
		_worm_regen_timer = WORM_REGEN_INTERVAL
	else:
		var hp: float = t.integrity * _hp_mult() * SessionRules.security_boss_hp_mult(security_level)
		var i := enemies.spawn(at, Vector2.ZERO, hp, 48.0, _boss_row)
		_spawn_enemy_state(i, hp, t.behaviour)
		_arriving[i] = ARRIVAL_TOTAL
	_boss_sound(0)

func _spawn_boss_segment(id: int, segment: int, at: Vector2, arrival: bool) -> int:
	var hp := (WORM_HEAD_INTEGRITY_BASE if segment == 0 else WORM_SEGMENT_INTEGRITY_BASE) * _hp_mult() * SessionRules.security_boss_hp_mult(security_level)
	var i := enemies.spawn(at, Vector2.ZERO, hp, 36.0 if segment == 0 else 22.0, _boss_row)
	if i < 0: return -1
	_spawn_enemy_state(i, hp)
	_worm_id[i] = id
	_worm_seg[i] = segment
	if arrival: _arriving[i] = ARRIVAL_TOTAL
	return i

func _boss_sound(event: int) -> void:
	match subnet:
		1:
			if event == 0: feel.emit("sentinel_charge")
			elif event == 1: feel.emit("sentinel_arrive")
			else: feel.emit("sentinel_kill")
		2:
			if event == 0: feel.emit("worm_charge")
			elif event == 1: feel.emit("worm_arrive")
			else: feel.emit("worm_kill")
		3:
			if event == 0: feel.emit("root_charge")
			elif event == 1: feel.emit("root_arrive")
			else: feel.emit("root_kill")

func _step2f_boss(dt: float) -> void:
	if not director.boss_spawned or phase != Phase.FIGHTING or won: return
	if subnet == 1:
		# The last capture leaves this false until the following world step.
		if _sentinel_spires_left == 0:
			if not _sentinel_exposed:
				_sentinel_exposed = true
				feel.emit("sentinel_exposed")
			return
		for k in terrain.spire_points.size():
			if _spire_captured[k] != 0: continue
			var occupied := false
			for slot in SessionRules.MAX_PLAYERS:
				if slot_state[slot] == SlotState.LIVE and player_pos[slot].distance_squared_to(terrain.spire_points[k]) <= SENTINEL_CAPTURE_RADIUS * SENTINEL_CAPTURE_RADIUS:
					occupied = true
			_spire_progress[k] = clampf(_spire_progress[k] + (dt if occupied else -dt * SENTINEL_DRAIN_RATE), 0.0, SENTINEL_CAPTURE_TIME)
			if _spire_progress[k] >= SENTINEL_CAPTURE_TIME:
				_spire_captured[k] = 1
				_sentinel_spires_left -= 1
				feel.emit("spire_capture")
	elif subnet == 2 and _worm_regens_left > 0:
		_worm_regen_timer = maxf(0, _worm_regen_timer - dt)
		if _worm_regen_timer > 0: return
		if not _worm_boss_hit_this_interval:
			var head := -1
			var count := 0
			var highest := 0
			for i in enemies.count:
				if not _is_boss_type(enemies.type_index[i]) or enemies.state[i] != Population.ALIVE: continue
				count += 1
				highest = maxi(highest, _worm_seg[i])
				if _worm_seg[i] == 0: head = i
			if head >= 0:
				if count < WORM_MAX_SEGMENTS_BOSS:
					var id := _worm_id[head]
					_spawn_boss_segment(id, highest + 1, _worm_sample(id, (highest + 1) * WORM_SEG_STEPS), false)
				else:
					enemies.integrity[head] = minf(_spawn_hp[head], enemies.integrity[head] + _spawn_hp[head] * WORM_HEAD_REGEN_FRAC)
				_worm_regens_left -= 1
				_worm_boss_regen_flash = 1.5
				feel.emit("worm_regen")
		_worm_boss_hit_this_interval = false
		_worm_regen_timer = WORM_REGEN_INTERVAL if _worm_regens_left > 0 else 0.0

func _root_cause_behave(i: int, sp: float, to_player: Vector2, dt: float) -> Vector2:
	var fraction := enemies.integrity[i] / maxf(_spawn_hp[i], 0.001)
	var next := 0 if fraction > 0.66 else (1 if fraction > 0.33 else 2)
	if next != _root_cause_phase:
		_root_cause_phase = next
		_ai_phase[i] = 0
		_ai_timer[i] = AMBUSH_UNDER if next == 0 else (2.0 if next == 1 else 0.0)
		_submerged[i] = 0
		enemies.vel[i] = Vector2.ZERO
		enemies.force[i] = Vector2.ZERO
		_knock[i] = Vector2.ZERO
		feel.emit("root_phase")
	if next == 0: return _ambush(i, sp, to_player, dt)
	if next == 2: return _charge(i, sp, to_player, dt, true)
	_ai_timer[i] -= dt
	if _ai_phase[i] == 0 and _ai_timer[i] <= 0.35:
		_ai_phase[i] = 1
		_ai_aim[i] = (player_pos[_target_slot] + player_vel[_target_slot] * 0.35 - enemies.pos[i]).normalized()
	if _ai_phase[i] == 1:
		if _ai_timer[i] <= 0:
			for offset in [-1, 0, 1]:
				_fire_hostile(enemies.pos[i], DetMath.rotate(_ai_aim[i], float(offset) * PI * 0.1))
			_ai_phase[i] = 0
			_ai_timer[i] = 2.0
		return Vector2.ZERO
	var d := to_player.length()
	if d > RANGED_STANDOFF + 60: return _approach_dir(i, to_player) * sp
	if d < RANGED_STANDOFF - 60: return -to_player.normalized() * sp
	return Vector2.ZERO

func boss_objective() -> String:
	if not director.boss_spawned or phase != Phase.FIGHTING or won: return ""
	match subnet:
		1: return "SENTINEL ARRAY // CAPTURE %d/4 SPIRES" % (4 - _sentinel_spires_left) if not _sentinel_exposed else "SENTINEL ARRAY // CORE EXPOSED"
		2:
			var count := 0
			for i in enemies.count:
				if _is_boss_type(enemies.type_index[i]): count += 1
			return "WORM.EXE // %d SEGMENTS // %s" % [count, "REGENERATES" if _worm_boss_regen_flash > 0 else "%d REGROWS LEFT" % _worm_regens_left]
		3: return "ROOT CAUSE // " + ["AMBUSH", "BARRAGE", "CHARGE"][_root_cause_phase]
	return ""

func _draw_boss_objectives() -> void:
	if terrain == null or not director.boss_spawned or phase != Phase.FIGHTING: return
	if subnet == 1:
		for k in terrain.spire_points.size():
			var at := to_iso(terrain.spire_points[k])
			var captured := _spire_captured[k] != 0
			var c := Color(0.3, 1.0, 0.65) if captured else Color(0.3, 0.8, 1.0)
			_draw_ring(terrain.spire_points[k], SENTINEL_CAPTURE_RADIUS, Color(c, 0.45), 2.0)
			draw_line(at, at - Vector2(0, 65), c, 7)
			var crown := PackedVector2Array([at + Vector2(-18, -65), at + Vector2(0, -80), at + Vector2(18, -65), at + Vector2(0, -50), at + Vector2(-18, -65)])
			draw_polyline(crown, c, 3, true)
			draw_arc(at - Vector2(0, 65), 25, -PI * 0.5, -PI * 0.5 + TAU * _spire_progress[k] / SENTINEL_CAPTURE_TIME, 32, c, 3, true)
			draw_string(ThemeDB.fallback_font, at + Vector2(-35, 22), "CAPTURED" if captured else "HOLD %d" % (k + 1), HORIZONTAL_ALIGNMENT_LEFT, -1, 13, c)
			if not captured:
				draw_line(at, to_iso(terrain.arena().get_center()), Color(c, 0.12), 1)
				var player := to_iso(player_render_pos[view_slot])
				var delta := at - player
				if delta.length() > 310:
					var marker := player + delta.normalized() * 280
					draw_line(marker - delta.normalized() * 12, marker, c, 3)
					draw_string(ThemeDB.fallback_font, marker + Vector2(-28, -10), "SPIRE %d" % (k + 1), HORIZONTAL_ALIGNMENT_LEFT, -1, 13, c)
		if not _sentinel_exposed:
			_draw_ring(terrain.arena().get_center(), 90, Color(0.4, 1, 1, 0.8), 4)
	elif subnet == 3:
		for i in enemies.count:
			if not _is_boss_type(enemies.type_index[i]) or _arriving[i] > 0: continue
			var warning := (_root_cause_phase == 1 and _ai_phase[i] == 1) or (_root_cause_phase == 2 and _ai_phase[i] == CH_WINDUP)
			if not warning: continue
			var at := enemies.pos[i]
			var direction := _ai_aim[i]
			for offset in ([-1, 0, 1] if _root_cause_phase == 1 else [0]):
				var heading := DetMath.rotate(direction, offset * PI * 0.1)
				draw_line(to_iso(at), to_iso(at + heading * 400), Color(1, 0.3, 0.6, 0.8), 3)

func _valid_boss_state(state: Dictionary) -> bool:
	var left: int = state["run._sentinel_spires_left"]
	var progress: PackedFloat64Array = state["run._spire_progress"]
	var captured: PackedByteArray = state["run._spire_captured"]
	var number: int = state["run.subnet"]
	var active: bool = state["director.boss_spawned"]
	if left < 0 or left > 4: return false
	var count := 0
	for k in 4:
		if not is_finite(progress[k]) or progress[k] < 0 or progress[k] > SENTINEL_CAPTURE_TIME or captured[k] > 1: return false
		if captured[k] != 0:
			count += 1
			if progress[k] != SENTINEL_CAPTURE_TIME: return false
		elif progress[k] >= SENTINEL_CAPTURE_TIME: return false
	if number == 1 and active:
		if left != 4 - count or (left > 0 and state["run._sentinel_exposed"]): return false
	else:
		if left != 0 or count != 0 or not state["run._sentinel_exposed"]: return false
		for value in progress:
			if value != 0: return false
	var budget: int = state["run._worm_regens_left"]
	var timer: float = state["run._worm_regen_timer"]
	if budget < 0 or budget > WORM_REGEN_BUDGET or not is_finite(timer) or timer < 0 or timer > WORM_REGEN_INTERVAL: return false
	if state["run._root_cause_phase"] < 0 or state["run._root_cause_phase"] > 2: return false
	if number != 2 and (budget != 0 or timer != 0 or state["run._worm_boss_hit_this_interval"]): return false
	if number != 3 and state["run._root_cause_phase"] != 0: return false
	var types: PackedInt32Array = state["enemies.type_index"]
	var ids: PackedInt32Array = state["run._worm_id"]
	var segments: PackedInt32Array = state["run._worm_seg"]
	var seen := {}
	var head_count := 0
	var worm_id := -1
	for i in types.size():
		if types[i] != EnemyTable.boss_index(2): continue
		if number != 2 or ids[i] <= 0 or segments[i] < 0 or segments[i] > 11: return false
		if worm_id >= 0 and worm_id != ids[i]: return false
		worm_id = ids[i]
		if seen.has(segments[i]): return false
		seen[segments[i]] = true
		if segments[i] == 0: head_count += 1
	if not seen.is_empty() and head_count != 1: return false
	if number == 2 and active and state["run.phase"] == Phase.FIGHTING and head_count != 1: return false
	if seen.size() > WORM_MAX_SEGMENTS_BOSS: return false
	return true

func _clear_voice_edges() -> void:
	if feel != null: feel.drain_voice()
	_chase_jostling.fill(0)
	_flank_arcing.fill(0)
