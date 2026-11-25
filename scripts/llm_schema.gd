extends RefCounted
## The single source of truth for the LLM action schema and prompt, shared by
## claude_client.gd and ollama_client.gd so the two backends stay identical. The
## offline CommandParser emits the same shape by hand.
##
## An action is:
##   op        : add | move | remove
##   item      : one of the six built-in types (also the fallback if a custom
##               model fails to load, and what the auto-fit size is based on)
##   wall/slot : coarse placement (north/south/east/west/center + left/center/right)
##   x, z      : exact floor coordinates in metres (null unless the user is exact)
##   rotation_deg : yaw in degrees, 0 = facing into the room (null = default)
##   scale     : size multiplier (null = normal / auto-fit)
##   label     : a display name for a specific/custom object (null = use item)
##   model     : URL or path to a .glb/.gltf to load instead of the box primitive

const CommandParser := preload("res://scripts/command_parser.gd")

const ITEMS := ["sofa", "chair", "table", "bed", "lamp", "shelf"]
const WALLS := ["north", "south", "east", "west", "center"]
const SLOTS := ["left", "center", "right"]
const OPS := ["add", "move", "remove"]
const COORD_LIMIT := 1.9   # keep exact x/z inside the 4 m room

const SCHEMA := {
	"type": "object",
	"properties": {
		"actions": {
			"type": "array",
			"items": {
				"type": "object",
				"properties": {
					"op": {"type": "string", "enum": ["add", "move", "remove"]},
					"item": {"type": "string", "enum": ["sofa", "chair", "table", "bed", "lamp", "shelf"]},
					"wall": {"type": "string", "enum": ["north", "south", "east", "west", "center"]},
					"slot": {"type": "string", "enum": ["left", "center", "right"]},
					"x": {"type": ["number", "null"]},
					"z": {"type": ["number", "null"]},
					"rotation_deg": {"type": ["number", "null"]},
					"scale": {"type": ["number", "null"]},
					"label": {"type": ["string", "null"]},
					"model": {"type": ["string", "null"]},
					"room": {"type": ["string", "null"]},
				},
				"required": ["op", "item", "wall", "slot", "x", "z", "rotation_deg", "scale", "label", "model", "room"],
				"additionalProperties": false,
			},
		},
	},
	"required": ["actions"],
	"additionalProperties": false,
}

const SYSTEM := """You place, move, or remove furniture in ONE square room. Reply with ONLY JSON matching the schema — no prose.

Room layout (viewed from above): north = back wall, south = front wall, east = right wall, west = left wall, center = the middle of the room. slot is the spot along a wall: left, center, or right. The floor is 4 m square; x runs east (+) to west (-) and z runs south (+) to north (-), each from about -1.8 to 1.8, with (0,0) at the center.

Per action:
- op: "add" (default), "move", or "remove".
- item: the closest of sofa, chair, table, bed, lamp, shelf. Map synonyms: couch/settee -> sofa; desk/dining table -> table; bookshelf/bookcase/shelves -> shelf; armchair/stool/seat -> chair; floor lamp/light -> lamp. Even when a model URL is given, still pick the nearest item (it sets the size and is the fallback).
- wall + slot: where it goes. This is the normal way to place things.
- x, z: fill in ONLY when the user gives an exact position or coordinates; otherwise null, and use wall + slot.
- rotation_deg: yaw in degrees (0 = facing into the room). null unless the user asks to turn, rotate, or face it somewhere (e.g. "facing the window" -> pick a sensible angle).
- scale: size multiplier — 2 = twice as big, 0.5 = half. Read "big/large" as 1.5, "huge" as 2, "small" as 0.6, "tiny" as 0.4. null for normal size.
- label: a short name when the user names a specific object (e.g. "reading lamp", "potted plant"); otherwise null.
- model: a URL (ending .glb or .gltf) or a local file path when the user provides one to download or load; otherwise null.
- room: a single letter (A, B, C, …) when a floor plan is loaded and the user names a room ("in room B", "put it in C"); otherwise null. The context lists the available room letters. When a room is given, wall/slot still choose the spot inside that room.

Rules:
- Emit exactly one action per thing the user asks to place, move, or remove — and NOTHING for things they only mention or already have. "add a lamp" = 1 action; "add a lamp and a chair" = 2.
- op is "add" unless the user clearly asks to reposition/rotate something already in the room (move) or take it away (remove).
- For an add with no wall named, use north, slot center.
- Match the user's direction exactly: back=north, front=south, right=east, left=west. "corner" = north + left.
- If the user refers to something already in the room ("it", "the sofa", "that chair"), use op "move" or "remove" and match it by item or label.
- Leave x, z, rotation_deg, scale, label, and model as null unless the user is explicit. Do not invent coordinates.
Output strictly the JSON object, nothing else."""

