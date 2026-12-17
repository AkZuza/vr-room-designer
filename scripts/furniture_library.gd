extends RefCounted
## Builds each furniture item from box primitives. Every item is modelled with its
## origin at the floor-center and its front facing +Z, so the placement code can
## position and rotate any item the same way. Later steps swap these for .glb
## models exported from Blender using the same origin/forward convention.
##
## Each piece is lit by real materials (roughness, a little specular, the lamp a
## warm emissive glow) and dressed with small accent parts — cushions, legs, a few
## books — so the boxes read as believable furniture rather than flat blocks. The
## accents stay inside each item's original footprint so placement and bounds are
## unchanged.

const ITEMS := ["sofa", "chair", "table", "bed", "lamp", "shelf"]

## Desired fit for each item as Vector2(footprint, height) in metres: the larger
## of the x/z extents is scaled to `footprint` and the height is capped at
## `height`, whichever is the tighter fit. Used to size downloaded .glb models so
## an arbitrary asset lands at a believable scale in the room. The fallback is for
## custom items whose base type we don't recognise.
const TARGET := {
	"sofa": Vector2(1.6, 0.95),
	"chair": Vector2(0.6, 1.05),
	"table": Vector2(1.1, 0.8),
	"bed": Vector2(2.0, 0.9),
	"lamp": Vector2(0.4, 1.75),
	"shelf": Vector2(0.9, 1.75),
}
const TARGET_FALLBACK := Vector2(1.0, 1.2)


static func target_for(item: String) -> Vector2:
	return TARGET.get(item, TARGET_FALLBACK)


## Axis-aligned bounds of all meshes under `root`, measured in root's own local
## space (root's own transform is ignored, children's transforms are applied).
## Returns a zero-size AABB if root holds no meshes.
static func aabb_of(root: Node) -> AABB:
	var acc := {"has": false, "box": AABB()}
	_gather_aabb(root, Transform3D.IDENTITY, true, acc)
	return acc["box"] if acc["has"] else AABB()


static func _gather_aabb(node: Node, parent_xform: Transform3D, is_root: bool, acc: Dictionary) -> void:
	var t := parent_xform
	if not is_root and node is Node3D:
		t = parent_xform * (node as Node3D).transform
	if node is MeshInstance3D and (node as MeshInstance3D).mesh != null:
		var box := _xform_aabb(t, (node as MeshInstance3D).mesh.get_aabb())
		if not acc["has"]:
			acc["box"] = box
			acc["has"] = true
		else:
			acc["box"] = (acc["box"] as AABB).merge(box)
	for c in node.get_children():
		_gather_aabb(c, t, false, acc)


static func _xform_aabb(t: Transform3D, box: AABB) -> AABB:
	# Transform all 8 corners and take their bounds (handles rotation/scale).
	var out := AABB(t * box.position, Vector3.ZERO)
	for i in range(1, 8):
		out = out.expand(t * (box.position + Vector3(
			box.size.x if (i & 1) else 0.0,
			box.size.y if (i & 2) else 0.0,
			box.size.z if (i & 4) else 0.0)))
	return out


static func build(item: String) -> Node3D:
	match item:
		"sofa": return _sofa()
		"chair": return _chair()
		"table": return _table()
		"bed": return _bed()
		"lamp": return _lamp()
		"shelf": return _shelf()
	return _sofa()


## A matte-ish surface material. `rough` leans toward 1 for fabric/wood, lower for
## a slight sheen; `metal` is usually 0 for furniture.
static func _mat(col: Color, rough: float = 0.8, metal: float = 0.0) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = col
	m.roughness = rough
	m.metallic = metal
	return m


static func _box(parent: Node, pos: Vector3, size: Vector3, col: Color, rough: float = 0.8) -> void:
	_box_mat(parent, pos, size, _mat(col, rough))


static func _box_mat(parent: Node, pos: Vector3, size: Vector3, mat: Material) -> void:
	var mi := MeshInstance3D.new()
	var b := BoxMesh.new()
	b.size = size
	mi.mesh = b
	mi.position = pos
	mi.material_override = mat
	parent.add_child(mi)


