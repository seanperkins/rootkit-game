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
	var ox := c.x - RADIUS
	var oy := c.y - RADIUS
	_ox = ox
	_oy = oy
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
	var x_min := maxi(0, -ox)
	var x_max := mini(SIDE - 1, tw - 1 - ox)
	var y_min := maxi(0, -oy)
	var y_max := mini(SIDE - 1, th - 1 - oy)
	var slx := c.x - ox
	var sly := c.y - oy
	var start := sly * SIDE + slx
	_dist[start] = 0
	# Pack (ly << 8) | lx so popping costs zero divisions or modulos (SIDE=49 < 256).
	_queue[0] = (sly << 8) | slx
	var head := 0
	var tail := 1
	if not has_voided:
		while head < tail:
			var packed := _queue[head]
			head += 1
			var lx := packed & 0xFF
			var ly := packed >> 8
			var idx := ly * SIDE + lx
			var nd := _dist[idx] + 1
			var ci := (ly + oy) * tw + (lx + ox)
			if lx < x_max:
				var ni := idx + 1
				if _dist[ni] > nd and solid[ci + 1] == 0:
					_dist[ni] = nd
					_queue[tail] = (ly << 8) | (lx + 1)
					tail += 1
			if lx > x_min:
				var ni := idx - 1
				if _dist[ni] > nd and solid[ci - 1] == 0:
					_dist[ni] = nd
					_queue[tail] = (ly << 8) | (lx - 1)
					tail += 1
			if ly < y_max:
				var ni := idx + SIDE
				if _dist[ni] > nd and solid[ci + tw] == 0:
					_dist[ni] = nd
					_queue[tail] = ((ly + 1) << 8) | lx
					tail += 1
			if ly > y_min:
				var ni := idx - SIDE
				if _dist[ni] > nd and solid[ci - tw] == 0:
					_dist[ni] = nd
					_queue[tail] = ((ly - 1) << 8) | lx
					tail += 1
	else:
		while head < tail:
			var packed := _queue[head]
			head += 1
			var lx := packed & 0xFF
			var ly := packed >> 8
			var idx := ly * SIDE + lx
			var nd := _dist[idx] + 1
			var ci := (ly + oy) * tw + (lx + ox)
			if lx < x_max:
				var ni := idx + 1
				var nci := ci + 1
				if _dist[ni] > nd and solid[nci] == 0 and voided[nci] == 0:
					_dist[ni] = nd
					_queue[tail] = (ly << 8) | (lx + 1)
					tail += 1
			if lx > x_min:
				var ni := idx - 1
				var nci := ci - 1
				if _dist[ni] > nd and solid[nci] == 0 and voided[nci] == 0:
					_dist[ni] = nd
					_queue[tail] = (ly << 8) | (lx - 1)
					tail += 1
			if ly < y_max:
				var ni := idx + SIDE
				var nci := ci + tw
				if _dist[ni] > nd and solid[nci] == 0 and voided[nci] == 0:
					_dist[ni] = nd
					_queue[tail] = ((ly + 1) << 8) | lx
					tail += 1
			if ly > y_min:
				var ni := idx - SIDE
				var nci := ci - tw
				if _dist[ni] > nd and solid[nci] == 0 and voided[nci] == 0:
					_dist[ni] = nd
					_queue[tail] = ((ly - 1) << 8) | lx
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
