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

var _feed: CameraFeed
var _cam_tex: CameraTexture
var _camera: Camera3D
var _backdrop: MeshInstance3D
var _backdrop_mat: StandardMaterial3D
var _status: Label
var _feedback: Label
var _input: LineEdit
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

# Selection + keyboard fine-placement.
var _selected: Node3D = null
var _sel_box: MeshInstance3D = null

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
	_load_llm()
	# Start with one sofa so the room isn't empty; it goes through the same path a
	# typed command would, so it lands in the registry and can be moved/removed.
	_apply_action({"op": "add", "item": "sofa", "wall": "north", "slot": "center", "rotation_deg": null})
	CameraServer.set_monitoring_feeds(true)
	_start_camera()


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
	var half := ROOM_SIZE * 0.5

	var floor_mesh := MeshInstance3D.new()
	var fbox := BoxMesh.new()
	fbox.size = Vector3(ROOM_SIZE, 0.04, ROOM_SIZE)
	floor_mesh.mesh = fbox
	floor_mesh.position = Vector3(0.0, -0.02, 0.0)
	floor_mesh.material_override = _room_material(Color(0.25, 0.7, 0.95), 0.22)
	add_child(floor_mesh)

	var wall_col := Color(0.55, 0.8, 1.0)
	_add_wall(Vector3(0.0, WALL_HEIGHT * 0.5, -half), Vector3(ROOM_SIZE, WALL_HEIGHT, 0.04), wall_col)
	_add_wall(Vector3(0.0, WALL_HEIGHT * 0.5, half), Vector3(ROOM_SIZE, WALL_HEIGHT, 0.04), wall_col)
	_add_wall(Vector3(half, WALL_HEIGHT * 0.5, 0.0), Vector3(0.04, WALL_HEIGHT, ROOM_SIZE), wall_col)
	_add_wall(Vector3(-half, WALL_HEIGHT * 0.5, 0.0), Vector3(0.04, WALL_HEIGHT, ROOM_SIZE), wall_col)

	var edge_col := Color(0.3, 0.9, 1.0)
	_add_box(self, Vector3(0.0, 0.01, -half), Vector3(ROOM_SIZE, 0.03, 0.06), _solid_material(edge_col))
	_add_box(self, Vector3(0.0, 0.01, half), Vector3(ROOM_SIZE, 0.03, 0.06), _solid_material(edge_col))
	_add_box(self, Vector3(half, 0.01, 0.0), Vector3(0.06, 0.03, ROOM_SIZE), _solid_material(edge_col))
	_add_box(self, Vector3(-half, 0.01, 0.0), Vector3(0.06, 0.03, ROOM_SIZE), _solid_material(edge_col))


func _add_wall(pos: Vector3, size: Vector3, col: Color) -> void:
	var wall := MeshInstance3D.new()
	var box := BoxMesh.new()
	box.size = size
	wall.mesh = box
	wall.position = pos
	wall.material_override = _room_material(col, 0.12)
	add_child(wall)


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
		_set_feedback("Thinking…")
		_llm.request_actions(text, _scene_context())
	else:
		_run_offline(text, "(offline) ")


## A short description of what's already in the room, so the LLM can resolve
## references like "it" or "the chair" and avoid duplicate placements.
func _scene_context() -> String:
	if _placed.is_empty():
		return "the room is empty"
	var parts: Array = []
	for e in _placed:
		var name: String = e.get("label", "") if e.get("label", "") != "" else e["item"]
		parts.append("%s (%s %s)" % [name, e["wall"], e["slot"]])
	return ", ".join(parts)


