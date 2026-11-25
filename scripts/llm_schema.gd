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
				},
				"required": ["op", "item", "wall", "slot", "x", "z", "rotation_deg", "scale", "label", "model"],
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

Rules: emit one action per thing the user asks to place, move, or remove — and nothing for things they only mention. For an add with no wall named, use north. If the user refers to something already in the room ("it", "the sofa"), match it by item or label. Output strictly the JSON object."""

## Few-shot examples steer small local models (llama3.2) toward the exact shape.
## Each pair is a user line and the assistant JSON it should have produced.
const EXAMPLES := [
	{
		"user": "put a cosy armchair in the left corner",
		"assistant": {"actions": [
			{"op": "add", "item": "chair", "wall": "north", "slot": "left", "x": null, "z": null, "rotation_deg": null, "scale": null, "label": null, "model": null},
		]},
	},
	{
		"user": "add a big bookshelf on the right wall and move the sofa to the front",
		"assistant": {"actions": [
			{"op": "add", "item": "shelf", "wall": "east", "slot": "center", "x": null, "z": null, "rotation_deg": null, "scale": 1.5, "label": null, "model": null},
			{"op": "move", "item": "sofa", "wall": "south", "slot": "center", "x": null, "z": null, "rotation_deg": null, "scale": null, "label": null, "model": null},
		]},
	},
	{
		"user": "load a plant from https://example.com/plant.glb in the middle",
		"assistant": {"actions": [
			{"op": "add", "item": "lamp", "wall": "center", "slot": "center", "x": null, "z": null, "rotation_deg": null, "scale": null, "label": "plant", "model": "https://example.com/plant.glb"},
		]},
	},
	{
		"user": "place a table at x 1.2 z -0.5 turned 45 degrees",
		"assistant": {"actions": [
			{"op": "add", "item": "table", "wall": "center", "slot": "center", "x": 1.2, "z": -0.5, "rotation_deg": 45.0, "scale": null, "label": null, "model": null},
		]},
	},
]


## Combine the live room description with the user's request into one user turn,
## so "move it left" or "the chair" has something to refer to.
static func user_content(text: String, context: String) -> String:
	if context.strip_edges() == "":
		return text
	return "Currently in the room: %s\n\nRequest: %s" % [context, text]
