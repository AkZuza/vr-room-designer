extends RefCounted
## Turns a top-down floor-plan image into labelled rooms, entirely offline.
##
## Pipeline (see analyze()):
##   1. downscale the image to an analysis grid and threshold dark pixels as walls
##   2. flood-fill the open space reachable from the border as "outside"
##   3. label the remaining enclosed open regions — each is a room
##   4. drop specks, sort rooms in reading order, name them A, B, C, …
##   5. map every room's centroid and bounds from pixels into world metres
##
## Works best on clean black-line plans (walls darker than rooms). No CV library,
## no network, no model — just pixel analysis, so it runs the same every time.
##
## Returns a Dictionary:
##   { ok, error, gw, gh, mpp, world_w, world_h,
##     state: PackedInt32Array,   # per cell: WALL(-1), OUTSIDE(-2), or room idx 1..n
##     rooms: [ { id:"A", idx:1, area, color:Color,
##                center_m:Vector2(x,z), bounds_m:Rect2(x,z,w,h) } ] }

const MAX_GRID := 128          # longest edge of the analysis grid
const WORLD_SPAN := 8.0        # metres across the longer side of the plan
const WALL_LUMA := 0.5         # luminance below this = a wall / line pixel
const MIN_ROOM_FRAC := 0.004   # discard open regions smaller than this of the grid
const WALL_HEIGHT := 2.4       # height to extrude walls when rendering

const WALL := -1
const OUTSIDE := -2
const UNLABELED := 0


static func analyze(src: Image) -> Dictionary:
	if src == null or src.get_width() == 0 or src.get_height() == 0:
		return {"ok": false, "error": "empty image"}

	var img := src.duplicate() as Image
	img.convert(Image.FORMAT_RGB8)
	var w := img.get_width()
	var h := img.get_height()
	var gw: int
	var gh: int
	if w >= h:
		gw = MAX_GRID
		gh = maxi(1, int(round(float(MAX_GRID) * h / w)))
	else:
		gh = MAX_GRID
		gw = maxi(1, int(round(float(MAX_GRID) * w / h)))
	img.resize(gw, gh, Image.INTERPOLATE_NEAREST)

	var n := gw * gh
	var state := PackedInt32Array()
	state.resize(n)
	for y in gh:
		for x in gw:
			var c := img.get_pixel(x, y)
			var lum := 0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b
			state[y * gw + x] = WALL if lum < WALL_LUMA else UNLABELED

	var rooms := _label_rooms(state, gw, gh, true)
	if rooms.is_empty():
		# No closed outer wall — everything open leaked to the border. Retry without
		# treating border-reachable space as outside, so the open area becomes rooms.
		for i in n:
			if state[i] == OUTSIDE:
				state[i] = UNLABELED
		rooms = _label_rooms(state, gw, gh, false)
	if rooms.is_empty():
		return {"ok": false, "error": "no rooms found — try a cleaner top-down plan"}

	var mpp := WORLD_SPAN / float(maxi(gw, gh))
	_finish_rooms(rooms, gw, gh, mpp)

	return {
		"ok": true, "error": "",
		"gw": gw, "gh": gh, "mpp": mpp,
		"world_w": gw * mpp, "world_h": gh * mpp,
		"state": state, "rooms": rooms,
	}


