extends Node
## Local image-understanding path via an Ollama VISION model (default: moondream).
## Given a furniture photo it answers "what is this?" — the closest of our built-in
## fit types plus a short free-form label — which room.gd uses to auto-pick the
## IMAGE → 3D "fit as" type and name the object before TripoSR reconstructs the mesh.
##
## Mirrors ollama_client.gd: configure() / a request method / a `completed` signal,
## and like every other backend it is best-effort — any failure is reported, never
## fatal, so the caller just falls back to the manually chosen fit type.
##
##   completed -> { ok: bool, id: int, item: String, label: String, error: String }
##
## Uses Ollama's structured outputs (`format` is a JSON schema): `item` is grammar-
## constrained to one of our types, so even a tiny model returns a usable value.
## The image is sent to the local Ollama server only — it never leaves the machine.

signal completed(result: Dictionary)

const FurnitureLibrary := preload("res://scripts/furniture_library.gd")

# The model must answer with one of our fit types; `label` is free text (the real
# name it sees, e.g. "wooden dining chair"), used only to name the placed object.
# (Tried emitting `label` before `item` so the model would "describe then classify",
# but with a model this small it measurably hurt accuracy — keep `item` first.)
const SCHEMA := {
	"type": "object",
	"properties": {
		"item": {"type": "string", "enum": FurnitureLibrary.ITEMS},
		"label": {"type": "string"},
	},
	"required": ["item", "label"],
}

const PROMPT := "This image shows a single piece of furniture. Identify it. " \
	+ "Set \"item\" to the closest matching category from the allowed list, and " \
	+ "\"label\" to a short plain-English name for it (2-4 words, e.g. \"wooden dining chair\"). " \
	+ "Answer only with the JSON."

# Loose synonyms, in case a model slips a near-miss past the schema (older Ollama
# builds don't always enforce the enum). Mapped to one of FurnitureLibrary.ITEMS.
const SYNONYMS := {
	"couch": "sofa", "settee": "sofa", "loveseat": "sofa",
	"stool": "chair", "armchair": "chair", "seat": "chair", "recliner": "chair",
	"desk": "table", "coffee table": "table", "nightstand": "table", "dining table": "table",
	"mattress": "bed", "cot": "bed",
	"light": "lamp", "lampshade": "lamp", "floor lamp": "lamp",
	"bookshelf": "shelf", "bookcase": "shelf", "cabinet": "shelf", "cupboard": "shelf", "wardrobe": "shelf",
}

var host := "http://localhost:11434"
var model := "moondream"
var enabled := true

var _http: HTTPRequest
var _busy := false
var _id := -1


func _ready() -> void:
	_http = HTTPRequest.new()
	add_child(_http)
	_http.timeout = 120.0   # a cold vision-model load can be slow the first time
	_http.request_completed.connect(_on_request_completed)


func configure(h: String, m: String, on: bool) -> void:
	host = h.strip_edges().trim_suffix("/")
	if m.strip_edges() != "":
		model = m.strip_edges()
	enabled = on and host != ""


## Ask the model to identify the furniture in `image_bytes` for request `id`.
func identify(id: int, image_bytes: PackedByteArray) -> void:
	if not enabled or _busy:
		completed.emit({"ok": false, "id": id, "item": "", "label": "", "error": "busy_or_disabled"})
		return
	if image_bytes.is_empty():
		completed.emit({"ok": false, "id": id, "item": "", "label": "", "error": "empty_image"})
		return
	_busy = true
	_id = id

	# Ollama takes the image as base64 on the message's `images` array.
	var b64 := Marshalls.raw_to_base64(image_bytes)
	var body := {
		"model": model,
		"stream": false,
		"format": SCHEMA,
		"keep_alive": "30m",
		"options": {
			"temperature": 0.0,
			"seed": 42,          # deterministic: the same photo maps the same way
			"num_predict": 128,  # the JSON is tiny
		},
		"messages": [
			{"role": "user", "content": PROMPT, "images": [b64]},
		],
	}
	var headers := ["content-type: application/json"]
	var err := _http.request(host + "/api/chat", headers, HTTPClient.METHOD_POST, JSON.stringify(body))
	if err != OK:
		_busy = false
		completed.emit({"ok": false, "id": id, "item": "", "label": "", "error": "request_error_%d" % err})


func _on_request_completed(result: int, code: int, _headers: PackedStringArray, bytes: PackedByteArray) -> void:
	_busy = false

	if result != HTTPRequest.RESULT_SUCCESS:
		completed.emit({"ok": false, "id": _id, "item": "", "label": "", "error": "ollama_unreachable"})
		return

	var data = JSON.parse_string(bytes.get_string_from_utf8())
	if typeof(data) != TYPE_DICTIONARY:
		completed.emit({"ok": false, "id": _id, "item": "", "label": "", "error": "unparseable_response"})
		return

	if code != 200:
		var msg := "http_%d" % code
		if data.has("error"):
			msg = str(data["error"])
			if msg.to_lower().contains("not found"):
				msg = "vision model '%s' not pulled — run: ollama pull %s" % [model, model]
		completed.emit({"ok": false, "id": _id, "item": "", "label": "", "error": msg})
		return

	var content := ""
	if data.has("message") and data["message"] is Dictionary:
		content = str(data["message"].get("content", ""))
	var parsed = JSON.parse_string(content)
	if typeof(parsed) != TYPE_DICTIONARY:
		completed.emit({"ok": false, "id": _id, "item": "", "label": "", "error": "no_json"})
		return

	var item := _map_item(str(parsed.get("item", "")))
	var label := _tidy_label(str(parsed.get("label", "")))
	completed.emit({"ok": true, "id": _id, "item": item, "label": label, "error": ""})


## Keep the object name short and clean (the model occasionally returns a sentence).
func _tidy_label(raw: String) -> String:
	var s := raw.strip_edges().trim_prefix("a ").trim_prefix("an ").trim_prefix("the ")
	var words := s.split(" ", false)
	if words.size() > 5:
		s = " ".join(words.slice(0, 5))
	return s


## Normalise the model's answer to one of FurnitureLibrary.ITEMS, or "" if it can't
## be mapped (the caller then keeps the manually chosen fit type).
func _map_item(raw: String) -> String:
	var s := raw.strip_edges().to_lower()
	if s in FurnitureLibrary.ITEMS:
		return s
	if SYNONYMS.has(s):
		return SYNONYMS[s]
	# A phrase like "a small wooden chair": match on any known word it contains.
	for key in SYNONYMS:
		if s.contains(key):
			return SYNONYMS[key]
	for known in FurnitureLibrary.ITEMS:
		if s.contains(known):
			return known
	return ""
