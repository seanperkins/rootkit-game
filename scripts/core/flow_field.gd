class_name FlowField extends RefCounted

## A breadth-first distance field flooding out from the player, over a window
## that follows them — the same shape as `Grid`, and for the same reason: the
## campaign is one map five arenas wide and almost none of it matters to
## something standing next to you.
##
## This exists for BOSSES. Ordinary enemies chase the straight line and shove
## through each other, and a hundred of them snagging on a wall reads as a
## swarm behaving like a swarm. A mini-boss doing it reads as broken — it is one
## object, the player is watching it, and a set-piece stuck on a corner for
## fifteen seconds is the fight not happening.
##
## Pure: it takes a Terrain and reads it, and holds no node reference.

## Half-width in cells. 24 each way at CELL 32 covers 1536px, comfortably past
## the 620px a mini-boss spawns at and the ~1150 a straggler is recycled from.
const RADIUS := 24
const SIDE := RADIUS * 2 + 1
## Anything at or above this never had a path — walls, and cells the flood could
## not reach.
const UNREACHED := 1 << 28

const DX4 := [1, -1, 0, 0]
const DY4 := [0, 0, 1, -1]

var _dist: PackedInt32Array = PackedInt32Array()
var _queue: PackedInt32Array = PackedInt32Array()
## Window origin, in cells.
var _ox := 0
var _oy := 0
var _centre := Vector2i(-99999, -99999)
var _ready := false

## Rebuilt only when the player crosses into a new CELL, not every tick. At
## walking speed that is every few frames, and the flood is 2401 cells.
func needs_rebuild(terrain, at: Vector2) -> bool:
	return not _ready or terrain.cell_xy(at) != _centre

func rebuild(terrain, at: Vector2) -> void:
	var c: Vector2i = terrain.cell_xy(at)
	_centre = c
	_ox = c.x - RADIUS
	_oy = c.y - RADIUS
	if _dist.size() != SIDE * SIDE:
		_dist.resize(SIDE * SIDE)
	if _queue.size() != SIDE * SIDE:
		_queue.resize(SIDE * SIDE)
	_dist.fill(UNREACHED)

	var voided: PackedByteArray = terrain.voided
	var has_voided := not voided.is_empty()
	var solid: PackedByteArray = terrain.solid
	var tw: int = terrain.w
	var th: int = terrain.h
	var start := (c.y - _oy) * SIDE + (c.x - _ox)
	_dist[start] = 0
	_queue[0] = start
	var head := 0
	var tail := 1
	while head < tail:
		var idx := _queue[head]
		head += 1
		var lx := idx % SIDE
		var ly := idx / SIDE
		var nd := _dist[idx] + 1
		var gx0 := lx + _ox
		var gy0 := ly + _oy
		# Four-way, unrolled: zero temporary array allocations or Variant lookups.
		if lx + 1 < SIDE:
			var gx := gx0 + 1
			if gx >= 0 and gy0 >= 0 and gx < tw and gy0 < th:
				var ni := idx + 1
				if _dist[ni] > nd:
					var ci := gy0 * tw + gx
					if solid[ci] == 0 and (not has_voided or voided[ci] == 0):
						_dist[ni] = nd
						_queue[tail] = ni
						tail += 1
		if lx - 1 >= 0:
			var gx := gx0 - 1
			if gx >= 0 and gy0 >= 0 and gx < tw and gy0 < th:
				var ni := idx - 1
				if _dist[ni] > nd:
					var ci := gy0 * tw + gx
					if solid[ci] == 0 and (not has_voided or voided[ci] == 0):
						_dist[ni] = nd
						_queue[tail] = ni
						tail += 1
		if ly + 1 < SIDE:
			var gy := gy0 + 1
			if gx0 >= 0 and gy >= 0 and gx0 < tw and gy < th:
				var ni := idx + SIDE
				if _dist[ni] > nd:
					var ci := gy * tw + gx0
					if solid[ci] == 0 and (not has_voided or voided[ci] == 0):
						_dist[ni] = nd
						_queue[tail] = ni
						tail += 1
		if ly - 1 >= 0:
			var gy := gy0 - 1
			if gx0 >= 0 and gy >= 0 and gx0 < tw and gy < th:
				var ni := idx - SIDE
				if _dist[ni] > nd:
					var ci := gy * tw + gx0
					if solid[ci] == 0 and (not has_voided or voided[ci] == 0):
						_dist[ni] = nd
						_queue[tail] = ni
						tail += 1
	_ready = true

func _at(lx: int, ly: int) -> int:
	if lx < 0 or ly < 0 or lx >= SIDE or ly >= SIDE:
		return UNREACHED
	return _dist[ly * SIDE + lx]

## Downhill, as a unit world direction. Vector2.ZERO when there is no gradient
## to follow — outside the window, or walled in — and the caller falls back to
## the straight line, which is what the game did before this existed.
func dir_at(terrain, p: Vector2) -> Vector2:
	if not _ready:
		return Vector2.ZERO
	var c: Vector2i = terrain.cell_xy(p)
	var lx := c.x - _ox
	var ly := c.y - _oy
	if lx < 0 or ly < 0 or lx >= SIDE or ly >= SIDE:
		return Vector2.ZERO
	var here := _at(lx, ly)
	var best := here
	var bx := 0
	var by := 0
	# Eight-way for the READ, four-way for the flood: the gradient is already
	# guaranteed to run through open ground, so a diagonal step between two
	# open cells is safe and looks far less like tile-following.
	for dy in range(-1, 2):
		for dx in range(-1, 2):
			if dx == 0 and dy == 0:
				continue
			var d := _at(lx + dx, ly + dy)
			if d < best:
				best = d
				bx = dx
				by = dy
	if best >= here or (bx == 0 and by == 0):
		return Vector2.ZERO
	return Vector2(float(bx), float(by)).normalized()