func _on_llm_result(result: Dictionary) -> void:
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
			return "Moved the %s %s." % [_name_of(item, label), _describe(wall, slot)]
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
	_placed.append({"item": item, "label": label, "node": node, "wall": wall, "slot": slot})
	return "%s a %s %s." % [verb, _name_of(item, label), _describe(wall, slot)]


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
	_placed.append({"item": item, "label": label, "node": node, "wall": wall, "slot": slot})
	_set_feedback("%s a %s %s.%s" % [job["verb"], _name_of(item, label), _describe(wall, slot), suffix])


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
	var half := ROOM_SIZE * 0.5
	var ext := _rotated_half_extents(node, y_rot_deg)
	pos.x = clampf(pos.x, -half + WALL_GAP + ext.x, half - WALL_GAP - ext.x)
	pos.z = clampf(pos.z, -half + WALL_GAP + ext.y, half - WALL_GAP - ext.y)
	pos.y = 0.0
	return pos


func _slot_sign(slot: String) -> float:
	match slot:
		"left": return -1.0
		"right": return 1.0
		_: return 0.0


func _name_of(item: String, label: String) -> String:
	return label if label != "" else item


func _describe(wall: String, slot: String) -> String:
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

	var tpanel := PanelContainer.new()
	tpanel.set_anchors_preset(Control.PRESET_TOP_LEFT)
	tpanel.position = Vector2(16, 16)
	tpanel.modulate = Color(1, 1, 1, 0.9)
	layer.add_child(tpanel)
	_status = Label.new()
	_status.text = "Starting camera..."
	_style_label(_status)
	tpanel.add_child(_status)

	# Bottom bar: explicitly sized and anchored to the bottom edge. (A container
	# anchored BOTTOM_WIDE has zero height, which collapses its children.)
	var bar := PanelContainer.new()
	bar.anchor_left = 0.0
	bar.anchor_right = 1.0
	bar.anchor_top = 1.0
	bar.anchor_bottom = 1.0
	bar.offset_left = 16
	bar.offset_right = -16
	bar.offset_top = -92
	bar.offset_bottom = -16
	bar.grow_vertical = Control.GROW_DIRECTION_BEGIN
	layer.add_child(bar)

	var margin := MarginContainer.new()
	margin.add_theme_constant_override("margin_left", 10)
	margin.add_theme_constant_override("margin_right", 10)
	margin.add_theme_constant_override("margin_top", 8)
	margin.add_theme_constant_override("margin_bottom", 8)
	bar.add_child(margin)

	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 6)
	margin.add_child(vb)

	_feedback = Label.new()
	_feedback.text = "Try: \"put a chair by the east wall\"  ·  \"add a plant from https://…/plant.glb in the corner\"  ·  click an item to fine-tune it"
	_feedback.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_style_label(_feedback)
	vb.add_child(_feedback)

	_input = LineEdit.new()
	_input.placeholder_text = "Describe what you want, then press Enter..."
	_input.custom_minimum_size = Vector2(0, 36)
	_input.text_submitted.connect(_on_command)
	vb.add_child(_input)
	_input.grab_focus()


func _style_label(l: Label) -> void:
	l.add_theme_color_override("font_color", Color.WHITE)
	l.add_theme_constant_override("outline_size", 4)
	l.add_theme_color_override("font_outline_color", Color.BLACK)


func _set_feedback(text: String) -> void:
	if _feedback != null:
		_feedback.text = text


func _set_status(text: String) -> void:
	if _status != null:
		_status.text = text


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
					_dragging = true
					_press_pos = event.position
					_press_moved = 0.0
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
	elif event is InputEventMouseMotion and _dragging:
		_press_moved += event.relative.length()
		_yaw -= event.relative.x * 0.01
		_pitch = clampf(_pitch + event.relative.y * 0.01, 0.02, 1.2)
		_update_camera_transform()


# --- Selection & fine placement -------------------------------------------

## Handle a key while an item is selected. Returns true if it was consumed.
func _handle_selected_key(event: InputEventKey) -> bool:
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
	_set_feedback("Selected %s.  Arrows move · Shift = bigger steps · Q/E rotate · -/= resize · Del remove · Esc or click empty to deselect · click the box below to type again" % _label_of(node))


func _deselect() -> void:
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
