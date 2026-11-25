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

	var action := {
		"op": _detect_op(t),
		"item": item,
		"wall": _detect_wall(t),
		"slot": _detect_slot(t),
		"x": null,
		"z": null,
		"rotation_deg": _detect_rotation(t),
		"scale": _detect_scale(t),
		"label": _detect_label(t, model),
		"model": model,
	}
	return {"actions": [action], "note": ""}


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


static func _detect_item(t: String) -> String:
	# Longest keys first so "coffee table" beats "table".
	var keys := ITEM_WORDS.keys()
	keys.sort_custom(func(a, b): return a.length() > b.length())
	for k in keys:
		if t.contains(k):
			return ITEM_WORDS[k]
	return ""


static func _detect_wall(t: String) -> String:
	# Explicit "left/right wall" map to west/east before bare left/right (a slot).
	if t.contains("left wall") or t.contains("west"):
		return "west"
	if t.contains("right wall") or t.contains("east"):
		return "east"
	if t.contains("back") or t.contains("north"):
		return "north"
	if t.contains("front") or t.contains("south"):
		return "south"
	if t.contains("middle of the room") or t.contains("center of the room") \
			or t.contains("centre of the room") or t.contains("middle of the") \
			or t.contains("in the middle") or t.contains("in the center") \
			or t.contains("in the centre"):
		return "center"
	if t.contains("corner"):
		return "north"
	# Default: against the back wall, where furniture usually goes.
	return "north"


static func _detect_slot(t: String) -> String:
	if t.contains("corner"):
		return "left"
	# Ignore "left wall"/"right wall" so they don't also read as a slot.
	var s := t.replace("left wall", "").replace("right wall", "")
	if s.contains("left"):
		return "left"
	if s.contains("right"):
		return "right"
	if s.contains("middle") or s.contains("center") or s.contains("centre"):
		return "center"
	return "center"
