extends Node3D
## Steps 2-3 of the VR Room Designer: a virtual square room over the live webcam,
## with furniture placed/moved/removed by typed commands.
##
## Step 3 adds the prompt box + offline keyword parser (CommandParser). Both the
## parser here and the Claude API path in step 4 emit the same action shape
## { op, item, wall, slot, rotation_deg }, which _apply_action() renders.
##
## Controls:
##   Type a command + Enter   e.g. "put a sofa on the back wall", "move the chair right", "remove the lamp"
##   Left-drag                orbit the camera
##   Wheel                    zoom
##   Space                    toggle the webcam backdrop
##   R                        reset the view
##   Esc                      quit

const FurnitureLibrary := preload("res://scripts/furniture_library.gd")
const CommandParser := preload("res://scripts/command_parser.gd")
const ModelLoader := preload("res://scripts/model_loader.gd")
const FloorPlan := preload("res://scripts/floor_plan.gd")

const ROOM_SIZE := 4.0          # metres (square footprint)
const WALL_HEIGHT := 2.5
const PREFERRED_W := 640
const PREFERRED_H := 480

# Placement tuning.
const WALL_GAP := 0.04          # clearance between an item and the wall it sits against
const SLOT_OFFSET := 1.1        # left/right offset along a wall

# Fine-adjustment steps for the selected item (Shift = coarse).
const NUDGE_FINE := 0.02
const NUDGE_COARSE := 0.15
const ROTATE_FINE := 1.0
const ROTATE_COARSE := 15.0
const SCALE_STEP := 1.05

# Wall photos (uploaded images hung on a wall).
const PHOTO_MAX := 1.4           # longest edge of an uploaded photo, in metres
const PHOTO_Y := 1.3             # height of the photo's centre
const PHOTO_GAP := 0.03          # clearance from the wall surface

# UI palette — a dark glass look with one sky-blue accent, tuned to read over the
# live camera feed and to match the cyan room.
const UI_CARD := Color(0.070, 0.082, 0.118, 0.90)
const UI_ACCENT := Color(0.26, 0.74, 0.98)
const UI_ACCENT_HOVER := Color(0.40, 0.81, 1.0)
const UI_ACCENT_PRESS := Color(0.18, 0.62, 0.90)
const UI_INK := Color(0.04, 0.07, 0.11)          # dark text on the accent
const UI_BTN := Color(0.165, 0.185, 0.245, 0.95)
const UI_BTN_HOVER := Color(0.23, 0.26, 0.34, 0.98)
const UI_FIELD := Color(0.10, 0.115, 0.16, 0.98)
const UI_TEXT := Color(0.92, 0.94, 0.97)
const UI_TEXT_MUTED := Color(0.60, 0.66, 0.76)
const UI_BORDER := Color(1, 1, 1, 0.10)
const UI_OK := Color(0.52, 0.93, 0.62)
const UI_WARN := Color(1.0, 0.76, 0.38)

var _feed: CameraFeed
var _cam_tex: CameraTexture
var _camera: Camera3D
var _backdrop: MeshInstance3D
var _backdrop_mat: StandardMaterial3D
var _status: Label
var _feedback: Label
var _input: LineEdit
var _send_btn: Button
var _photo_wall_btn: OptionButton
var _file_dialog: FileDialog
var _plan_dialog: FileDialog
var _controls: Array[Control] = []   # inputs disabled while the LLM is thinking
var _active := false

# LLM path (step 4): Claude API or a local Ollama model, chosen in secrets.cfg.
# Null when none is configured → offline keyword parser only.
var _llm: Node = null
var _pending_text := ""

# Furniture registry: Array of { item, label, node, wall, slot }.
var _placed: Array = []

# Custom .glb loading (feature: download/local models). Requests are async; we
# stash the placement params under an id and apply them when the node arrives.
var _model_loader: Node = null
var _pending_models: Dictionary = {}   # id -> { params..., verb }
var _next_req := 0

# Single-image → 3D (local TripoSR service). Async: POST the image, get a .glb back,
# then load it through the same model path as a custom .glb.
var _image3d: Node = null
var _make3d_fit_btn: OptionButton = null
var _make3d_dialog: FileDialog = null

# Local vision model (Ollama, e.g. moondream): identifies the furniture in the
# chosen image so the IMAGE → 3D fit type + label are picked automatically before
# TripoSR runs. Best-effort — on any failure we keep the manually selected type.
var _vision: Node = null
var _make3d_auto: CheckBox = null

# Selection + keyboard fine-placement.
var _selected: Node3D = null
var _sel_box: MeshInstance3D = null

# Orientation gimbal: an optional 3-ring rotate handle around the selected item.
# It is off by default; a "Rotate" toggle appears in a contextual panel whenever a
# (non-photo) item is selected. Dragging a ring tilts the item about that world
# axis so a crooked model can be squared up to the floor and walls by hand.
const GIMBAL_AXES := [Vector3.RIGHT, Vector3.UP, Vector3.BACK]          # X, Y, Z
const GIMBAL_COLORS := [Color(0.96, 0.38, 0.40), Color(0.46, 0.90, 0.48), Color(0.42, 0.62, 1.0)]
var _gimbal: Node3D = null
var _gimbal_panel: Control = null         # contextual UI, shown only while selected
var _gimbal_btn: Button = null            # the toggle that turns the gimbal on
var _gimbal_on := false
var _gimbal_drag_axis := -1               # 0/1/2 while dragging a ring, else -1
var _gimbal_center := Vector3.ZERO        # ring centre in world space (fixed per drag)
var _gimbal_radius := 1.0                 # ring radius in world units
var _gimbal_last_angle := 0.0

# Floor plan (generated from an uploaded top-down image). When a plan is loaded the
# default square room is hidden and placement is done inside the labelled rooms.
var _default_room_root: Node3D = null
var _plan_root: Node3D = null
var _plan: Dictionary = {}
var _rooms: Array = []

# Orbit state (camera is spherical around _target).
var _target := Vector3(0.0, 0.9, 0.0)
var _yaw := 0.0
var _pitch := 0.18
var _distance := 5.2
var _dragging := false
var _press_pos := Vector2.ZERO
var _press_moved := 0.0


func _ready() -> void:
	_setup_environment()
	_setup_camera()
	_build_room()
	_build_ui()
	_update_camera_transform()
	_model_loader = ModelLoader.new()
	add_child(_model_loader)
	_model_loader.loaded.connect(_on_model_loaded)
	_image3d = preload("res://scripts/image3d_client.gd").new()
	add_child(_image3d)
	_image3d.completed.connect(_on_image3d_result)
	_vision = preload("res://scripts/vision_client.gd").new()
	add_child(_vision)
	_vision.completed.connect(_on_vision_result)
	_load_image3d()
	_load_vision()
	_load_llm()
	# Start with one sofa so the room isn't empty; it goes through the same path a
	# typed command would, so it lands in the registry and can be moved/removed.
	_apply_action({"op": "add", "item": "sofa", "wall": "north", "slot": "center", "rotation_deg": null})
	CameraServer.set_monitoring_feeds(true)
	_start_camera()


func _load_image3d() -> void:
	# Optional [image3d] host in secrets.cfg; defaults to the local TripoSR service.
	var cfg := ConfigFile.new()
	if cfg.load("res://config/secrets.cfg") == OK:
		_image3d.configure(str(cfg.get_value("image3d", "host", "http://localhost:8008")))


func _load_vision() -> void:
	# Optional [vision] section in secrets.cfg. Defaults to the local Ollama server
	# (reusing the [ollama] host when set) with moondream, auto-detect on — so it
	# works out of the box for anyone who has Ollama running with a vision model.
	var cfg := ConfigFile.new()
	var ollama_host := "http://localhost:11434"
	var host := ollama_host
	var model := "moondream"
	var on := true
	if cfg.load("res://config/secrets.cfg") == OK:
		ollama_host = str(cfg.get_value("ollama", "host", ollama_host))
		host = str(cfg.get_value("vision", "host", ollama_host))
		model = str(cfg.get_value("vision", "model", model))
		on = bool(cfg.get_value("vision", "enabled", true))
	_vision.configure(host, model, on)


func _load_llm() -> void:
	var cfg := ConfigFile.new()
	if cfg.load("res://config/secrets.cfg") != OK:
		_set_feedback("Offline parser. Create config/secrets.cfg to enable an LLM.  ·  Try: \"put a chair by the east wall\"")
		return
	var provider := str(cfg.get_value("general", "provider", "claude")).strip_edges().to_lower()
	match provider:
		"ollama":
			var o_host := str(cfg.get_value("ollama", "host", "http://localhost:11434"))
			var o_model := str(cfg.get_value("ollama", "model", "llama3.2"))
			_llm = preload("res://scripts/ollama_client.gd").new()
			add_child(_llm)
			_llm.configure(o_host, o_model)
			_llm.completed.connect(_on_llm_result)
			_set_feedback("Local LLM ON — Ollama (%s).  ·  Try: \"make it cosy with a lamp and an armchair\"" % o_model)
		"claude":
			var c_key := str(cfg.get_value("anthropic", "api_key", ""))
			var c_model := str(cfg.get_value("anthropic", "model", "claude-haiku-5-5"))
			if c_key.strip_edges() == "":
				_set_feedback("Offline parser (no api_key). Set provider=\"ollama\" for a local LLM, or add a Claude key.")
				return
			_llm = preload("res://scripts/claude_client.gd").new()
			add_child(_llm)
			_llm.configure(c_key, c_model)
			_llm.completed.connect(_on_llm_result)
			_set_feedback("Claude parser ON (%s).  ·  Try: \"put something cosy in the corner\"" % c_model)
		_:
			_set_feedback("Offline parser (provider=\"%s\").  ·  Try: \"put a chair by the east wall\"" % provider)


