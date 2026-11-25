extends Node
## Loads a real 3D model (.glb / .gltf) for an item, from either a public URL or a
## local file path, then normalises it to the same convention the box primitives
## use: origin at floor-center, sitting on the floor (y = 0), scaled to a
## believable size for its item type (see FurnitureLibrary.TARGET).
##
## Loading is asynchronous (URLs are downloaded first), so callers pass a request
## id and listen on `loaded`:
##   { ok: bool, id: int, node: Node3D, error: String }
## room.gd keeps the placement parameters for `id` and applies them when the node
## arrives, falling back to a box primitive if the load fails.
##
## Downloaded models are untrusted data: they are parsed by Godot's glTF importer
## only (no scripts, no code execution) and never written next to our scripts.

const FurnitureLibrary := preload("res://scripts/furniture_library.gd")

signal loaded(result: Dictionary)

const MAX_BYTES := 64 * 1024 * 1024   # refuse absurdly large downloads

var _http: HTTPRequest
var _pending: Array = []   # queue of { id, source, item, scale }
var _busy := false


func _ready() -> void:
	_http = HTTPRequest.new()
	add_child(_http)
	_http.timeout = 30.0
	_http.body_size_limit = MAX_BYTES
	_http.request_completed.connect(_on_downloaded)


## Begin loading `source` (a URL or a local path) for `item`, scaled by the
## optional `scale` multiplier (null = plain auto-fit). Emits `loaded` when done.
func load_model(id: int, source: String, item: String, scale) -> void:
	source = source.strip_edges()
	if source == "":
		loaded.emit({"ok": false, "id": id, "node": null, "error": "no source"})
		return
	if source.begins_with("http://") or source.begins_with("https://"):
		_pending.append({"id": id, "source": source, "item": item, "scale": scale})
		_drain_queue()
	else:
		_finish_local(id, source, item, scale)


## Build a node from an in-memory .glb buffer (e.g. one generated from an image by
## the TripoSR service), normalised like any other model. Emits `loaded`.
func load_from_buffer(id: int, bytes: PackedByteArray, item: String, scale) -> void:
	if bytes.is_empty():
		loaded.emit({"ok": false, "id": id, "node": null, "error": "empty model data"})
		return
	var node := _build_from_buffer(bytes, ".glb", item, scale)
	if node == null:
		loaded.emit({"ok": false, "id": id, "node": null, "error": "not a readable glTF model"})
	else:
		# TripoSR exports vertex colours; make sure they're used as albedo so the
		# generated model shows its colour (a no-op for plain textured models).
		_enable_vertex_colors(node)
		loaded.emit({"ok": true, "id": id, "node": node, "error": ""})


static func _enable_vertex_colors(node: Node) -> void:
	if node is MeshInstance3D and (node as MeshInstance3D).mesh != null:
		var mesh := (node as MeshInstance3D).mesh
		for i in range(mesh.get_surface_count()):
			var mat := mesh.surface_get_material(i)
			if mat is StandardMaterial3D:
				(mat as StandardMaterial3D).vertex_color_use_as_albedo = true
	for c in node.get_children():
		_enable_vertex_colors(c)


func _drain_queue() -> void:
	if _busy or _pending.is_empty():
		return
	_busy = true
	var job: Dictionary = _pending[0]
	var err := _http.request(job["source"])
	if err != OK:
		_pending.pop_front()
		_busy = false
		loaded.emit({"ok": false, "id": job["id"], "node": null, "error": "request error %d" % err})
		_drain_queue()


func _on_downloaded(result: int, code: int, _headers: PackedStringArray, body: PackedByteArray) -> void:
	var job: Dictionary = _pending.pop_front()
	_busy = false
	var id: int = job["id"]

	if result != HTTPRequest.RESULT_SUCCESS:
		loaded.emit({"ok": false, "id": id, "node": null, "error": "download failed (%d)" % result})
		_drain_queue()
		return
	if code < 200 or code >= 300:
		loaded.emit({"ok": false, "id": id, "node": null, "error": "http %d" % code})
		_drain_queue()
		return

	var ext := ".gltf" if job["source"].to_lower().contains(".gltf") else ".glb"
	var node := _build_from_buffer(body, ext, job["item"], job["scale"])
	if node == null:
		loaded.emit({"ok": false, "id": id, "node": null, "error": "not a readable glTF model"})
	else:
		loaded.emit({"ok": true, "id": id, "node": node, "error": ""})
	_drain_queue()


func _finish_local(id: int, path: String, item: String, scale) -> void:
	# Accept res:// and user:// as-is; resolve a bare/relative path against the
	# project folder; otherwise treat it as an absolute filesystem path.
	if not (path.begins_with("res://") or path.begins_with("user://")):
		if not FileAccess.file_exists(path):
			var as_res := "res://" + path.trim_prefix("./")
			if FileAccess.file_exists(as_res):
				path = as_res
	if not FileAccess.file_exists(path):
		loaded.emit({"ok": false, "id": id, "node": null, "error": "file not found: %s" % path})
		return
	var doc := GLTFDocument.new()
	var state := GLTFState.new()
	if doc.append_from_file(path, state) != OK:
		loaded.emit({"ok": false, "id": id, "node": null, "error": "could not read %s" % path.get_file()})
		return
	var scene := doc.generate_scene(state)
	if scene == null or not (scene is Node3D):
		loaded.emit({"ok": false, "id": id, "node": null, "error": "empty model"})
		return
	loaded.emit({"ok": true, "id": id, "node": _normalise(scene, item, scale), "error": ""})


func _build_from_buffer(body: PackedByteArray, ext: String, item: String, scale) -> Node3D:
	var doc := GLTFDocument.new()
	var state := GLTFState.new()
	# base_path "" is fine for self-contained .glb; external-resource .gltf won't
	# resolve its siblings over the network, which is expected.
	if doc.append_from_buffer(body, "", state) != OK:
		return null
	var scene := doc.generate_scene(state)
	if scene == null or not (scene is Node3D):
		return null
	return _normalise(scene, item, scale)


## Scale `scene` to fit its item's target box and re-seat it so the origin is at
## floor-center with the model resting on y = 0, then wrap it so callers get a
## node shaped exactly like a FurnitureLibrary primitive.
func _normalise(scene: Node3D, item: String, scale) -> Node3D:
	var wrapper := Node3D.new()
	wrapper.name = item
	var box := FurnitureLibrary.aabb_of(scene)
	if box.size.x <= 0.0 and box.size.y <= 0.0 and box.size.z <= 0.0:
		wrapper.add_child(scene)
		return wrapper

	var target := FurnitureLibrary.target_for(item)   # Vector2(footprint, height)
	var foot: float = max(box.size.x, box.size.z)
	var s_foot: float = (target.x / foot) if foot > 0.0 else 1.0
	var s_height: float = (target.y / box.size.y) if box.size.y > 0.0 else s_foot
	var s: float = min(s_foot, s_height)
	if typeof(scale) == TYPE_FLOAT or typeof(scale) == TYPE_INT:
		if float(scale) > 0.0:
			s *= float(scale)

	scene.scale = Vector3(s, s, s)
	var center := box.position + box.size * 0.5
	scene.position = Vector3(-center.x * s, -box.position.y * s, -center.z * s)
	wrapper.add_child(scene)
	return wrapper