## Few-shot examples steer small local models (llama3.2) toward the exact shape.
## Each pair is a user line and the assistant JSON it should have produced.
const EXAMPLES := [
	{
		"user": "put a cosy armchair in the left corner",
		"assistant": {"actions": [
			{"op": "add", "item": "chair", "wall": "north", "slot": "left", "x": null, "z": null, "rotation_deg": null, "scale": null, "label": null, "model": null, "room": null},
		]},
	},
	{
		"user": "add a big bookshelf on the right wall and move the sofa to the front",
		"assistant": {"actions": [
			{"op": "add", "item": "shelf", "wall": "east", "slot": "center", "x": null, "z": null, "rotation_deg": null, "scale": 1.5, "label": null, "model": null, "room": null},
			{"op": "move", "item": "sofa", "wall": "south", "slot": "center", "x": null, "z": null, "rotation_deg": null, "scale": null, "label": null, "model": null, "room": null},
		]},
	},
	{
		"user": "load a plant from https://example.com/plant.glb in the middle",
		"assistant": {"actions": [
			{"op": "add", "item": "lamp", "wall": "center", "slot": "center", "x": null, "z": null, "rotation_deg": null, "scale": null, "label": "plant", "model": "https://example.com/plant.glb", "room": null},
		]},
	},
	{
		"user": "place a table at x 1.2 z -0.5 turned 45 degrees",
		"assistant": {"actions": [
			{"op": "add", "item": "table", "wall": "center", "slot": "center", "x": 1.2, "z": -0.5, "rotation_deg": 45.0, "scale": null, "label": null, "model": null, "room": null},
		]},
	},
	{
		"user": "remove the lamp",
		"assistant": {"actions": [
			{"op": "remove", "item": "lamp", "wall": "north", "slot": "center", "x": null, "z": null, "rotation_deg": null, "scale": null, "label": null, "model": null, "room": null},
		]},
	},
	{
		"user": "move it to the right",
		"assistant": {"actions": [
			{"op": "move", "item": "sofa", "wall": "north", "slot": "right", "x": null, "z": null, "rotation_deg": null, "scale": null, "label": null, "model": null, "room": null},
		]},
	},
	{
		"user": "put a tiny stool in the middle of the room and a desk against the left wall",
		"assistant": {"actions": [
			{"op": "add", "item": "chair", "wall": "center", "slot": "center", "x": null, "z": null, "rotation_deg": null, "scale": 0.4, "label": null, "model": null, "room": null},
			{"op": "add", "item": "table", "wall": "west", "slot": "center", "x": null, "z": null, "rotation_deg": null, "scale": null, "label": null, "model": null, "room": null},
		]},
	},
	{
		"user": "put a sofa in room B and a lamp in the corner of room C",
		"assistant": {"actions": [
			{"op": "add", "item": "sofa", "wall": "north", "slot": "center", "x": null, "z": null, "rotation_deg": null, "scale": null, "label": null, "model": null, "room": "B"},
			{"op": "add", "item": "lamp", "wall": "north", "slot": "left", "x": null, "z": null, "rotation_deg": null, "scale": null, "label": null, "model": null, "room": "C"},
		]},
	},
	{
		"user": "I love this room",
		"assistant": {"actions": []},
	},
]


# --- Output normalisation -------------------------------------------------

## Clean and ground the raw actions a model returned. Small local models emit
## schema-valid JSON but with wrong VALUES — out-of-range coords, string numbers,
## a misread direction. This repairs each action to safe values and, for a single
## action, overrides fields the user stated explicitly in their own words (which a
## tiny model often gets wrong). Returns the cleaned Array.
static func normalize_actions(raw: Array, text: String) -> Array:
	var out: Array = []
	for r in raw:
		if typeof(r) == TYPE_DICTIONARY:
			out.append(_clean_action(r))
	# Grounding is only safe for a single action: with several, we can't tell which
	# the user's "east" or "big" referred to, so we trust the model's split.
	if out.size() == 1:
		_ground(out[0], text)
	return out


