extends RefCounted
## Offline keyword parser: turns a typed sentence into placement actions.
##
## Returns { "actions": Array[Dictionary], "note": String }.
## Each action is { op, item, wall, slot, rotation_deg } — the SAME shape the
## Claude API path will return in step 4, so the renderer never needs to know
## which parser produced it. A non-empty "note" is a message to show the user
## (e.g. when nothing could be understood).

# Synonyms mapped to the canonical item name. Multi-word keys are matched first.
const ITEM_WORDS := {
	"coffee table": "table", "bookshelf": "shelf", "book shelf": "shelf",
	"bookcase": "shelf", "floor lamp": "lamp", "arm chair": "chair",
	"armchair": "chair", "couch": "sofa", "settee": "sofa", "sofa": "sofa",
	"chair": "chair", "seat": "chair", "stool": "chair", "table": "table",
	"desk": "table", "bed": "bed", "lamp": "lamp", "light": "lamp",
	"shelf": "shelf", "shelves": "shelf",
}


static func parse(text: String) -> Dictionary:
	var t := text.strip_edges().to_lower()
	if t == "":
		return {"actions": [], "note": "Type a command, e.g. \"put a sofa on the back wall\"."}

	var model := _detect_model(text)   # keep original case for URLs/paths
	var item := _detect_item(t)
	if item == "":
		if model != "":
			# A model was given but no known word — fall back to a generic base.
			item = "table"
		else:
			return {"actions": [], "note": "I couldn't spot a furniture item. Try: sofa, chair, table, bed, lamp or shelf."}

	var coords := _detect_coords(t)
	var action := {
		"op": _detect_op(t),
		"item": item,
		"wall": _detect_wall(t) if coords["x"] == null else "center",
		"slot": _detect_slot(t),
		"x": coords["x"],
		"z": coords["z"],
		"rotation_deg": _detect_rotation(t),
		"scale": _detect_scale(t),
		"label": _detect_label(t, model),
		"model": model,
		"room": _detect_room(t),
	}
	return {"actions": [action], "note": ""}


## High-confidence signals a human can read straight from the text, used to ground
## (correct) a small LLM's output. Every field is null/"" unless the user stated it
## unambiguously, so overriding the model with a non-null value is always a win.
## Returns { op, item, wall, slot, x, z, rotation_deg, scale, model }.
static func detect_signals(original: String) -> Dictionary:
	var t := original.strip_edges().to_lower()
	var model := _detect_model(original)
	var coords := _detect_coords(t)
	return {
		"op": _detect_op_opt(t),
		"item": _detect_item(t),
		"wall": _detect_wall_opt(t),
		"slot": _detect_slot_opt(t),
		"x": coords["x"],
		"z": coords["z"],
		"rotation_deg": _detect_rotation(t),
		"scale": _detect_scale(t),
		"model": model,
		"room": _detect_room(t),
	}


## A room reference like "room b", "in room C", or "into A". Returns "" if none.
static func _detect_room(t: String) -> String:
	var rx := RegEx.new()
	rx.compile("\\broom\\s+([a-z])\\b")
	var m := rx.search(t)
	if m != null:
		return m.get_string(1).to_upper()
	return ""


## Parse explicit floor coordinates: "x 1.2 z -0.5", "x=1.2, z=-0.5", "at 1,-0.5".
static func _detect_coords(t: String) -> Dictionary:
	var out := {"x": null, "z": null}
	var rx := RegEx.new()
	rx.compile("\\bx\\s*=?\\s*(-?\\d+(?:\\.\\d+)?)")
	var mx := rx.search(t)
	rx.compile("\\bz\\s*=?\\s*(-?\\d+(?:\\.\\d+)?)")
	var mz := rx.search(t)
	if mx != null and mz != null:
		out["x"] = clampf(float(mx.get_string(1)), -1.9, 1.9)
		out["z"] = clampf(float(mz.get_string(1)), -1.9, 1.9)
	return out


static func _detect_model(original: String) -> String:
	# A URL, or any whitespace-separated token that looks like a .glb/.gltf path.
	for tok in original.split(" ", false):
		var low := tok.to_lower()
		if low.begins_with("http://") or low.begins_with("https://") \
				or low.ends_with(".glb") or low.ends_with(".gltf"):
			return tok.strip_edges()
	return ""