## Mark border-reachable open cells as OUTSIDE (when mark_outside), then label every
## remaining open region, rewriting `state` with room indices 1..n. Returns the kept
## rooms with pixel-space stats; specks are dropped and merged back into OUTSIDE.
static func _label_rooms(state: PackedInt32Array, gw: int, gh: int, mark_outside: bool) -> Array:
	var n := gw * gh
	if mark_outside:
		var seeds: Array[int] = []
		for x in gw:
			seeds.append(x)                      # top row
			seeds.append((gh - 1) * gw + x)      # bottom row
		for y in gh:
			seeds.append(y * gw)                 # left column
			seeds.append(y * gw + gw - 1)        # right column
		for s in seeds:
			if state[s] == UNLABELED:
				_flood(state, gw, gh, s, OUTSIDE)

	# Connected-component labelling of the leftover open cells.
	var raw: Array = []   # per component: {area, minx, miny, maxx, maxy, sumx, sumy}
	var idx := 0
	for start in n:
		if state[start] != UNLABELED:
			continue
		idx += 1
		var comp := {"idx": idx, "area": 0, "minx": gw, "miny": gh, "maxx": -1, "maxy": -1, "sumx": 0, "sumy": 0}
		var stack: Array[int] = [start]
		state[start] = idx
		while not stack.is_empty():
			var i: int = stack.pop_back()
			var cx := i % gw
			var cy := i / gw
			comp["area"] += 1
			comp["sumx"] += cx
			comp["sumy"] += cy
			comp["minx"] = mini(comp["minx"], cx)
			comp["miny"] = mini(comp["miny"], cy)
			comp["maxx"] = maxi(comp["maxx"], cx)
			comp["maxy"] = maxi(comp["maxy"], cy)
			for nb in _neighbors(i, gw, gh):
				if state[nb] == UNLABELED:
					state[nb] = idx
					stack.append(nb)
		raw.append(comp)

	# Drop specks; keep real rooms.
	var min_area := int(MIN_ROOM_FRAC * n)
	var kept: Array = []
	for comp in raw:
		if comp["area"] >= min_area:
			kept.append(comp)
		else:
			_flood_relabel(state, gw, gh, comp, OUTSIDE)

	# Reading order: top-to-bottom, then left-to-right by centroid.
	kept.sort_custom(func(a, b):
		var ay: float = float(a["sumy"]) / float(a["area"])
		var by: float = float(b["sumy"]) / float(b["area"])
		if absf(ay - by) > maxf(gw, gh) * 0.12:
			return ay < by
		return float(a["sumx"]) / float(a["area"]) < float(b["sumx"]) / float(b["area"]))

	# Renumber kept rooms 1..m in reading order and rewrite their cells.
	var remap := {}
	for i in kept.size():
		remap[kept[i]["idx"]] = i + 1
	for i in n:
		var v := state[i]
		if v > 0:
			state[i] = remap.get(v, OUTSIDE)

	var rooms: Array = []
	for i in kept.size():
		var comp = kept[i]
		rooms.append({
			"idx": i + 1,
			"id": char("A".unicode_at(0) + i),
			"area": comp["area"],
			"_minx": comp["minx"], "_miny": comp["miny"],
			"_maxx": comp["maxx"], "_maxy": comp["maxy"],
			"_cx": float(comp["sumx"]) / comp["area"],
			"_cy": float(comp["sumy"]) / comp["area"],
		})
	return rooms


## Fill the world-metre fields and a display colour onto each room.
static func _finish_rooms(rooms: Array, gw: int, gh: int, mpp: float) -> void:
	var m := rooms.size()
	for i in m:
		var r = rooms[i]
		var x0: float = (float(r["_minx"]) - gw * 0.5) * mpp
		var x1: float = (float(r["_maxx"]) + 1 - gw * 0.5) * mpp
		var z0: float = (float(r["_miny"]) - gh * 0.5) * mpp
		var z1: float = (float(r["_maxy"]) + 1 - gh * 0.5) * mpp
		r["bounds_m"] = Rect2(x0, z0, x1 - x0, z1 - z0)
		r["center_m"] = Vector2((r["_cx"] + 0.5 - gw * 0.5) * mpp, (r["_cy"] + 0.5 - gh * 0.5) * mpp)
		r["color"] = Color.from_hsv(float(i) / maxf(1.0, m), 0.5, 0.97)
		r.erase("_minx"); r.erase("_miny"); r.erase("_maxx"); r.erase("_maxy")
		r.erase("_cx"); r.erase("_cy")


static func _flood(state: PackedInt32Array, gw: int, gh: int, start: int, fill: int) -> void:
	var stack: Array[int] = [start]
	state[start] = fill
	while not stack.is_empty():
		var i: int = stack.pop_back()
		for nb in _neighbors(i, gw, gh):
			if state[nb] == UNLABELED:
				state[nb] = fill
				stack.append(nb)


## Relabel a component's cells (identified by its current idx) to `fill`.
static func _flood_relabel(state: PackedInt32Array, gw: int, gh: int, comp: Dictionary, fill: int) -> void:
	var target: int = comp["idx"]
	for y in range(comp["miny"], comp["maxy"] + 1):
		for x in range(comp["minx"], comp["maxx"] + 1):
			var i := y * gw + x
			if state[i] == target:
				state[i] = fill


static func _neighbors(i: int, gw: int, gh: int) -> Array[int]:
	var x := i % gw
	var y := i / gw
	var out: Array[int] = []
	if x > 0: out.append(i - 1)
	if x < gw - 1: out.append(i + 1)
	if y > 0: out.append(i - gw)
	if y < gh - 1: out.append(i + gw)
	return out


## Find the room whose letter matches `id` (case-insensitive); {} if none.
static func room_by_id(rooms: Array, id: String) -> Dictionary:
	var want := id.strip_edges().to_upper()
	for r in rooms:
		if str(r["id"]) == want:
			return r
	return {}