static func _sofa() -> Node3D:
	var n := Node3D.new()
	n.name = "sofa"
	var body := Color(0.80, 0.40, 0.30)       # upholstery
	var cushion := Color(0.88, 0.52, 0.42)     # lighter seat/back cushions
	var dark := Color(0.22, 0.16, 0.13)        # feet
	_box(n, Vector3(0, 0.22, 0.0), Vector3(1.6, 0.3, 0.72), body, 0.9)      # base
	# Two seat cushions side by side.
	_box(n, Vector3(-0.37, 0.44, 0.06), Vector3(0.68, 0.16, 0.58), cushion, 0.95)
	_box(n, Vector3(0.37, 0.44, 0.06), Vector3(0.68, 0.16, 0.58), cushion, 0.95)
	# Two back cushions.
	_box(n, Vector3(-0.37, 0.64, -0.26), Vector3(0.68, 0.44, 0.14), cushion, 0.95)
	_box(n, Vector3(0.37, 0.64, -0.26), Vector3(0.68, 0.44, 0.14), cushion, 0.95)
	_box(n, Vector3(0, 0.70, -0.30), Vector3(1.6, 0.52, 0.10), body, 0.9)   # backrest shell
	_box(n, Vector3(-0.78, 0.44, 0.0), Vector3(0.14, 0.42, 0.72), body, 0.9) # left arm
	_box(n, Vector3(0.78, 0.44, 0.0), Vector3(0.14, 0.42, 0.72), body, 0.9)  # right arm
	for sx in [-0.72, 0.72]:
		for sz in [-0.30, 0.30]:
			_box(n, Vector3(sx, 0.04, sz), Vector3(0.08, 0.08, 0.08), dark, 0.6)  # feet
	return n


static func _chair() -> Node3D:
	var n := Node3D.new()
	n.name = "chair"
	var frame := Color(0.28, 0.50, 0.80)
	var seatc := Color(0.40, 0.62, 0.88)
	var dark := Color(0.18, 0.28, 0.42)
	_box(n, Vector3(0, 0.45, 0.0), Vector3(0.5, 0.08, 0.5), frame, 0.8)   # seat
	_box(n, Vector3(0, 0.47, 0.0), Vector3(0.44, 0.05, 0.44), seatc, 0.95) # cushion
	_box(n, Vector3(0, 0.74, -0.21), Vector3(0.5, 0.46, 0.07), frame, 0.8) # back
	_box(n, Vector3(0, 0.74, -0.18), Vector3(0.42, 0.40, 0.03), seatc, 0.95) # back pad
	for sx in [-0.2, 0.2]:
		for sz in [-0.2, 0.2]:
			_box(n, Vector3(sx, 0.225, sz), Vector3(0.06, 0.45, 0.06), dark, 0.6)
	return n


static func _table() -> Node3D:
	var n := Node3D.new()
	n.name = "table"
	var wood := Color(0.52, 0.35, 0.22)
	var top := Color(0.60, 0.42, 0.28)
	_box(n, Vector3(0, 0.72, 0.0), Vector3(1.1, 0.06, 0.7), top, 0.45)    # top (a little sheen)
	_box(n, Vector3(0, 0.66, 0.0), Vector3(0.96, 0.06, 0.56), wood, 0.7)  # apron
	for sx in [-0.5, 0.5]:
		for sz in [-0.3, 0.3]:
			_box(n, Vector3(sx, 0.36, sz), Vector3(0.07, 0.72, 0.07), wood, 0.6)
	return n