func _setup_environment() -> void:
	var light := DirectionalLight3D.new()
	light.rotation_degrees = Vector3(-52.0, -40.0, 0.0)
	light.light_energy = 1.1
	add_child(light)

	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color(0.09, 0.09, 0.12)
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color(1.0, 1.0, 1.0)
	env.ambient_light_energy = 0.55
	var we := WorldEnvironment.new()
	we.environment = env
	add_child(we)


func _setup_camera() -> void:
	_camera = Camera3D.new()
	_camera.fov = 70.0
	_camera.current = true
	add_child(_camera)

	_backdrop = MeshInstance3D.new()
	var quad := QuadMesh.new()
	quad.size = Vector2(170.0, 128.0)
	_backdrop.mesh = quad
	_backdrop.position = Vector3(0.0, 0.0, -60.0)
	_backdrop.scale = Vector3(-1.0, 1.0, 1.0)   # mirror horizontally, like a selfie view

	_backdrop_mat = StandardMaterial3D.new()
	_backdrop_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_backdrop_mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	_backdrop_mat.albedo_color = Color(0.12, 0.12, 0.14)
	_backdrop.material_override = _backdrop_mat
	_camera.add_child(_backdrop)


func _build_room() -> void:
	_default_room_root = Node3D.new()
	_default_room_root.name = "DefaultRoom"
	add_child(_default_room_root)
	var half := ROOM_SIZE * 0.5

	var floor_mesh := MeshInstance3D.new()
	var fbox := BoxMesh.new()
	fbox.size = Vector3(ROOM_SIZE, 0.04, ROOM_SIZE)
	floor_mesh.mesh = fbox
	floor_mesh.position = Vector3(0.0, -0.02, 0.0)
	floor_mesh.material_override = _room_material(Color(0.25, 0.7, 0.95), 0.22)
	_default_room_root.add_child(floor_mesh)

	var wall_col := Color(0.55, 0.8, 1.0)
	_add_wall(Vector3(0.0, WALL_HEIGHT * 0.5, -half), Vector3(ROOM_SIZE, WALL_HEIGHT, 0.04), wall_col)
	_add_wall(Vector3(0.0, WALL_HEIGHT * 0.5, half), Vector3(ROOM_SIZE, WALL_HEIGHT, 0.04), wall_col)
	_add_wall(Vector3(half, WALL_HEIGHT * 0.5, 0.0), Vector3(0.04, WALL_HEIGHT, ROOM_SIZE), wall_col)
	_add_wall(Vector3(-half, WALL_HEIGHT * 0.5, 0.0), Vector3(0.04, WALL_HEIGHT, ROOM_SIZE), wall_col)

	var edge_col := Color(0.3, 0.9, 1.0)
	_add_box(_default_room_root, Vector3(0.0, 0.01, -half), Vector3(ROOM_SIZE, 0.03, 0.06), _solid_material(edge_col))
	_add_box(_default_room_root, Vector3(0.0, 0.01, half), Vector3(ROOM_SIZE, 0.03, 0.06), _solid_material(edge_col))
	_add_box(_default_room_root, Vector3(half, 0.01, 0.0), Vector3(0.06, 0.03, ROOM_SIZE), _solid_material(edge_col))
	_add_box(_default_room_root, Vector3(-half, 0.01, 0.0), Vector3(0.06, 0.03, ROOM_SIZE), _solid_material(edge_col))


func _add_wall(pos: Vector3, size: Vector3, col: Color) -> void:
	var wall := MeshInstance3D.new()
	var box := BoxMesh.new()
	box.size = size
	wall.mesh = box
	wall.position = pos
	wall.material_override = _room_material(col, 0.12)
	_default_room_root.add_child(wall)


func _add_box(parent: Node, pos: Vector3, size: Vector3, mat: Material) -> void:
	var mi := MeshInstance3D.new()
	var box := BoxMesh.new()
	box.size = size
	mi.mesh = box
	mi.position = pos
	mi.material_override = mat
	parent.add_child(mi)


func _room_material(col: Color, alpha: float) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = Color(col.r, col.g, col.b, alpha)
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	return m


func _solid_material(col: Color) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = col
	return m


# --- Commands & placement -------------------------------------------------

func _on_command(text: String) -> void:
	text = text.strip_edges()
	_input.clear()
	_input.grab_focus()
	if text == "":
		return
	# Router: try Claude first when configured; otherwise (and on any failure) the
	# offline keyword parser handles it. Both produce the same action shape.
	if _llm != null and _llm.enabled:
		_pending_text = text
		_set_busy(true)
		_set_feedback("Thinking…", "think")
		_llm.request_actions(text, _scene_context())
	else:
		_run_offline(text, "(offline) ")


## A short description of what's already in the room, so the LLM can resolve
## references like "it" or "the chair" and avoid duplicate placements.
func _scene_context() -> String:
	var prefix := ""
	if not _rooms.is_empty():
		var descs: Array = []
		for r in _rooms:
			descs.append("%s=%s" % [str(r["id"]), _room_location(r)])
		prefix = ("Floor plan loaded. Rooms and where each sits (from above): %s. " +
			"Inside a room, wall north=that room's back, south=front, east=right, west=left; " +
			"slot left/center/right shifts along the wall. Set 'room' to the letter the user names. ") % ", ".join(descs)
	if _placed.is_empty():
		return prefix + "no furniture placed yet"
	var parts: Array = []
	for e in _placed:
		var name: String = e.get("label", "") if e.get("label", "") != "" else e["item"]
		var loc: String = "room %s" % str(e["room"]) if e.get("room", null) != null else "%s %s" % [e["wall"], e["slot"]]
		parts.append("%s (%s)" % [name, loc])
	return prefix + "placed: " + ", ".join(parts)


## A human-readable position for a room ("back-left", "front", "centre"), from its
## centroid relative to the plan centre, so the model can resolve "the left room".
func _room_location(r: Dictionary) -> String:
	var c: Vector2 = r["center_m"]
	var tx: float = float(_plan.get("world_w", ROOM_SIZE)) * 0.18
	var tz: float = float(_plan.get("world_h", ROOM_SIZE)) * 0.18
	var ns := ""
	if c.y < -tz:
		ns = "back"
	elif c.y > tz:
		ns = "front"
	var ew := ""
	if c.x < -tx:
		ew = "left"
	elif c.x > tx:
		ew = "right"
	if ns == "" and ew == "":
		return "centre"
	if ns == "":
		return ew
	if ew == "":
		return ns
	return ns + "-" + ew


func _on_llm_result(result: Dictionary) -> void:
	_set_busy(false)
	if _input != null:
		_input.grab_focus()
	if result.get("ok", false) and (result.get("actions", []) as Array).size() > 0:
		_apply_action_list(result["actions"], "")
	else:
		var why: String = str(result.get("error", "error"))
		_run_offline(_pending_text, "(offline — LLM %s) " % why)


func _run_offline(text: String, prefix: String) -> void:
	var result := CommandParser.parse(text)
	if result.note != "":
		_set_feedback(prefix + result.note)
		return
	_apply_action_list(result.actions, prefix)


func _apply_action_list(actions: Array, prefix: String) -> void:
	var msgs: Array = []
	for a in actions:
		msgs.append(_apply_action(a))
	_set_feedback(prefix + "\n".join(msgs))


func _apply_action(a: Dictionary) -> String:
	var item: String = a.get("item", "")
	var op: String = a.get("op", "add")
	var label: String = str(a.get("label", "") if a.get("label", null) != null else "")
	var wall: String = a.get("wall", "north")
	var slot: String = a.get("slot", "center")

	match op:
		"remove":
			var idx := _find_target(item, label)
			if idx == -1:
				return "No %s to remove." % _name_of(item, label)
			_remove_at(idx)
			return "Removed the %s." % _name_of(item, label)
		"move":
			var idx := _find_target(item, label)
			if idx == -1:
				return _add_item(a, "Added")
			var e = _placed[idx]
			_place_node(e.node, wall, slot, a)
			e.wall = wall
			e.slot = slot
			e["room"] = a.get("room", null)
			return "Moved the %s %s." % [_name_of(item, label), _describe(wall, slot, a.get("room", null))]
		_:
			return _add_item(a, "Placed")