static func _detect_scale(t: String) -> Variant:
	for w in ["huge", "giant", "enormous"]:
		if t.contains(w): return 2.0
	for w in ["big", "large", "tall"]:
		if t.contains(w): return 1.5
	for w in ["tiny", "mini"]:
		if t.contains(w): return 0.4
	for w in ["small", "little"]:
		if t.contains(w): return 0.6
	return null


static func _detect_rotation(t: String) -> Variant:
	# "rotate(d) 45", "turn 90 degrees", "at 30 deg", etc.
	var rx := RegEx.new()
	rx.compile("(-?\\d+(?:\\.\\d+)?)\\s*(?:deg|degree|degrees|°)")
	var m := rx.search(t)
	if m != null:
		return float(m.get_string(1))
	return null


static func _detect_label(t: String, model: String) -> Variant:
	# Only name a custom object (one loaded from a model) so move/remove can find
	# it; built-in items are matched by their type.
	if model == "":
		return null
	for k in ["plant", "painting", "rug", "mirror", "tv", "television", "clock", "vase", "statue", "piano"]:
		if t.contains(k):
			return k
	return null


static func _detect_op(t: String) -> String:
	for w in ["remove", "delete", "clear", "take away", "get rid"]:
		if t.contains(w):
			return "remove"
	for w in ["move", "reposition", "shift", "relocate", "rotate", "turn", "face", "spin"]:
		if t.contains(w):
			return "move"
	return "add"


## Conservative op for grounding: only verbs that unambiguously mean a given op,
## leaving "" for everything else (so the LLM's own choice stands). "rotate/turn/
## face/spin" are NOT here — they can mean "add, rotated", which only the LLM can
## tell apart from "rotate the existing one".
static func _detect_op_opt(t: String) -> String:
	for w in ["remove", "delete", "take away", "get rid of"]:
		if t.contains(w):
			return "remove"
	for w in ["move", "reposition", "relocate"]:
		if t.contains(w):
			return "move"
	return ""


static func _detect_item(t: String) -> String:
	# Longest keys first so "coffee table" beats "table".
	var keys := ITEM_WORDS.keys()
	keys.sort_custom(func(a, b): return a.length() > b.length())
	for k in keys:
		if t.contains(k):
			return ITEM_WORDS[k]
	return ""


static func _detect_wall(t: String) -> String:
	# Default: against the back wall, where furniture usually goes.
	var w := _detect_wall_opt(t)
	return w if w != "" else "north"


## Wall only when the user names a direction; "" otherwise (so grounding leaves
## the LLM's choice alone when the text is vague).
static func _detect_wall_opt(t: String) -> String:
	# Explicit "left/right wall" map to west/east before bare left/right (a slot).
	if t.contains("left wall") or t.contains("west"):
		return "west"
	if t.contains("right wall") or t.contains("east"):
		return "east"
	if t.contains("back wall") or t.contains("north"):
		return "north"
	if t.contains("front wall") or t.contains("south"):
		return "south"
	if t.contains("middle of the room") or t.contains("center of the room") \
			or t.contains("centre of the room") or t.contains("middle of the") \
			or t.contains("in the middle") or t.contains("in the center") \
			or t.contains("in the centre"):
		return "center"
	if t.contains("corner") or t.contains("back"):
		return "north"
	if t.contains("front"):
		return "south"
	return ""


static func _detect_slot(t: String) -> String:
	var s := _detect_slot_opt(t)
	return s if s != "" else "center"


## Slot only when the user names one; "" otherwise.
static func _detect_slot_opt(t: String) -> String:
	# Ignore "left wall"/"right wall" so they don't also read as a slot.
	var s := t.replace("left wall", "").replace("right wall", "")
	# A named side wins, including "right corner" / "left corner".
	if s.contains("left"):
		return "left"
	if s.contains("right"):
		return "right"
	if t.contains("corner"):
		return "left"   # a bare "corner" -> pick the left one
	if s.contains("middle") or s.contains("center") or s.contains("centre"):
		return "center"
	return ""