static func _bed() -> Node3D:
	var n := Node3D.new()
	n.name = "bed"
	var frame := Color(0.36, 0.26, 0.20)
	var sheet := Color(0.90, 0.90, 0.94)
	var duvet := Color(0.46, 0.66, 0.56)
	var pillow := Color(0.96, 0.96, 0.98)
	_box(n, Vector3(0, 0.22, 0.0), Vector3(1.56, 0.22, 2.04), frame, 0.7)  # frame
	_box(n, Vector3(0, 0.36, 0.0), Vector3(1.5, 0.12, 2.0), sheet, 0.95)   # mattress
	_box(n, Vector3(0, 0.44, 0.35), Vector3(1.5, 0.08, 1.3), duvet, 0.97)  # duvet over the foot
	for px in [-0.36, 0.36]:
		_box(n, Vector3(px, 0.46, -0.78), Vector3(0.62, 0.12, 0.34), pillow, 0.97)  # pillows
	_box(n, Vector3(0, 0.6, -1.0), Vector3(1.5, 0.7, 0.12), frame, 0.7)    # headboard
	for sx in [-0.72, 0.72]:
		for sz in [-0.96, 0.96]:
			_box(n, Vector3(sx, 0.08, sz), Vector3(0.1, 0.16, 0.1), frame, 0.6)  # legs
	return n


static func _lamp() -> Node3D:
	var n := Node3D.new()
	n.name = "lamp"
	var metal := Color(0.30, 0.30, 0.33)
	_box_mat(n, Vector3(0, 0.04, 0.0), Vector3(0.3, 0.08, 0.3), _mat(metal, 0.4, 0.6))   # base
	_box_mat(n, Vector3(0, 0.8, 0.0), Vector3(0.05, 1.5, 0.05), _mat(metal, 0.4, 0.6))   # pole
	# Shade glows warmly so the lamp reads as "on".
	var shade := StandardMaterial3D.new()
	shade.albedo_color = Color(0.98, 0.90, 0.62)
	shade.roughness = 0.6
	shade.emission_enabled = true
	shade.emission = Color(1.0, 0.86, 0.55)
	shade.emission_energy_multiplier = 1.6
	_box_mat(n, Vector3(0, 1.6, 0.0), Vector3(0.4, 0.3, 0.4), shade)
	# A soft light so the glow actually spills onto nearby surfaces.
	var bulb := OmniLight3D.new()
	bulb.position = Vector3(0, 1.55, 0.0)
	bulb.light_color = Color(1.0, 0.88, 0.62)
	bulb.light_energy = 1.4
	bulb.omni_range = 3.2
	bulb.omni_attenuation = 1.5
	n.add_child(bulb)
	return n


static func _shelf() -> Node3D:
	var n := Node3D.new()
	n.name = "shelf"
	var wood := Color(0.50, 0.40, 0.32)
	var back := Color(0.42, 0.33, 0.26)
	_box(n, Vector3(0, 0.8, -0.14), Vector3(0.9, 1.6, 0.05), back, 0.8)   # back panel
	_box(n, Vector3(-0.45, 0.8, 0.0), Vector3(0.05, 1.6, 0.3), wood, 0.7) # left side
	_box(n, Vector3(0.45, 0.8, 0.0), Vector3(0.05, 1.6, 0.3), wood, 0.7)  # right side
	var book_cols := [
		Color(0.80, 0.30, 0.28), Color(0.26, 0.52, 0.74), Color(0.86, 0.72, 0.30),
		Color(0.40, 0.62, 0.42), Color(0.60, 0.42, 0.72), Color(0.84, 0.52, 0.30),
	]
	var ci := 0
	var shelf_ys := [0.2, 0.6, 1.0, 1.4]
	for i in range(shelf_ys.size()):
		var y: float = shelf_ys[i]
		_box(n, Vector3(0, y, 0.0), Vector3(0.9, 0.04, 0.3), wood, 0.7)   # shelf board
		# A short run of books on the lower, roomier shelves.
		if i == 1 or i == 2:
			var bx := -0.34
			for _k in range(5):
				var bh: float = 0.22 + float((ci * 7) % 5) * 0.02
				var col: Color = book_cols[ci % book_cols.size()]
				_box(n, Vector3(bx, y + 0.02 + bh * 0.5, 0.0), Vector3(0.07, bh, 0.22), col, 0.85)
				bx += 0.09
				ci += 1
	return n