func _add_item(a: Dictionary, verb: String) -> String:
	var item: String = a.get("item", "table")
	var label: String = str(a.get("label", "") if a.get("label", null) != null else "")
	var model: String = str(a.get("model", "") if a.get("model", null) != null else "")
	var wall: String = a.get("wall", "north")
	var slot: String = a.get("slot", "center")

	if model != "":
		# Async: download / load the .glb, then place it in _on_model_loaded.
		var id := _next_req
		_next_req += 1
		_pending_models[id] = {"a": a, "verb": verb}
		_model_loader.load_model(id, model, item, a.get("scale", null))
		return "Loading %s…" % _name_of(item, label)

	var node := FurnitureLibrary.build(item)
	_apply_scale(node, a.get("scale", null))
	add_child(node)
	_place_node(node, wall, slot, a)
	_placed.append({"item": item, "label": label, "node": node, "wall": wall, "slot": slot, "room": a.get("room", null)})
	return "%s a %s %s." % [verb, _name_of(item, label), _describe(wall, slot, a.get("room", null))]


func _on_model_loaded(result: Dictionary) -> void:
	var id: int = result.get("id", -1)
	if not _pending_models.has(id):
		return
	var job: Dictionary = _pending_models[id]
	_pending_models.erase(id)
	var a: Dictionary = job["a"]
	var item: String = a.get("item", "table")
	var label: String = str(a.get("label", "") if a.get("label", null) != null else "")
	var wall: String = a.get("wall", "north")
	var slot: String = a.get("slot", "center")

	var node: Node3D
	var suffix := ""
	if result.get("ok", false) and result.get("node", null) != null:
		node = result["node"]
	else:
		# Loading failed → fall back to the box primitive so the request still lands.
		node = FurnitureLibrary.build(item)
		_apply_scale(node, a.get("scale", null))
		suffix = "  (couldn't load the model: %s — used a %s instead)" % [str(result.get("error", "error")), item]
	add_child(node)
	_place_node(node, wall, slot, a)
	_placed.append({"item": item, "label": label, "node": node, "wall": wall, "slot": slot, "room": a.get("room", null)})
	_set_feedback("%s a %s %s.%s" % [job["verb"], _name_of(item, label), _describe(wall, slot, a.get("room", null)), suffix])


func _apply_scale(node: Node3D, scale) -> void:
	if (typeof(scale) == TYPE_FLOAT or typeof(scale) == TYPE_INT) and float(scale) > 0.0:
		node.scale = Vector3(float(scale), float(scale), float(scale))


## Position + orient a node. Uses exact x/z from the action when given; otherwise
## seats it against its wall FLUSH — inset by the item's own measured half-depth
## so beds and other deep items no longer clip through the wall or float off it.
func _place_node(node: Node3D, wall: String, slot: String, a: Dictionary) -> void:
	var rot = a.get("rotation_deg", null)
	var y_rot: float = float(rot) if rot != null else _default_rot(wall)
	node.rotation_degrees = Vector3(0.0, y_rot, 0.0)

	var x = a.get("x", null)
	var z = a.get("z", null)
	if x != null and z != null:
		node.position = _clamp_pos(Vector3(float(x), 0.0, float(z)), node, y_rot)
		return

	# With a floor plan loaded, place inside a labelled room (the one named, or A by
	# default) instead of against the default square room's walls.
	if not _rooms.is_empty():
		var rid = a.get("room", null)
		var r: Dictionary = {}
		if rid != null:
			r = FloorPlan.room_by_id(_rooms, str(rid))
		if r.is_empty():
			r = _rooms[0]
		_place_in_room(node, r, wall, slot, y_rot)
		return

	var half := ROOM_SIZE * 0.5
	var ext := _rotated_half_extents(node, y_rot)   # Vector2(half_x, half_z) after rotation
	var s := _slot_sign(slot) * SLOT_OFFSET
	var pos: Vector3
	match wall:
		"north": pos = Vector3(s, 0.0, -half + WALL_GAP + ext.y)
		"south": pos = Vector3(s, 0.0, half - WALL_GAP - ext.y)
		"east": pos = Vector3(half - WALL_GAP - ext.x, 0.0, s)
		"west": pos = Vector3(-half + WALL_GAP + ext.x, 0.0, -s)
		_: pos = Vector3(s, 0.0, 0.0)   # center
	node.position = _clamp_pos(pos, node, y_rot)


func _default_rot(wall: String) -> float:
	match wall:
		"south": return 180.0
		"east": return -90.0
		"west": return 90.0
		_: return 0.0   # north / center


## Half-extents of the node along world X and Z after a Y rotation, accounting for
## any scale already applied. Used to seat items flush and keep them in the room.
func _rotated_half_extents(node: Node3D, y_rot_deg: float) -> Vector2:
	var box := FurnitureLibrary.aabb_of(node)
	var h := box.size * 0.5 * node.scale.x   # uniform scale
	var r := deg_to_rad(y_rot_deg)
	var hx: float = absf(h.x * cos(r)) + absf(h.z * sin(r))
	var hz: float = absf(h.x * sin(r)) + absf(h.z * cos(r))
	return Vector2(hx, hz)


func _clamp_pos(pos: Vector3, node: Node3D, y_rot_deg: float) -> Vector3:
	# Keep items inside the plan footprint when one is loaded, else the square room.
	var halfx := ROOM_SIZE * 0.5
	var halfz := ROOM_SIZE * 0.5
	if not _plan.is_empty():
		halfx = float(_plan["world_w"]) * 0.5
		halfz = float(_plan["world_h"]) * 0.5
	var ext := _rotated_half_extents(node, y_rot_deg)
	pos.x = clampf(pos.x, -halfx + WALL_GAP + ext.x, halfx - WALL_GAP - ext.x)
	pos.z = clampf(pos.z, -halfz + WALL_GAP + ext.y, halfz - WALL_GAP - ext.y)
	pos.y = 0.0
	return pos


func _slot_sign(slot: String) -> float:
	match slot:
		"left": return -1.0
		"right": return 1.0
		_: return 0.0


func _name_of(item: String, label: String) -> String:
	return label if label != "" else item


func _describe(wall: String, slot: String, room = null) -> String:
	# With a floor plan, everything is placed by room; name it (defaulting to A).
	if not _rooms.is_empty():
		var rid: String = str(room).to_upper() if room != null else str(_rooms[0]["id"])
		var side := ""
		if slot == "left":
			side = " (left side)"
		elif slot == "right":
			side = " (right side)"
		return "in room %s%s" % [rid, side]
	if wall == "center":
		return "in the center" if slot == "center" else "in the center (%s)" % slot
	if slot == "center":
		return "on the %s wall" % wall
	return "on the %s wall (%s)" % [wall, slot]


## Find the most recent placement matching a label (preferred) or item type.
func _find_target(item: String, label: String) -> int:
	if label != "":
		for i in range(_placed.size() - 1, -1, -1):
			if _placed[i].get("label", "") == label:
				return i
	for i in range(_placed.size() - 1, -1, -1):
		if _placed[i].item == item:
			return i
	return -1


func _remove_at(idx: int) -> void:
	if _placed[idx].node == _selected:
		_deselect()
	_placed[idx].node.queue_free()
	_placed.remove_at(idx)


# --- UI -------------------------------------------------------------------

