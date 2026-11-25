extends Node
## Single-image → 3D model path. POSTs an image's raw bytes to a local TripoSR
## service (see tools/image3d/serve.py) and receives a .glb back, which room.gd then
## loads through model_loader.gd exactly like any other custom model.
##
## Mirrors the ollama/claude client shape: configure() / request() / a `completed`
## signal — and like them it's best-effort: any failure is reported, never fatal.
##
##   completed -> { ok: bool, id: int, bytes: PackedByteArray, error: String }
##
## The service runs on this machine, so the image never leaves the laptop.

signal completed(result: Dictionary)

var host := "http://localhost:8008"
var enabled := true

var _http: HTTPRequest
var _busy := false
var _id := -1


func _ready() -> void:
	_http = HTTPRequest.new()
	add_child(_http)
	# Generation on a 4 GB GPU (or CPU fallback) can take a while — be patient.
	_http.timeout = 600.0
	_http.request_completed.connect(_on_done)


func configure(h: String) -> void:
	host = h.strip_edges().trim_suffix("/")
	enabled = host != ""


## Begin a generation for request id `id` from the raw bytes of an image file.
func request(id: int, image_bytes: PackedByteArray) -> void:
	if not enabled or _busy:
		completed.emit({"ok": false, "id": id, "bytes": PackedByteArray(), "error": "busy_or_disabled"})
		return
	if image_bytes.is_empty():
		completed.emit({"ok": false, "id": id, "bytes": PackedByteArray(), "error": "empty_image"})
		return
	_busy = true
	_id = id
	var headers := ["content-type: application/octet-stream"]
	var err := _http.request_raw(host + "/generate", headers, HTTPClient.METHOD_POST, image_bytes)
	if err != OK:
		_busy = false
		completed.emit({"ok": false, "id": id, "bytes": PackedByteArray(), "error": "request_error_%d" % err})


func _on_done(result: int, code: int, _headers: PackedStringArray, body: PackedByteArray) -> void:
	_busy = false
	if result != HTTPRequest.RESULT_SUCCESS:
		# Most commonly: the TripoSR service isn't running.
		completed.emit({"ok": false, "id": _id, "bytes": PackedByteArray(), "error": "service_unreachable"})
		return
	if code != 200:
		# The service returns a short plain-text reason on error.
		var msg := body.get_string_from_utf8().strip_edges()
		if msg == "":
			msg = "http_%d" % code
		completed.emit({"ok": false, "id": _id, "bytes": body, "error": msg})
		return
	completed.emit({"ok": true, "id": _id, "bytes": body, "error": ""})
