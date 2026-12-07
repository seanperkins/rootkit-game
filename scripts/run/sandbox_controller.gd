class_name SandboxController extends RefCounted

## The Test Bench: target dummies, a rolling DPS readout and direct build edits.
##
## SOLO ONLY. Every helper writes simulation state straight from a UI callback
## instead of staging an input record, which is legal only because no peer is
## replaying this run. run.enter_sandbox() is the one door and it refuses a
## networked session; every helper is a no-op on a run that is not in the bench.
##
## Nothing here reaches SaveGame: run.gd gates its own bank, fusion and win
## writes on sandbox_mode, and no helper calls them.
##
## Holds no node reference: every helper takes the run it edits.

const DPS_WINDOW_TICKS := 300
## Large enough that no build kills one inside a tick, small enough that a
## float32 integrity still resolves a hundredth of a point of damage.
const DUMMY_HP := 100000.0
const DUMMY_DISTANCE := 120.0
## [count, radius] per ring of the cluster layout.
const CLUSTER_RINGS := [[1, 0.0], [5, 34.0], [6, 68.0]]
const WAVE_RADIUS := 420.0
const MAX_WAVE := 200

var _dummies := {}                       # enemy generation -> anchor position
var _ring := PackedFloat64Array()        # damage per completed world tick
var _head := 0
var _pending := 0.0

func _init() -> void:
	_ring.resize(DPS_WINDOW_TICKS)

# -------------------------------------------------------------------- DPS ---

func record_damage(amount: float) -> void:
	if is_finite(amount) and amount > 0.0:
		_pending += amount

## Close the current world tick, evicting the one from five seconds ago.
func step_tick() -> void:
	_ring[_head] = _pending
	_head = (_head + 1) % DPS_WINDOW_TICKS
	_pending = 0.0

## Damage dealt to dummies over the last 300 world ticks, per second.
func rolling_dps() -> float:
	var total := 0.0
	for v in _ring:
		total += v
	return total / (float(DPS_WINDOW_TICKS) * SessionRules.TICK_DT)

func reset_dps() -> void:
	_ring.fill(0.0)
	_head = 0
	_pending = 0.0

# ----------------------------------------------------------------- dummies ---

func is_dummy(generation: int) -> bool:
	return _dummies.has(generation)

func dummy_count() -> int:
	return _dummies.size()

## Replaces any dummies already standing with a lone target, or a packed cluster
## for area weapons, ahead of the local player. Returns how many stand.
func spawn_dummies(run: Node2D, cluster: bool) -> int:
	if not run.sandbox_mode:
		return 0
	_remove_dummies(run)
	var s: int = run.local_slot
	var reach := DUMMY_DISTANCE + (68.0 if cluster else 0.0)
	var centre: Vector2 = run.player_pos[s] + run.player_facing[s] * reach
	var type := EnemyTable.index_of(&"daemon")
	var rings: Array = CLUSTER_RINGS if cluster else [[1, 0.0]]
	for ring in rings:
		var n: int = ring[0]
		var radius: float = ring[1]
		for k in n:
			var at: Vector2 = run._spawn_at(
				centre + DetMath.unit(TAU * float(k) / float(n)) * radius)
			var i: int = run.enemies.spawn(at, Vector2.ZERO, DUMMY_HP,
				run.ENEMY_RADIUS, type)
			if i < 0:
				break
			run._spawn_enemy_state(i, DUMMY_HP)
			_dummies[run.enemies.generation[i]] = at
	run._depth_sort()
	reset_dps()
	return _dummies.size()

## Called by run._step_world between the drain and the recycle: bill what the
## dummies took this tick, then stand each one back up where it was placed.
func step_dummies(run: Node2D) -> void:
	if _dummies.is_empty():
		return
	var e: Population = run.enemies
	for i in e.count:
		var gen := e.generation[i]
		if not _dummies.has(gen):
			continue
		record_damage(DUMMY_HP - e.integrity[i])
		e.integrity[i] = DUMMY_HP
		# Held half-corrupted at most, so the exposed-corruption bonus still
		# applies but accumulation alone never flips one. A burst that does is
		# stood back up clean.
		if e.state[i] == Population.ALIVE:
			e.corruption[i] = minf(e.corruption[i],
				run.thresholds[e.type_index[i]] * 0.5)
		else:
			e.corruption[i] = 0.0
			e.state[i] = Population.ALIVE
		e.pos[i] = _dummies[gen]
		e.vel[i] = Vector2.ZERO
		e.force[i] = Vector2.ZERO
		run._knock[i] = Vector2.ZERO

func _remove_dummies(run: Node2D) -> void:
	var e: Population = run.enemies
	for i in range(e.count - 1, -1, -1):
		if _dummies.has(e.generation[i]):
			run._relocate_enemy(i, e.count - 1)
			e.despawn(i)
	_dummies.clear()

# ------------------------------------------------------------------- arena ---