func _build_ui() -> void:
	var layer := CanvasLayer.new()
	add_child(layer)
	var theme := _build_theme()   # applied to the top-level Controls; children inherit

	# Top-left header card: title + live status, on dark glass so it reads over any
	# camera image.
	var tpanel := PanelContainer.new()
	tpanel.theme = theme
	tpanel.set_anchors_preset(Control.PRESET_TOP_LEFT)
	tpanel.position = Vector2(16, 16)
	layer.add_child(tpanel)
	var tbox := VBoxContainer.new()
	tbox.add_theme_constant_override("separation", 3)
	var tm := _padded(14, 11)
	tm.add_child(tbox)
	tpanel.add_child(tm)
	var title := Label.new()
	title.text = "✦  VR Room Designer"
	title.add_theme_color_override("font_color", UI_ACCENT)
	title.add_theme_font_size_override("font_size", 17)
	tbox.add_child(title)
	_status = Label.new()
	_status.text = "Starting camera…"
	_status.add_theme_color_override("font_color", UI_TEXT_MUTED)
	_status.add_theme_font_size_override("font_size", 12)
	tbox.add_child(_status)

	# Bottom bar: explicitly sized and anchored to the bottom edge. (A container
	# anchored BOTTOM_WIDE has zero height, which collapses its children.)
	var bar := PanelContainer.new()
	bar.theme = theme
	bar.anchor_left = 0.0
	bar.anchor_right = 1.0
	bar.anchor_top = 1.0
	bar.anchor_bottom = 1.0
	bar.offset_left = 16
	bar.offset_right = -16
	bar.offset_bottom = -16
	bar.offset_top = 0            # height comes from the content, growing upward
	bar.grow_vertical = Control.GROW_DIRECTION_BEGIN
	layer.add_child(bar)

	var margin := _padded(16, 13)
	bar.add_child(margin)

	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 10)
	margin.add_child(vb)

	_feedback = Label.new()
	_feedback.text = "Type a request below, or tap a piece to drop it in.  ·  Click an item in the room to fine-tune it."
	_feedback.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_feedback.add_theme_font_size_override("font_size", 15)
	vb.add_child(_feedback)

	var hr := HSeparator.new()
	vb.add_child(hr)

	# Row 1 — quick-add buttons for the six built-in items (instant, no LLM).
	var quick := HBoxContainer.new()
	quick.add_theme_constant_override("separation", 7)
	vb.add_child(quick)
	quick.add_child(_mini_label("ADD"))
	for item in FurnitureLibrary.ITEMS:
		var b := Button.new()
		b.text = item.capitalize()
		b.focus_mode = Control.FOCUS_NONE
		b.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
		b.pressed.connect(_quick_add.bind(item))
		quick.add_child(b)
		_controls.append(b)

	# Row 2 — free-text command + Send.
	var cmd := HBoxContainer.new()
	cmd.add_theme_constant_override("separation", 8)
	vb.add_child(cmd)
	_input = LineEdit.new()
	_input.placeholder_text = "Describe what you want — e.g. \"a big bookshelf on the east wall\" — then press Enter"
	_input.custom_minimum_size = Vector2(0, 40)
	_input.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_input.text_submitted.connect(_on_command)
	cmd.add_child(_input)
	_controls.append(_input)
	_send_btn = Button.new()
	_send_btn.text = "Send  ⏎"
	_send_btn.focus_mode = Control.FOCUS_NONE
	_send_btn.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	_send_btn.custom_minimum_size = Vector2(96, 0)
	_make_primary(_send_btn)
	_send_btn.pressed.connect(func(): _on_command(_input.text))
	cmd.add_child(_send_btn)
	_controls.append(_send_btn)

	# Row 3 — upload an image for a wall, or a floor plan.
	var tools := HBoxContainer.new()
	tools.add_theme_constant_override("separation", 7)
	vb.add_child(tools)
	tools.add_child(_mini_label("PHOTO"))
	_photo_wall_btn = OptionButton.new()
	_photo_wall_btn.focus_mode = Control.FOCUS_NONE
	_photo_wall_btn.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	_photo_wall_btn.add_item("Back wall")     # north
	_photo_wall_btn.add_item("Left wall")      # west
	_photo_wall_btn.add_item("Right wall")     # east
	_photo_wall_btn.add_item("Front wall")     # south
	tools.add_child(_photo_wall_btn)
	_controls.append(_photo_wall_btn)
	var photo_btn := Button.new()
	photo_btn.text = "Upload image…"
	photo_btn.focus_mode = Control.FOCUS_NONE
	photo_btn.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	photo_btn.pressed.connect(_open_photo_dialog)
	tools.add_child(photo_btn)
	_controls.append(photo_btn)

	tools.add_child(_spacer())
	tools.add_child(_mini_label("PLAN"))
	var plan_btn := Button.new()
	plan_btn.text = "Load floor plan…"
	plan_btn.focus_mode = Control.FOCUS_NONE
	plan_btn.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	plan_btn.pressed.connect(_open_plan_dialog)
	tools.add_child(plan_btn)
	_controls.append(plan_btn)

	# Row 4 — turn a single image into a 3D model (local TripoSR service).
	var make3d := HBoxContainer.new()
	make3d.add_theme_constant_override("separation", 7)
	vb.add_child(make3d)
	make3d.add_child(_mini_label("IMAGE → 3D   fit as"))
	_make3d_fit_btn = OptionButton.new()
	_make3d_fit_btn.focus_mode = Control.FOCUS_NONE
	_make3d_fit_btn.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	for item in FurnitureLibrary.ITEMS:
		_make3d_fit_btn.add_item(item.capitalize())
	make3d.add_child(_make3d_fit_btn)
	_controls.append(_make3d_fit_btn)
	_make3d_auto = CheckBox.new()
	_make3d_auto.text = "auto-detect"
	_make3d_auto.button_pressed = true
	_make3d_auto.focus_mode = Control.FOCUS_NONE
	_make3d_auto.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	_make3d_auto.tooltip_text = "Let the local vision model identify the furniture and set the fit type."
	make3d.add_child(_make3d_auto)
	_controls.append(_make3d_auto)
	var make3d_btn := Button.new()
	make3d_btn.text = "Generate from image…"
	make3d_btn.focus_mode = Control.FOCUS_NONE
	make3d_btn.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	make3d_btn.pressed.connect(_open_make3d_dialog)
	make3d.add_child(make3d_btn)
	_controls.append(make3d_btn)

	_file_dialog = _make_image_dialog("Choose an image for the wall")
	_file_dialog.file_selected.connect(_on_photo_chosen)
	layer.add_child(_file_dialog)

	_plan_dialog = _make_image_dialog("Choose a top-down floor-plan image")
	_plan_dialog.file_selected.connect(_on_plan_chosen)
	layer.add_child(_plan_dialog)

	_make3d_dialog = _make_image_dialog("Choose an image to turn into a 3D model")
	_make3d_dialog.file_selected.connect(_on_make3d_chosen)
	layer.add_child(_make3d_dialog)

	# Contextual "orient" panel, top-right — hidden until an item is selected.
	var gpanel := PanelContainer.new()
	gpanel.theme = theme
	gpanel.anchor_left = 1.0
	gpanel.anchor_right = 1.0
	gpanel.anchor_top = 0.0
	gpanel.anchor_bottom = 0.0
	gpanel.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	gpanel.offset_right = -16
	gpanel.offset_top = 16
	gpanel.visible = false
	layer.add_child(gpanel)
	_gimbal_panel = gpanel
	var grow := HBoxContainer.new()
	grow.add_theme_constant_override("separation", 7)
	var gm := _padded(12, 9)
	gm.add_child(grow)
	gpanel.add_child(gm)
	grow.add_child(_mini_label("ORIENT"))
	_gimbal_btn = Button.new()
	_gimbal_btn.text = "⟳  Rotate"
	_gimbal_btn.toggle_mode = true
	_gimbal_btn.focus_mode = Control.FOCUS_NONE
	_gimbal_btn.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	_gimbal_btn.tooltip_text = "Show a 3-axis gimbal to tilt this item (drag the coloured rings)."
	_gimbal_btn.toggled.connect(_on_gimbal_toggled)
	grow.add_child(_gimbal_btn)

	_input.grab_focus()


func _make_image_dialog(title: String) -> FileDialog:
	var d := FileDialog.new()
	d.file_mode = FileDialog.FILE_MODE_OPEN_FILE
	d.access = FileDialog.ACCESS_FILESYSTEM
	d.use_native_dialog = true
	d.title = title
	d.add_filter("*.png,*.jpg,*.jpeg,*.webp,*.bmp", "Images")
	return d


# --- Theme & styling ------------------------------------------------------

## One shared theme for the whole overlay: dark-glass panels, rounded buttons with
## hover/press states, a focus-glow text field, and one accent colour.
func _build_theme() -> Theme:
	var t := Theme.new()
	t.default_font_size = 14

	var btn := _sb(UI_BTN, 8, UI_BORDER, 1, 13, 7)
	var btn_hover := _sb(UI_BTN_HOVER, 8, UI_ACCENT, 1, 13, 7)
	var btn_press := _sb(UI_ACCENT_PRESS, 8, UI_ACCENT_PRESS, 1, 13, 7)
	var btn_dis := _sb(Color(0.13, 0.14, 0.18, 0.55), 8, UI_BORDER, 1, 13, 7)
	for ty in ["Button", "OptionButton"]:
		t.set_stylebox("normal", ty, btn)
		t.set_stylebox("hover", ty, btn_hover)
		t.set_stylebox("pressed", ty, btn_press)
		t.set_stylebox("disabled", ty, btn_dis)
		t.set_stylebox("focus", ty, StyleBoxEmpty.new())
		t.set_color("font_color", ty, UI_TEXT)
		t.set_color("font_hover_color", ty, Color.WHITE)
		t.set_color("font_pressed_color", ty, UI_INK)
		t.set_color("font_hover_pressed_color", ty, UI_INK)
		t.set_color("font_disabled_color", ty, UI_TEXT_MUTED)
		t.set_font_size("font_size", ty, 14)

	var field := _sb(UI_FIELD, 8, UI_BORDER, 1, 13, 9)
	var field_focus := _sb(UI_FIELD, 8, UI_ACCENT, 2, 13, 9)
	t.set_stylebox("normal", "LineEdit", field)
	t.set_stylebox("focus", "LineEdit", field_focus)
	t.set_stylebox("read_only", "LineEdit", _sb(Color(0.10, 0.11, 0.15, 0.6), 8, UI_BORDER, 1, 13, 9))
	t.set_color("font_color", "LineEdit", UI_TEXT)
	t.set_color("font_uneditable_color", "LineEdit", UI_TEXT_MUTED)
	t.set_color("font_placeholder_color", "LineEdit", Color(UI_TEXT_MUTED.r, UI_TEXT_MUTED.g, UI_TEXT_MUTED.b, 0.65))
	t.set_color("caret_color", "LineEdit", UI_ACCENT)
	t.set_color("selection_color", "LineEdit", Color(UI_ACCENT.r, UI_ACCENT.g, UI_ACCENT.b, 0.35))
	t.set_font_size("font_size", "LineEdit", 14)

	t.set_color("font_color", "Label", UI_TEXT)
	t.set_font_size("font_size", "Label", 14)

	t.set_stylebox("panel", "PanelContainer", _card_style())

	var hline := StyleBoxLine.new()
	hline.color = UI_BORDER
	hline.thickness = 1
	t.set_stylebox("separator", "HSeparator", hline)
	return t


## A dark, slightly translucent rounded card behind the overlay text.
func _card_style() -> StyleBoxFlat:
	return _sb(UI_CARD, 14, UI_BORDER, 1, 0, 0)


