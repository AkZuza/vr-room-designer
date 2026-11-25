extends RefCounted
## Builds each furniture item from box primitives. Every item is modelled with its
## origin at the floor-center and its front facing +Z, so the placement code can
## position and rotate any item the same way. Later steps swap these for .glb
## models exported from Blender using the same origin/forward convention.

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


static func _box(parent: Node, pos: Vector3, size: Vector3, col: Color) -> void:
	var mi := MeshInstance3D.new()
	var b := BoxMesh.new()
	b.size = size
	mi.mesh = b
	mi.position = pos
	var m := StandardMaterial3D.new()
	m.albedo_color = col
	mi.material_override = m
	parent.add_child(mi)


static func _sofa() -> Node3D:
	var n := Node3D.new()
	n.name = "sofa"
	var c := Color(0.85, 0.45, 0.33)
	_box(n, Vector3(0, 0.22, 0.0), Vector3(1.6, 0.3, 0.72), c)      # base
	_box(n, Vector3(0, 0.42, 0.06), Vector3(1.5, 0.14, 0.6), c)     # seat cushion
	_box(n, Vector3(0, 0.6, -0.29), Vector3(1.6, 0.62, 0.14), c)    # backrest
	_box(n, Vector3(-0.78, 0.42, 0.0), Vector3(0.14, 0.4, 0.72), c) # left arm
	_box(n, Vector3(0.78, 0.42, 0.0), Vector3(0.14, 0.4, 0.72), c)  # right arm
	return n


static func _chair() -> Node3D:
	var n := Node3D.new()
	n.name = "chair"
	var c := Color(0.3, 0.55, 0.85)
	_box(n, Vector3(0, 0.45, 0.0), Vector3(0.5, 0.08, 0.5), c)   # seat
	_box(n, Vector3(0, 0.72, -0.21), Vector3(0.5, 0.5, 0.08), c) # back
	for sx in [-0.2, 0.2]:
		for sz in [-0.2, 0.2]:
			_box(n, Vector3(sx, 0.225, sz), Vector3(0.06, 0.45, 0.06), c)
	return n


static func _table() -> Node3D:
	var n := Node3D.new()
	n.name = "table"
	var c := Color(0.6, 0.42, 0.28)
	_box(n, Vector3(0, 0.72, 0.0), Vector3(1.1, 0.06, 0.7), c)   # top
	for sx in [-0.5, 0.5]:
		for sz in [-0.3, 0.3]:
			_box(n, Vector3(sx, 0.36, sz), Vector3(0.07, 0.72, 0.07), c)
	return n


static func _bed() -> Node3D:
	var n := Node3D.new()
	n.name = "bed"
	var c := Color(0.4, 0.7, 0.5)
	_box(n, Vector3(0, 0.3, 0.0), Vector3(1.5, 0.3, 2.0), c)      # mattress (long along Z)
	_box(n, Vector3(0, 0.55, -1.0), Vector3(1.5, 0.6, 0.12), c)   # headboard at the -Z end
	return n


static func _lamp() -> Node3D:
	var n := Node3D.new()
	n.name = "lamp"
	var gray := Color(0.35, 0.35, 0.38)
	var shade := Color(0.95, 0.85, 0.45)
	_box(n, Vector3(0, 0.04, 0.0), Vector3(0.3, 0.08, 0.3), gray)   # base
	_box(n, Vector3(0, 0.8, 0.0), Vector3(0.05, 1.5, 0.05), gray)   # pole
	_box(n, Vector3(0, 1.6, 0.0), Vector3(0.4, 0.3, 0.4), shade)    # shade
	return n


static func _shelf() -> Node3D:
	var n := Node3D.new()
	n.name = "shelf"
	var c := Color(0.55, 0.55, 0.6)
	_box(n, Vector3(0, 0.8, -0.14), Vector3(0.9, 1.6, 0.05), c)   # back panel
	_box(n, Vector3(-0.45, 0.8, 0.0), Vector3(0.05, 1.6, 0.3), c) # left side
	_box(n, Vector3(0.45, 0.8, 0.0), Vector3(0.05, 1.6, 0.3), c)  # right side
	for y in [0.2, 0.6, 1.0, 1.4]:
		_box(n, Vector3(0, y, 0.0), Vector3(0.9, 0.04, 0.3), c)   # shelves
	return n
