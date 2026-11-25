extends Node
## Local LLM path via Ollama (http://localhost:11434). Mirrors claude_client.gd:
## same `configure()` / `request_actions()` / `completed` interface, so room.gd
## treats either backend identically and always falls back to the offline parser.
##
## Uses Ollama's structured outputs: the `format` field takes a JSON schema and
## the model's reply (message.content) is JSON matching it. No API key, no cloud —
## everything stays on this machine.

signal completed(result: Dictionary)

# Same action schema and prompt as the Claude client — shared in llm_schema.gd.
const LlmSchema := preload("res://scripts/llm_schema.gd")
const SCHEMA := LlmSchema.SCHEMA
const SYSTEM := LlmSchema.SYSTEM

var host := "http://localhost:11434"
var model := "llama3.2"
var enabled := false

var _http: HTTPRequest
var _busy := false
var _last_text := ""   # kept so the result can be grounded against the user's words


func _ready() -> void:
	_http = HTTPRequest.new()
	add_child(_http)
	_http.timeout = 60.0   # a cold model load can be slow
	_http.request_completed.connect(_on_request_completed)


func configure(h: String, m: String) -> void:
	host = h.strip_edges().trim_suffix("/")
	if m.strip_edges() != "":
		model = m.strip_edges()
	enabled = host != ""


func request_actions(text: String, context: String = "") -> void:
	if not enabled or _busy:
		completed.emit({"ok": false, "actions": [], "error": "busy_or_disabled"})
		return
	_busy = true
	_last_text = text

	# System prompt, then a few worked examples, then the live request. The
	# examples are what make a small model like llama3.2 reliably emit the exact
	# schema (correct enums, one action per thing, null for unused fields).
	var messages: Array = [{"role": "system", "content": SYSTEM}]
	for ex in LlmSchema.EXAMPLES:
		messages.append({"role": "user", "content": ex["user"]})
		messages.append({"role": "assistant", "content": JSON.stringify(ex["assistant"])})
	messages.append({"role": "user", "content": LlmSchema.user_content(text, context)})

	var body := {
		"model": model,
		"stream": false,
		"format": SCHEMA,
		"keep_alive": "30m",   # keep the model resident so later commands stay fast
		"options": {
			"temperature": 0.0,
			"top_p": 0.9,
			"seed": 42,           # deterministic: the same command maps the same way
			"num_ctx": 4096,      # fit the system prompt + all few-shot examples (a
			                      # smaller window would truncate them and hurt accuracy)
			"num_predict": 512,   # cap output; our JSON is small
		},
		"messages": messages,
	}
	var headers := ["content-type: application/json"]
	var err := _http.request(host + "/api/chat", headers, HTTPClient.METHOD_POST, JSON.stringify(body))
	if err != OK:
		_busy = false
		completed.emit({"ok": false, "actions": [], "error": "request_error_%d" % err})


func _on_request_completed(result: int, code: int, _headers: PackedStringArray, bytes: PackedByteArray) -> void:
	_busy = false

	if result != HTTPRequest.RESULT_SUCCESS:
		# Most commonly: the Ollama server isn't running.
		completed.emit({"ok": false, "actions": [], "error": "ollama_unreachable"})
		return

	var data = JSON.parse_string(bytes.get_string_from_utf8())
	if typeof(data) != TYPE_DICTIONARY:
		completed.emit({"ok": false, "actions": [], "error": "unparseable_response"})
		return

	if code != 200:
		var msg := "http_%d" % code
		if data.has("error"):
			msg = str(data["error"])
			# A not-pulled model is the most common first-run error — make it actionable.
			if msg.to_lower().contains("not found"):
				msg = "model '%s' not pulled — run: ollama pull %s" % [model, model]
		completed.emit({"ok": false, "actions": [], "error": msg})
		return

	var content := ""
	if data.has("message") and data["message"] is Dictionary:
		content = str(data["message"].get("content", ""))
	if content == "":
		completed.emit({"ok": false, "actions": [], "error": "empty_content"})
		return

	var parsed = JSON.parse_string(content)
	if typeof(parsed) != TYPE_DICTIONARY or not (parsed.get("actions", null) is Array):
		completed.emit({"ok": false, "actions": [], "error": "no_actions"})
		return

	completed.emit({"ok": true, "actions": LlmSchema.normalize_actions(parsed["actions"], _last_text), "error": ""})