## Build a flat rounded stylebox: background, corner radius, border, content padding.
func _sb(bg: Color, radius: int, border: Color, border_w: int, pad_h: int, pad_v: int) -> StyleBoxFlat:
	var s := StyleBoxFlat.new()
	s.bg_color = bg
	s.set_corner_radius_all(radius)
	s.border_color = border
	s.set_border_width_all(border_w)
	s.content_margin_left = pad_h
	s.content_margin_right = pad_h
	s.content_margin_top = pad_v
	s.content_margin_bottom = pad_v
	return s


## Give a button the solid accent "primary" look.
func _make_primary(b: Button) -> void:
	b.add_theme_stylebox_override("normal", _sb(UI_ACCENT, 8, UI_ACCENT, 1, 16, 7))
	b.add_theme_stylebox_override("hover", _sb(UI_ACCENT_HOVER, 8, UI_ACCENT_HOVER, 1, 16, 7))
	b.add_theme_stylebox_override("pressed", _sb(UI_ACCENT_PRESS, 8, UI_ACCENT_PRESS, 1, 16, 7))
	b.add_theme_stylebox_override("disabled", _sb(Color(UI_ACCENT.r, UI_ACCENT.g, UI_ACCENT.b, 0.35), 8, UI_BORDER, 1, 16, 7))
	b.add_theme_color_override("font_color", UI_INK)
	b.add_theme_color_override("font_hover_color", UI_INK)
	b.add_theme_color_override("font_pressed_color", UI_INK)


## A small muted section tag (e.g. "ADD"), vertically centred in its row.
func _mini_label(txt: String) -> Label:
	var l := Label.new()
	l.text = txt
	l.add_theme_color_override("font_color", UI_TEXT_MUTED)
	l.add_theme_font_size_override("font_size", 11)
	l.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	return l


func _spacer() -> Control:
	var c := Control.new()
	c.custom_minimum_size = Vector2(10, 0)
	return c


func _padded(h: int, v: int) -> MarginContainer:
	var m := MarginContainer.new()
	m.add_theme_constant_override("margin_left", h)
	m.add_theme_constant_override("margin_right", h)
	m.add_theme_constant_override("margin_top", v)
	m.add_theme_constant_override("margin_bottom", v)
	return m


## kind: "info" (default), "ok" (green), "error" (amber), "think" (accent).
func _set_feedback(text: String, kind: String = "info") -> void:
	if _feedback == null:
		return
	_feedback.text = text
	var col := UI_TEXT
	match kind:
		"ok": col = UI_OK
		"error": col = UI_WARN
		"think": col = UI_ACCENT
	_feedback.add_theme_color_override("font_color", col)


func _set_status(text: String) -> void:
	if _status != null:
		_status.text = text


## Disable the input controls while the LLM is working so a second command can't
## race the first, and show the user something is happening.
func _set_busy(busy: bool) -> void:
	for c in _controls:
		if not is_instance_valid(c):
			continue
		if c is LineEdit:
			(c as LineEdit).editable = not busy
		elif c is BaseButton:
			(c as BaseButton).disabled = busy


func _quick_add(item: String) -> void:
	# Instant, deterministic placement — no round-trip to the model. Cycle the slot
	# so repeated taps don't stack in one spot.
	var slot: String = ["left", "center", "right"][_placed.size() % 3]
	var msg := _add_item({"op": "add", "item": item, "wall": "north", "slot": slot}, "Placed")
	_set_feedback(msg, "ok")


# --- Wall photos ----------------------------------------------------------

func _open_photo_dialog() -> void:
	if _file_dialog != null:
		_file_dialog.popup_centered(Vector2i(840, 560))


func _on_photo_chosen(path: String) -> void:
	# OptionButton order: Back, Left, Right, Front.
	var walls := ["north", "west", "east", "south"]
	var idx := _photo_wall_btn.selected
	var wall: String = walls[idx] if idx >= 0 and idx < walls.size() else "north"
	_add_wall_photo(path, wall)


## Load an image file and hang it, framed, flat against the chosen wall facing into
## the room. Registered like any item so it can be clicked and deleted.
func _add_wall_photo(path: String, wall: String) -> void:
	var img := Image.new()
	if img.load(path) != OK:
		_set_feedback("Couldn't read that image: %s" % path.get_file(), "error")
		return
	var tex := ImageTexture.create_from_image(img)
	var aspect: float = float(img.get_width()) / maxf(1.0, float(img.get_height()))
	var w: float = PHOTO_MAX
	var h: float = PHOTO_MAX
	if aspect >= 1.0:
		h = PHOTO_MAX / aspect
	else:
		w = PHOTO_MAX * aspect

	var n := Node3D.new()
	n.name = "photo"
	n.set_meta("photo", true)

	# A dark frame just behind the picture (toward the wall).
	var frame := MeshInstance3D.new()
	var fq := QuadMesh.new()
	fq.size = Vector2(w + 0.1, h + 0.1)
	frame.mesh = fq
	frame.position = Vector3(0, 0, -0.01)
	frame.material_override = _photo_material(Color(0.08, 0.07, 0.06))
	n.add_child(frame)

	var pic := MeshInstance3D.new()
	var q := QuadMesh.new()
	q.size = Vector2(w, h)
	pic.mesh = q
	var pm := _photo_material(Color.WHITE)
	pm.albedo_texture = tex
	pic.material_override = pm
	n.add_child(pic)

	# Seat the photo on the inner face of the outer wall. With a floor plan loaded
	# that's the plan's footprint (walls one analysis-cell thick); otherwise it's the
	# default square room (walls 0.04 m thick). Keep the photo's whole height below
	# the wall it hangs on.
	var halfx := ROOM_SIZE * 0.5
	var halfz := ROOM_SIZE * 0.5
	var inset_x := 0.02 + PHOTO_GAP          # default wall half-thickness + clearance
	var inset_z := inset_x
	var wall_top := WALL_HEIGHT
	if not _plan.is_empty():
		halfx = float(_plan["world_w"]) * 0.5
		halfz = float(_plan["world_h"]) * 0.5
		inset_x = float(_plan["mpp"]) + PHOTO_GAP
		inset_z = inset_x
		wall_top = FloorPlan.WALL_HEIGHT
	var y := clampf(PHOTO_Y, h * 0.5 + 0.1, maxf(h * 0.5 + 0.1, wall_top - h * 0.5 - 0.05))

	n.rotation_degrees = Vector3(0, _default_rot(wall), 0)
	match wall:
		"south": n.position = Vector3(0, y, halfz - inset_z)
		"east": n.position = Vector3(halfx - inset_x, y, 0)
		"west": n.position = Vector3(-halfx + inset_x, y, 0)
		_: n.position = Vector3(0, y, -halfz + inset_z)
	add_child(n)

	var label := path.get_file()
	_placed.append({"item": "photo", "label": label, "node": n, "wall": wall, "slot": "center", "photo": true})
	_set_feedback("Hung \"%s\" on the %s wall.  ·  Click it, then Delete to remove." % [label, wall], "ok")


func _photo_material(col: Color) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = col
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	return m


# --- Image → 3D -----------------------------------------------------------

func _open_make3d_dialog() -> void:
	if _make3d_dialog != null:
		_make3d_dialog.popup_centered(Vector2i(840, 560))


## Send the chosen image to the TripoSR service. The returned .glb is placed through
## the same async path as a custom model, scaled to fit the picked base type.
func _on_make3d_chosen(path: String) -> void:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		_set_feedback("Couldn't read that image: %s" % path.get_file(), "error")
		return
	var bytes := f.get_buffer(f.get_length())
	f.close()
	if bytes.is_empty():
		_set_feedback("That image is empty: %s" % path.get_file(), "error")
		return

	var item: String = FurnitureLibrary.ITEMS[_make3d_fit_btn.selected] if _make3d_fit_btn.selected >= 0 else "table"
	var id := _next_req
	_next_req += 1
	# Reuse the custom-model placement pipeline: stash params (plus the image bytes,
	# so we can run vision first and only then hand them to TripoSR).
	_pending_models[id] = {
		"a": {"op": "add", "item": item, "wall": "north", "slot": "center", "room": null},
		"verb": "Generated", "bytes": bytes, "file": path.get_file(),
	}
	# Auto-detect: let the local vision model identify the furniture first; it sets
	# the fit type + label, then _on_vision_result kicks off TripoSR. If vision is
	# disabled or off, go straight to generation with the manually chosen type.
	if _vision != null and _vision.enabled and _make3d_auto != null and _make3d_auto.button_pressed:
		_set_feedback("Identifying the furniture in \"%s\" with the local vision model…" % path.get_file(), "think")
		# Send the vision model a downscaled copy (faster + steadier on big photos);
		# TripoSR still gets the full-resolution original stashed above.
		_vision.identify(id, _downscaled_png(path, bytes))
	else:
		_start_image3d(id)


## A PNG copy of the image with its longest side capped (for the vision model).
## Falls back to the original bytes if the image can't be decoded.
func _downscaled_png(path: String, original: PackedByteArray, max_side := 768) -> PackedByteArray:
	var img := Image.new()
	if img.load(path) != OK:
		return original
	var longest: int = max(img.get_width(), img.get_height())
	if longest > max_side:
		var s := float(max_side) / float(longest)
		img.resize(int(img.get_width() * s), int(img.get_height() * s), Image.INTERPOLATE_BILINEAR)
	return img.save_png_to_buffer()


