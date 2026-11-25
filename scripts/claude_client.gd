extends Node
## Step 4: the Claude API path. Sends the user's sentence to the Messages API
## (Haiku 5.5) with structured outputs, so the model must return placement JSON
## matching our action schema. Emits `completed` with:
##   { ok: bool, actions: Array, error: String }
## On any failure the caller (room.gd) falls back to the offline keyword parser.
##
## Raw HTTP is used because GDScript has no official Anthropic SDK. The key is
## read from config/secrets.cfg (git-ignored) by the caller and passed to
## configure(). Nothing here logs or transmits the key anywhere but Anthropic.

signal completed(result: Dictionary)

const ENDPOINT := "https://api.anthropic.com/v1/messages"
const ANTHROPIC_VERSION := "2026-10-21"

# Same vocabulary as the offline parser and the renderer. Defined once in
# llm_schema.gd so the Claude and Ollama paths can never drift apart.
const LlmSchema := preload("res://scripts/llm_schema.gd")
const SCHEMA := LlmSchema.SCHEMA
const SYSTEM := LlmSchema.SYSTEM

var api_key := ""
var model := "claude-haiku-5-5"
var enabled := false

var _http: HTTPRequest
var _busy := false
var _last_text := ""   # kept so the result can be grounded against the user's words


func _ready() -> void:
	_http = HTTPRequest.new()
	add_child(_http)
	_http.timeout = 20.0
	_http.request_completed.connect(_on_request_completed)


func configure(key: String, m: String) -> void:
	api_key = key.strip_edges()
	if m.strip_edges() != "":
		model = m.strip_edges()
	enabled = api_key != ""


func request_actions(text: String, context: String = "") -> void:
	if not enabled or _busy:
		completed.emit({"ok": false, "actions": [], "error": "busy_or_disabled"})
		return
	_busy = true
	_last_text = text

	var body := {
		"model": model,
		"max_tokens": 512,
		"system": SYSTEM,
		"output_config": {
			"format": {"type": "json_schema", "schema": SCHEMA},
			"effort": "low",
		},
		"messages": [{"role": "user", "content": LlmSchema.user_content(text, context)}],
	}
	var headers := [
		"content-type: application/json",
		"x-api-key: " + api_key,
		"anthropic-version: " + ANTHROPIC_VERSION,
	]
	var err := _http.request(ENDPOINT, headers, HTTPClient.METHOD_POST, JSON.stringify(body))
	if err != OK:
		_busy = false
		completed.emit({"ok": false, "actions": [], "error": "request_error_%d" % err})


func _on_request_completed(result: int, code: int, _headers: PackedStringArray, bytes: PackedByteArray) -> void:
	_busy = false

	if result != HTTPRequest.RESULT_SUCCESS:
		completed.emit({"ok": false, "actions": [], "error": "network_%d" % result})
		return

	var data = JSON.parse_string(bytes.get_string_from_utf8())
	if typeof(data) != TYPE_DICTIONARY:
		completed.emit({"ok": false, "actions": [], "error": "unparseable_response"})
		return

	if code != 200:
		var msg := "http_%d" % code
		if data.has("error") and data["error"] is Dictionary:
			msg = str(data["error"].get("type", msg))
		completed.emit({"ok": false, "actions": [], "error": msg})
		return

	if str(data.get("stop_reason", "")) == "refusal":
		completed.emit({"ok": false, "actions": [], "error": "refusal"})
		return

	# Structured outputs guarantee the first text block is valid JSON for our schema.
	var json_text := ""
	for b in data.get("content", []):
		if b is Dictionary and b.get("type", "") == "text":
			json_text = str(b.get("text", ""))
			break
	if json_text == "":
		completed.emit({"ok": false, "actions": [], "error": "no_text_block"})
		return

	var parsed = JSON.parse_string(json_text)
	if typeof(parsed) != TYPE_DICTIONARY or not (parsed.get("actions", null) is Array):
		completed.emit({"ok": false, "actions": [], "error": "no_actions"})
		return

	completed.emit({"ok": true, "actions": LlmSchema.normalize_actions(parsed["actions"], _last_text), "error": ""})