## A ring of `count` of one enemy type around the local player, at this run's
## integrity scaling. Boss rows are refused: a boss kill clears the subnet and
## can win the campaign. Returns how many spawned.
func spawn_test_wave(run: Node2D, type_index: int, count: int) -> int:
	if not run.sandbox_mode or type_index < 0 or type_index >= run.enemy_types.size():
		return 0
	var t = run.enemy_types[type_index]
	if t.id in EnemyTable.BOSS_IDS:
		return 0
	var n := clampi(count, 0, MAX_WAVE)
	var centre: Vector2 = run.player_pos[run.local_slot]
	var radius: float = 26.0 if run._is_miniboss(type_index) else run.ENEMY_RADIUS
	var hp: float = t.integrity * run._hp_mult()
	var made := 0
	for k in n:
		var at: Vector2 = run._spawn_at(
			centre + DetMath.unit(TAU * float(k) / float(n)) * WAVE_RADIUS)
		if type_index == run.WORM_TYPE:
			if not run._spawn_worm(at):
				break
		else:
			var i: int = run.enemies.spawn(at, Vector2.ZERO, hp, radius, type_index)
			if i < 0:
				break
			run._spawn_enemy_state(i, hp, t.behaviour)
		made += 1
	run._depth_sort()
	return made

## Empty every pool, the caches and the DPS window. Tail-only despawns, so no
## parallel array needs relocating.
func clear_arena(run: Node2D) -> void:
	if not run.sandbox_mode:
		return
	for pool in [run.enemies, run.projectiles, run.hostiles, run.shards, run.botnet]:
		while pool.count > 0:
			pool.despawn(pool.count - 1)
	run._worm_trail.clear()
	run._worm_cursor.clear()
	run._pending_splits.clear()
	run.caches.reset()
	run._magnet_slot = -1
	run._magnet_timer = 0.0
	_dummies.clear()
	reset_dps()

# ------------------------------------------------------------------- build ---

## Put `mod_id` at `rank` into exploit row `row` of `slot`, in the column its
## type names. One id, one slot: a copy elsewhere moves. `rank <= 0` removes it.
## Refused (false, board unchanged) for an unknown or fused id, a trigger under
## a fused head, or an edit that would leave nothing firing on its own.
func set_slot_module(run: Node2D, slot: int, row: int, mod_id: StringName,
		rank: int) -> bool:
	var lo := _editable(run, slot)
	if lo == null or row < 0 or row >= Loadout.MAX_EXPLOITS:
		return false
	var m: Module = ModuleTable.by_id().get(mod_id)
	if m == null:
		return false
	var before := _board(lo)
	_remove(lo, mod_id)
	if rank > 0:
		var col := Exploit.slot_index_of(m.slot)
		_grow(lo, row)
		var ex: Exploit = lo.exploits[row]
		if col == 1 and ex.head_is_fused():
			_restore(lo, before)
			return false
		ex.set_at(col, null)
		lo.place_at(m, row, col, rank)
	return _commit(run, slot, lo, before)

## Assemble `fused_id`'s recipe on row `row` and fuse it through the ordinary
## rules, so a refusal is the same one a real run gives (an event-triggered
## fusion cannot replace the only weapon that fires on its own).
func apply_fusion(run: Node2D, slot: int, row: int, fused_id: StringName) -> bool:
	var lo := _editable(run, slot)
	if lo == null or row < 0 or row >= Loadout.MAX_EXPLOITS \
			or not run._recipe_index.has(fused_id):
		return false
	var rec: RecipeTable.Recipe = run._recipes[run._recipe_index[fused_id]]
	var parts := [rec.vector_id, rec.trigger_id, rec.payload_id]
	var table := ModuleTable.by_id()
	var before := _board(lo)
	_remove(lo, fused_id)
	for id in parts:
		_remove(lo, id)
	_grow(lo, row)
	for col in parts.size():
		lo.exploits[row].set_at(col,
			EquippedModule.new(table[parts[col]], Exploit.FUSION_MIN_RANK))
	if not lo.can_fuse(row, rec.fused):
		_restore(lo, before)
		return false
	lo.fuse(row, rec.fused)
	return _commit(run, slot, lo, before)

## Become `program_id` exactly as a new run would: its starter build, sheet,
## skill and passive. The assembled board is replaced.
func switch_program(run: Node2D, slot: int, program_id: String) -> bool:
	if _editable(run, slot) == null or not program_id in ProgramTable.IDS:
		return false
	run._apply_program(slot, program_id, run._session.profile(slot)["counters"])
	run._skill_cd[slot] = 0.0
	run._skill_active[slot] = 0.0
	run._virus_aura_acc[slot] = 0.0
	run.player_shield[slot] = 0.0
	run._low_armed[slot] = 1
	run._recompile(slot)
	reset_dps()
	return true

func _editable(run: Node2D, slot: int) -> Loadout:
	if not run.sandbox_mode or slot < 0 or slot >= run.loadouts.size():
		return null
	return run.loadouts[slot]

func _commit(run: Node2D, slot: int, lo: Loadout, before: Array) -> bool:
	if lo._auto_fire_count() < 1:
		_restore(lo, before)
		return false
	run._recompile(slot)
	return true

static func _grow(lo: Loadout, row: int) -> void:
	while lo.exploits.size() <= row:
		lo.exploits.append(Exploit.new())

static func _board(lo: Loadout) -> Array:
	var out := []
	for ex in lo.exploits:
		out.append([ex.vector, ex.trigger, ex.payloads[0]])
	return out

static func _restore(lo: Loadout, board: Array) -> void:
	lo.exploits.resize(board.size())
	for i in board.size():
		lo.exploits[i].vector = board[i][0]
		lo.exploits[i].trigger = board[i][1]
		lo.exploits[i].payloads[0] = board[i][2]

static func _remove(lo: Loadout, id: StringName) -> void:
	for ex in lo.exploits:
		for col in Exploit.SLOT_COUNT:
			var em: EquippedModule = ex.at(col)
			if em != null and em.module.id == id:
				ex.set_at(col, null)