## Begin TripoSR generation for a request already stashed in _pending_models.
func _start_image3d(id: int) -> void:
	if not _pending_models.has(id):
		return
	var job: Dictionary = _pending_models[id]
	var a: Dictionary = job["a"]
	var item: String = str(a.get("item", "table"))
	var fname: String = str(job.get("file", "image"))
	_set_feedback("Generating a 3D model from \"%s\" (fit as %s)… this can take a while on a laptop GPU." % [fname, item], "think")
	_image3d.request(id, job.get("bytes", PackedByteArray()))


## The vision model answered (or failed): adopt its fit type + label when usable,
## then start TripoSR either way so a missed identification never blocks generation.
func _on_vision_result(result: Dictionary) -> void:
	var id: int = result.get("id", -1)
	if not _pending_models.has(id):
		return
	var a: Dictionary = _pending_models[id]["a"]
	if result.get("ok", false) and str(result.get("item", "")) != "":
		var item: String = str(result["item"])
		var label: String = str(result.get("label", ""))
		a["item"] = item
		if label != "":
			a["label"] = label
		var idx := FurnitureLibrary.ITEMS.find(item)
		if idx >= 0 and _make3d_fit_btn != null:
			_make3d_fit_btn.selected = idx   # show what it picked
		var shown: String = label if label != "" else item
		_set_feedback("Identified as \"%s\" (fit as %s). Generating the 3D model…" % [shown, item], "think")
	else:
		_set_feedback("Couldn't identify it automatically (%s) — using the chosen fit type." % str(result.get("error", "no match")), "think")
	_start_image3d(id)


func _on_image3d_result(result: Dictionary) -> void:
	var id: int = result.get("id", -1)
	if not _pending_models.has(id):
		return
	if not result.get("ok", false):
		_pending_models.erase(id)
		_set_feedback("Image → 3D failed: %s  (is the TripoSR service running? see tools/image3d)" % str(result.get("error", "error")), "error")
		return
	# Hand the .glb bytes to the loader; _on_model_loaded then places it.
	var a: Dictionary = _pending_models[id]["a"]
	_model_loader.load_from_buffer(id, result["bytes"], a.get("item", "table"), a.get("scale", null))


# --- Floor plan -----------------------------------------------------------

func _open_plan_dialog() -> void:
	if _plan_dialog != null:
		_plan_dialog.popup_centered(Vector2i(840, 560))


func _on_plan_chosen(path: String) -> void:
	var img := Image.new()
	if img.load(path) != OK:
		_set_feedback("Couldn't read that image: %s" % path.get_file(), "error")
		return
	var plan := FloorPlan.analyze(img)
	if not plan.get("ok", false):
		_set_feedback("Floor plan: %s" % str(plan.get("error", "could not read it")), "error")
		return
	_build_floor_plan(plan)


## Replace the default square room with geometry + labels generated from the plan.
func _build_floor_plan(plan: Dictionary) -> void:
	_plan = plan
	_rooms = plan["rooms"]
	if _plan_root != null:
		_plan_root.queue_free()
	_plan_root = Node3D.new()
	_plan_root.name = "FloorPlan"
	add_child(_plan_root)
	if _default_room_root != null:
		_default_room_root.visible = false
	_clear_furniture()

	_plan_root.add_child(_build_plan_floor_mesh(plan))
	_plan_root.add_child(_build_plan_walls(plan))
	for r in _rooms:
		_add_room_label(r)

	# Pull the camera back and tilt it down so the whole plan reads at a glance.
	_target = Vector3(0.0, 0.3, 0.0)
	_distance = clampf(maxf(plan["world_w"], plan["world_h"]) * 1.3, 4.0, 14.0)
	_pitch = 0.95
	_update_camera_transform()

	var letters: Array = []
	for r in _rooms:
		letters.append(str(r["id"]))
	_set_feedback("Floor plan loaded — %d room(s): %s.  ·  Try: \"put a sofa in room %s\"" % [
		_rooms.size(), ", ".join(letters), letters[0]], "ok")


func _clear_furniture() -> void:
	_deselect()
	for e in _placed:
		if is_instance_valid(e["node"]):
			e["node"].queue_free()
	_placed.clear()


## Flat coloured floor built one quad per cell, using the SAME cell->world mapping as
## the walls (and as furniture placement), so the colours, the walls and the items
## can never drift out of alignment. Rooms get their colour, walls a dark strip,
## outside is skipped. Vertex colours avoid any texture/UV-orientation guesswork.
func _build_plan_floor_mesh(plan: Dictionary) -> MeshInstance3D:
	var gw: int = plan["gw"]
	var gh: int = plan["gh"]
	var mpp: float = plan["mpp"]
	var state: PackedInt32Array = plan["state"]
	var hw := gw * 0.5
	var hh := gh * 0.5

	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	for y in gh:
		for x in gw:
			var v := state[y * gw + x]
			var col: Color
			if v == FloorPlan.WALL:
				col = Color(0.12, 0.12, 0.16, 0.9)
			elif v < 1:
				continue   # outside the building — leave the camera backdrop showing
			else:
				var rc: Color = _rooms[v - 1]["color"]
				col = Color(rc.r, rc.g, rc.b, 0.5)
			var x0 := (x - hw) * mpp
			var x1 := (x + 1 - hw) * mpp
			var z0 := (y - hh) * mpp
			var z1 := (y + 1 - hh) * mpp
			_floor_quad(st, col, x0, x1, z0, z1, 0.012)

	var mi := MeshInstance3D.new()
	mi.mesh = st.commit()
	var m := StandardMaterial3D.new()
	m.vertex_color_use_as_albedo = true
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	mi.material_override = m
	return mi


func _floor_quad(st: SurfaceTool, col: Color, x0: float, x1: float, z0: float, z1: float, y: float) -> void:
	for v in [Vector3(x0, y, z0), Vector3(x0, y, z1), Vector3(x1, y, z1),
			Vector3(x0, y, z0), Vector3(x1, y, z1), Vector3(x1, y, z0)]:
		st.set_color(col)
		st.set_normal(Vector3.UP)
		st.add_vertex(v)


## Extrude the wall cells into low 3D walls as one mesh (only exposed faces, so the
## geometry stays light), short enough not to block the orbiting camera.
func _build_plan_walls(plan: Dictionary) -> MeshInstance3D:
	var gw: int = plan["gw"]
	var gh: int = plan["gh"]
	var mpp: float = plan["mpp"]
	var state: PackedInt32Array = plan["state"]
	var hw := gw * 0.5
	var hh := gh * 0.5
	var height := FloorPlan.WALL_HEIGHT

	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	for y in gh:
		for x in gw:
			if state[y * gw + x] != FloorPlan.WALL:
				continue
			var x0 := (x - hw) * mpp
			var x1 := (x + 1 - hw) * mpp
			var z0 := (y - hh) * mpp
			var z1 := (y + 1 - hh) * mpp
			_quad3(st, Vector3(x0, height, z0), Vector3(x0, height, z1), Vector3(x1, height, z1), Vector3(x1, height, z0), Vector3.UP)
			if not _is_wall(state, gw, gh, x, y - 1):
				_quad3(st, Vector3(x0, 0, z0), Vector3(x1, 0, z0), Vector3(x1, height, z0), Vector3(x0, height, z0), Vector3(0, 0, -1))
			if not _is_wall(state, gw, gh, x, y + 1):
				_quad3(st, Vector3(x1, 0, z1), Vector3(x0, 0, z1), Vector3(x0, height, z1), Vector3(x1, height, z1), Vector3(0, 0, 1))
			if not _is_wall(state, gw, gh, x - 1, y):
				_quad3(st, Vector3(x0, 0, z1), Vector3(x0, 0, z0), Vector3(x0, height, z0), Vector3(x0, height, z1), Vector3(-1, 0, 0))
			if not _is_wall(state, gw, gh, x + 1, y):
				_quad3(st, Vector3(x1, 0, z0), Vector3(x1, 0, z1), Vector3(x1, height, z1), Vector3(x1, height, z0), Vector3(1, 0, 0))

	var mi := MeshInstance3D.new()
	mi.mesh = st.commit()
	var m := StandardMaterial3D.new()
	m.albedo_color = Color(0.62, 0.82, 1.0, 0.38)   # see-through so the taller walls don't hide the rooms
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	mi.material_override = m
	return mi


func _is_wall(state: PackedInt32Array, gw: int, gh: int, x: int, y: int) -> bool:
	if x < 0 or x >= gw or y < 0 or y >= gh:
		return false
	return state[y * gw + x] == FloorPlan.WALL


func _quad3(st: SurfaceTool, a: Vector3, b: Vector3, c: Vector3, d: Vector3, n: Vector3) -> void:
	st.set_normal(n)
	for v in [a, b, c, a, c, d]:
		st.add_vertex(v)