static func _clean_action(r: Dictionary) -> Dictionary:
	var op := str(r.get("op", "add")).strip_edges().to_lower()
	if not OPS.has(op):
		op = "add"
	var wall := str(r.get("wall", "north")).strip_edges().to_lower()
	if not WALLS.has(wall):
		wall = "north"
	var slot := str(r.get("slot", "center")).strip_edges().to_lower()
	if not SLOTS.has(slot):
		slot = "center"

	# item must be one of the six; map a synonym or fall back to table.
	var item := str(r.get("item", "")).strip_edges().to_lower()
	if not ITEMS.has(item):
		item = str(CommandParser.ITEM_WORDS.get(item, "table"))

	var x = _coord_or_null(r.get("x", null))
	var z = _coord_or_null(r.get("z", null))
	# Exact placement needs BOTH coordinates; one alone is meaningless.
	if x == null or z == null:
		x = null
		z = null

	return {
		"op": op,
		"item": item,
		"wall": wall,
		"slot": slot,
		"x": x,
		"z": z,
		"rotation_deg": _num_or_null(r.get("rotation_deg", null)),
		"scale": _scale_or_null(r.get("scale", null)),
		"label": _str_or_null(r.get("label", null)),
		"model": _str_or_null(r.get("model", null)),
		"room": _room_or_null(r.get("room", null)),
	}


## Override the cleaned action with any signal the user stated unambiguously. A
## non-null signal is always a better source of truth than a 3B model's guess.
static func _ground(a: Dictionary, text: String) -> void:
	var sig := CommandParser.detect_signals(text)
	if sig["op"] != null and sig["op"] != "":
		a["op"] = sig["op"]
	if sig["item"] != null and sig["item"] != "":
		a["item"] = sig["item"]
	if sig["wall"] != null and sig["wall"] != "":
		a["wall"] = sig["wall"]
	if sig["slot"] != null and sig["slot"] != "":
		a["slot"] = sig["slot"]
	if sig["scale"] != null:
		a["scale"] = sig["scale"]
	if sig["rotation_deg"] != null:
		a["rotation_deg"] = sig["rotation_deg"]
	if sig["x"] != null and sig["z"] != null:
		a["x"] = sig["x"]
		a["z"] = sig["z"]
		a["wall"] = "center"
	if sig["model"] != null and sig["model"] != "":
		a["model"] = sig["model"]
	if sig["room"] != null and sig["room"] != "":
		a["room"] = sig["room"]


static func _num_or_null(v) -> Variant:
	if typeof(v) == TYPE_FLOAT or typeof(v) == TYPE_INT:
		return float(v)
	if typeof(v) == TYPE_STRING and (v as String).strip_edges().is_valid_float():
		return (v as String).strip_edges().to_float()
	return null


static func _coord_or_null(v) -> Variant:
	var n = _num_or_null(v)
	return clampf(float(n), -COORD_LIMIT, COORD_LIMIT) if n != null else null


static func _scale_or_null(v) -> Variant:
	var n = _num_or_null(v)
	if n == null or float(n) <= 0.0:
		return null
	return clampf(float(n), 0.2, 5.0)


static func _str_or_null(v) -> Variant:
	if typeof(v) == TYPE_STRING and (v as String).strip_edges() != "":
		return (v as String).strip_edges()
	return null


## A room reference is a single letter; normalise to upper-case, else null.
static func _room_or_null(v) -> Variant:
	if typeof(v) != TYPE_STRING:
		return null
	var s := (v as String).strip_edges().to_upper()
	if s.length() == 1 and s >= "A" and s <= "Z":
		return s
	return null


## Combine the live room description with the user's request into one user turn,
## so "move it left" or "the chair" has something to refer to.
static func user_content(text: String, context: String) -> String:
	if context.strip_edges() == "":
		return text
	return "Currently in the room: %s\n\nRequest: %s" % [context, text]