func _add_room_label(r: Dictionary) -> void:
	var lbl := Label3D.new()
	lbl.text = str(r["id"])
	lbl.font_size = 200
	lbl.pixel_size = 0.0035
	lbl.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	lbl.modulate = Color.WHITE
	lbl.outline_size = 28
	lbl.outline_modulate = Color(0, 0, 0, 0.9)
	lbl.no_depth_test = true
	var c: Vector2 = r["center_m"]
	lbl.position = Vector3(c.x, 0.9, c.y)
	_plan_root.add_child(lbl)


## Seat a node inside a labelled room, honouring the wall + slot the same way the
## default square room does, but scoped to this room's bounds: north/south/east/west
## seat flush against that side of the room (inset by the item's own half-depth so it
## doesn't clip), slot shifts it along that wall, and it's kept inside the room.
func _place_in_room(node: Node3D, r: Dictionary, wall: String, slot: String, y_rot: float) -> void:
	var b: Rect2 = r["bounds_m"]
	var ext := _rotated_half_extents(node, y_rot)
	var gap := 0.06
	# Valid centre range for the item inside the room (min/max it can sit at).
	var x_lo := b.position.x + gap + ext.x
	var x_hi := b.position.x + b.size.x - gap - ext.x
	var z_lo := b.position.y + gap + ext.y
	var z_hi := b.position.y + b.size.y - gap - ext.y
	var cx := (b.position.x + b.size.x * 0.5)
	var cz := (b.position.y + b.size.y * 0.5)
	var sgn := _slot_sign(slot)
	var along_x := sgn * b.size.x * 0.3   # slot offset along a north/south wall
	var along_z := sgn * b.size.y * 0.3   # slot offset along an east/west wall

	var pos: Vector3
	match wall:
		"north": pos = Vector3(cx + along_x, 0.0, z_lo)                 # back wall of the room
		"south": pos = Vector3(cx + along_x, 0.0, z_hi)                 # front wall
		"east": pos = Vector3(x_hi, 0.0, cz + along_z)                  # right wall
		"west": pos = Vector3(x_lo, 0.0, cz + along_z)                  # left wall
		_: pos = Vector3(cx + along_x, 0.0, cz)                         # centre of the room
	# Clamp inside the room (guard tiny rooms where the range inverts -> centre).
	pos.x = clampf(pos.x, x_lo, x_hi) if x_lo <= x_hi else cx
	pos.z = clampf(pos.z, z_lo, z_hi) if z_lo <= z_hi else cz
	node.position = pos


# --- Camera feed ----------------------------------------------------------

func _start_camera(retries: int = 10) -> void:
	if CameraServer.get_feed_count() == 0:
		if retries > 0:
			await get_tree().create_timer(0.3).timeout
			_start_camera(retries - 1)
		else:
			_set_status("No camera found. Room shown without a backdrop.")
		return

	_feed = CameraServer.get_feed(0)
	if _feed == null:
		_set_status("Could not open the camera feed.")
		return

	_feed.set_format(_pick_format(_feed), {})
	_feed.set_active(true)
	_active = true

	_cam_tex = CameraTexture.new()
	_cam_tex.camera_feed_id = _feed.get_id()
	_cam_tex.which_feed = CameraServer.FEED_RGBA_IMAGE
	_backdrop_mat.albedo_texture = _cam_tex

	_set_status("%s  |  square room %.0f x %.0f m\nLeft-drag orbit · Wheel zoom · Click item to select · Space backdrop · R reset · Esc quit" % [
		_feed.get_name(), ROOM_SIZE, ROOM_SIZE])


func _pick_format(feed: CameraFeed) -> int:
	var formats := feed.get_formats()
	if formats.is_empty():
		return 0
	var best := -1
	var best_fps := -1.0
	for i in range(formats.size()):
		var f: Dictionary = formats[i]
		if int(f.get("width", 0)) == PREFERRED_W and int(f.get("height", 0)) == PREFERRED_H:
			var fps := float(f.get("frame_denominator", 1)) / float(f.get("frame_numerator", 1))
			if fps > best_fps:
				best_fps = fps
				best = i
	return best if best >= 0 else 0


# --- Orbit controls -------------------------------------------------------

func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo:
		if _selected != null and _handle_selected_key(event):
			return
		match event.keycode:
			KEY_ESCAPE:
				if _selected != null:
					_deselect()
				else:
					get_tree().quit()
			KEY_SPACE:
				_toggle_feed()
			KEY_R:
				_yaw = 0.0
				_pitch = 0.18
				_distance = 5.2
				_update_camera_transform()
	elif event is InputEventMouseButton:
		match event.button_index:
			MOUSE_BUTTON_LEFT:
				if event.pressed:
					# Grabbing a gimbal ring starts an orientation drag instead of
					# orbiting the camera or re-selecting.
					if not (_gimbal_on and _gimbal_begin(event.position)):
						_dragging = true
						_press_pos = event.position
						_press_moved = 0.0
				elif _gimbal_drag_axis != -1:
					_gimbal_drag_axis = -1       # end an orientation drag; no re-select
				else:
					_dragging = false
					if _press_moved < 6.0:   # a click, not a drag → select
						_select_at(event.position)
			MOUSE_BUTTON_WHEEL_UP:
				_distance = clampf(_distance - 0.4, 2.5, 14.0)
				_update_camera_transform()
			MOUSE_BUTTON_WHEEL_DOWN:
				_distance = clampf(_distance + 0.4, 2.5, 14.0)
				_update_camera_transform()
	elif event is InputEventMouseMotion:
		if _gimbal_drag_axis != -1:
			_gimbal_drag(event.position)   # dragging a ring rotates the item
		elif _dragging:
			_press_moved += event.relative.length()
			_yaw -= event.relative.x * 0.01
			_pitch = clampf(_pitch + event.relative.y * 0.01, 0.02, 1.2)
			_update_camera_transform()


# --- Selection & fine placement -------------------------------------------

## Handle a key while an item is selected. Returns true if it was consumed.
func _handle_selected_key(event: InputEventKey) -> bool:
	# Wall photos don't sit on the floor, so the nudge/scale keys would detach them.
	# Allow only delete; let everything else (Esc, Space, R) fall through.
	if _selected.has_meta("photo"):
		if event.keycode == KEY_DELETE or event.keycode == KEY_BACKSPACE:
			_delete_selected()
			return true
		return false
	var shift := event.shift_pressed
	var step := NUDGE_COARSE if shift else NUDGE_FINE
	var rstep := ROTATE_COARSE if shift else ROTATE_FINE
	match event.keycode:
		KEY_LEFT: _nudge(Vector3(-step, 0, 0))
		KEY_RIGHT: _nudge(Vector3(step, 0, 0))
		KEY_UP: _nudge(Vector3(0, 0, -step))
		KEY_DOWN: _nudge(Vector3(0, 0, step))
		KEY_Q: _rotate_selected(rstep)
		KEY_E: _rotate_selected(-rstep)
		KEY_MINUS, KEY_KP_SUBTRACT: _scale_selected(1.0 / SCALE_STEP)
		KEY_EQUAL, KEY_KP_ADD: _scale_selected(SCALE_STEP)
		KEY_DELETE, KEY_BACKSPACE: _delete_selected()
		_: return false
	return true


func _select_at(screen_pos: Vector2) -> void:
	if _camera == null:
		return
	var from := _camera.project_ray_origin(screen_pos)
	var dir := _camera.project_ray_normal(screen_pos)
	var best := -1
	var best_dist := INF
	for i in range(_placed.size()):
		var node: Node3D = _placed[i].node
		var hit = _world_aabb(node).intersects_ray(from, dir)
		if hit != null:
			var d: float = from.distance_to(hit)
			if d < best_dist:
				best_dist = d
				best = i
	if best == -1:
		_deselect()
	else:
		_select(_placed[best].node)


func _select(node: Node3D) -> void:
	if _input != null:
		_input.release_focus()   # so the arrow/Q/E keys reach _unhandled_input
	_selected = node
	if _sel_box == null:
		_sel_box = MeshInstance3D.new()
		var m := StandardMaterial3D.new()
		m.albedo_color = Color(1.0, 0.85, 0.2, 0.22)
		m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		m.cull_mode = BaseMaterial3D.CULL_DISABLED
		_sel_box.material_override = m
		add_child(_sel_box)
	_sel_box.visible = true
	_update_sel_box()
	# The orientation gimbal only makes sense for free-standing items, not wall photos.
	var can_orient := not node.has_meta("photo")
	if _gimbal_panel != null:
		_gimbal_panel.visible = can_orient
	if can_orient:
		if _gimbal_on:
			_update_gimbal()   # re-centre the gimbal on the new item
	else:
		_set_gimbal(false)
	_set_feedback("Selected %s.  Arrows move · Shift = bigger steps · Q/E rotate · -/= resize · Del remove · Esc or click empty to deselect · use ⟳ Rotate (top-right) to tilt it" % _label_of(node))


func _deselect() -> void:
	_set_gimbal(false)
	if _gimbal_panel != null:
		_gimbal_panel.visible = false
	_selected = null
	if _sel_box != null:
		_sel_box.visible = false


func _update_sel_box() -> void:
	if _selected == null or _sel_box == null:
		return
	var box := FurnitureLibrary.aabb_of(_selected)
	var mesh := _sel_box.mesh as BoxMesh
	if mesh == null:
		mesh = BoxMesh.new()
		_sel_box.mesh = mesh
	var s := _selected.scale.x
	mesh.size = box.size * s * 1.04 + Vector3(0.04, 0.04, 0.04)
	var center := (box.position + box.size * 0.5) * s
	# box center in world: selected origin + rotated local center
	_sel_box.global_transform = Transform3D(_selected.global_transform.basis, _selected.global_position + _selected.global_transform.basis * center)
	if _gimbal_on:
		_update_gimbal()


# --- Orientation gimbal ---------------------------------------------------

func _on_gimbal_toggled(on: bool) -> void:
	_set_gimbal(on)


## Turn the gimbal on or off, keeping the toggle button and the 3D rings in step.
func _set_gimbal(on: bool) -> void:
	_gimbal_on = on and _selected != null and not _selected.has_meta("photo")
	if _gimbal_btn != null and _gimbal_btn.button_pressed != _gimbal_on:
		_gimbal_btn.set_pressed_no_signal(_gimbal_on)
	_gimbal_drag_axis = -1
	if _gimbal_on:
		_ensure_gimbal()
		_gimbal.visible = true
		_update_gimbal()
		_set_feedback("Rotate mode — drag a ring to tilt the %s:  red = X,  green = Y (turn),  blue = Z.  Toggle ⟳ Rotate off when it sits straight." % _label_of(_selected))
	elif _gimbal != null:
		_gimbal.visible = false


## Build the three rings once (unit radius; scaled to the item in _update_gimbal).
func _ensure_gimbal() -> void:
	if _gimbal != null:
		return
	_gimbal = Node3D.new()
	add_child(_gimbal)
	for i in range(3):
		var ring := MeshInstance3D.new()
		var tm := TorusMesh.new()
		tm.inner_radius = 0.98
		tm.outer_radius = 1.03
		tm.rings = 48
		ring.mesh = tm
		# A TorusMesh lies in the XZ plane (hole along Y). Tip it so ring i's hole
		# points down its world axis: X-ring tipped about Z, Z-ring tipped about X.
		if i == 0:
			ring.rotation_degrees = Vector3(0, 0, 90)
		elif i == 2:
			ring.rotation_degrees = Vector3(90, 0, 0)
		var m := StandardMaterial3D.new()
		m.albedo_color = GIMBAL_COLORS[i]
		m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		m.no_depth_test = true            # always grabbable, even behind the mesh
		m.render_priority = 2
		ring.material_override = m
		_gimbal.add_child(ring)


## Centre and scale the gimbal on the current selection (kept world-axis aligned).
func _update_gimbal() -> void:
	if _gimbal == null or _selected == null:
		return
	var box := FurnitureLibrary.aabb_of(_selected)
	var s: float = _selected.scale.x
	var local_center: Vector3 = (box.position + box.size * 0.5) * s
	_gimbal_center = _selected.global_position + _selected.global_transform.basis * local_center
	_gimbal_radius = max(box.size.x, max(box.size.y, box.size.z)) * s * 0.5 * 1.35 + 0.12
	_gimbal.global_position = _gimbal_center
	_gimbal.global_rotation = Vector3.ZERO     # rings follow the world axes
	_gimbal.scale = Vector3(_gimbal_radius, _gimbal_radius, _gimbal_radius)


## Which ring (0/1/2) does the screen ray graze, or -1. Uses each ring's plane.
func _gimbal_pick(screen_pos: Vector2) -> int:
	if _camera == null:
		return -1
	var o := _camera.project_ray_origin(screen_pos)
	var d := _camera.project_ray_normal(screen_pos)
	var best := -1
	var best_err := INF
	var tol: float = _gimbal_radius * 0.18
	for i in range(3):
		var a: Vector3 = GIMBAL_AXES[i]
		var denom: float = d.dot(a)
		if absf(denom) < 1e-5:
			continue                         # ray parallel to this ring's plane
		var t: float = (_gimbal_center - o).dot(a) / denom
		if t <= 0.0:
			continue
		var hit: Vector3 = o + d * t
		var err: float = absf(hit.distance_to(_gimbal_center) - _gimbal_radius)
		if err < tol and err < best_err:
			best_err = err
			best = i
	return best


## Angle of the screen ray's hit point around ring `axis_i`, in that ring's plane.
func _gimbal_angle_at(screen_pos: Vector2, axis_i: int) -> float:
	var a: Vector3 = GIMBAL_AXES[axis_i]
	var o := _camera.project_ray_origin(screen_pos)
	var d := _camera.project_ray_normal(screen_pos)
	var denom: float = d.dot(a)
	if absf(denom) < 1e-5:
		return _gimbal_last_angle
	var t: float = (_gimbal_center - o).dot(a) / denom
	var hit: Vector3 = o + d * t - _gimbal_center
	var ref := Vector3.UP if absf(a.dot(Vector3.UP)) < 0.99 else Vector3.RIGHT
	var u := a.cross(ref).normalized()
	var v := a.cross(u)
	return atan2(hit.dot(v), hit.dot(u))


func _gimbal_begin(screen_pos: Vector2) -> bool:
	var axis := _gimbal_pick(screen_pos)
	if axis == -1:
		return false
	_gimbal_drag_axis = axis
	_gimbal_last_angle = _gimbal_angle_at(screen_pos, axis)
	return true


func _gimbal_drag(screen_pos: Vector2) -> void:
	if _gimbal_drag_axis == -1 or _selected == null:
		return
	var ang := _gimbal_angle_at(screen_pos, _gimbal_drag_axis)
	var delta := ang - _gimbal_last_angle
	if delta > PI:
		delta -= TAU
	elif delta < -PI:
		delta += TAU
	_gimbal_last_angle = ang
	# Rotate about the world axis through the item's origin (scale preserved), then
	# drop it back onto the floor and keep it inside the room.
	_selected.global_rotate(GIMBAL_AXES[_gimbal_drag_axis], delta)
	_reseat_selected()
	_update_sel_box()   # also re-centres the gimbal (the item just moved)…
	# …so re-baseline the drag angle against the moved centre to avoid drift.
	_gimbal_last_angle = _gimbal_angle_at(screen_pos, _gimbal_drag_axis)


## Re-seat the selected item so its lowest point rests on the floor (y = 0) and its
## footprint stays inside the room, using its true world bounds (handles any tilt).
func _reseat_selected() -> void:
	if _selected == null:
		return
	var wa := _world_aabb(_selected)
	var halfx := ROOM_SIZE * 0.5
	var halfz := ROOM_SIZE * 0.5
	if not _plan.is_empty():
		halfx = float(_plan["world_w"]) * 0.5
		halfz = float(_plan["world_h"]) * 0.5
	var hx: float = wa.size.x * 0.5
	var hz: float = wa.size.z * 0.5
	var cx: float = wa.position.x + hx
	var cz: float = wa.position.z + hz
	_selected.position.x += clampf(cx, -halfx + WALL_GAP + hx, halfx - WALL_GAP - hx) - cx
	_selected.position.z += clampf(cz, -halfz + WALL_GAP + hz, halfz - WALL_GAP - hz) - cz
	_selected.position.y += -wa.position.y


func _nudge(delta: Vector3) -> void:
	if _selected == null:
		return
	_selected.position = _clamp_pos(_selected.position + delta, _selected, _selected.rotation_degrees.y)
	_update_sel_box()


func _rotate_selected(deg: float) -> void:
	if _selected == null:
		return
	_selected.rotation_degrees.y += deg
	_selected.position = _clamp_pos(_selected.position, _selected, _selected.rotation_degrees.y)
	_update_sel_box()


func _scale_selected(factor: float) -> void:
	if _selected == null:
		return
	var s: float = clampf(_selected.scale.x * factor, 0.2, 5.0)
	_selected.scale = Vector3(s, s, s)
	_selected.position = _clamp_pos(_selected.position, _selected, _selected.rotation_degrees.y)
	_update_sel_box()


func _delete_selected() -> void:
	if _selected == null:
		return
	for i in range(_placed.size()):
		if _placed[i].node == _selected:
			var name := _label_of(_selected)
			_remove_at(i)
			_set_feedback("Removed the %s." % name)
			return


func _label_of(node: Node3D) -> String:
	for e in _placed:
		if e.node == node:
			return _name_of(e["item"], e.get("label", ""))
	return "item"


func _world_aabb(node: Node3D) -> AABB:
	var box := FurnitureLibrary.aabb_of(node)
	var t := node.global_transform
	var out := AABB(t * box.position, Vector3.ZERO)
	for i in range(1, 8):
		out = out.expand(t * (box.position + Vector3(
			box.size.x if (i & 1) else 0.0,
			box.size.y if (i & 2) else 0.0,
			box.size.z if (i & 4) else 0.0)))
	return out


func _update_camera_transform() -> void:
	if _camera == null:
		return
	var offset := Vector3(
		_distance * cos(_pitch) * sin(_yaw),
		_distance * sin(_pitch),
		_distance * cos(_pitch) * cos(_yaw))
	_camera.position = _target + offset
	_camera.look_at(_target, Vector3.UP)


func _toggle_feed() -> void:
	if _feed == null:
		return
	_active = not _active
	_feed.set_active(_active)
	_backdrop.visible = _active


func _exit_tree() -> void:
	if _feed != null:
		_feed.set_active(false)
