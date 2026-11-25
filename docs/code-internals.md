# VR Room Designer — code internals

A function-level, in-depth explanation of how the code works. For the demo script
and the high-level tour, see [`walkthrough.md`](walkthrough.md); this document goes
down to the algorithms, the math, and the Godot-specific mechanics.

Conventions used everywhere:
- **World axes** — the floor is the X–Z plane, +Y is up. **−Z = north (back)**,
  **+Z = south (front)**, **+X = east (right)**, **−X = west (left)**.
- **Item convention** — every furniture node has its **origin at floor-centre** and
  its **front facing +Z**. One placement routine can therefore position and rotate
  any item identically, whether it's a box primitive or a loaded `.glb`.

---

## 1. Boot sequence — `room.gd::_ready()`

Order matters; this is the exact sequence:

1. `_setup_environment()` — a `DirectionalLight3D` + a `WorldEnvironment` (flat
   background colour, white ambient). This lights the box furniture and plan walls.
2. `_setup_camera()` — a `Camera3D` (FOV 70) plus the **backdrop quad** (see §3).
3. `_build_room()` — the default 4 m square room, grouped under `_default_room_root`
   so it can be hidden when a floor plan loads.
4. `_build_ui()` — the whole overlay and its theme (§6).
5. `_update_camera_transform()` — place the camera from the orbit state.
6. Create the `ModelLoader`, connect its `loaded` signal.
7. `_load_llm()` — read `config/secrets.cfg` and instantiate the chosen backend (§5).
8. Place the starting sofa **through the normal action path**
   (`_apply_action({...})`), so it lands in the registry and can be moved/removed.
9. `CameraServer.set_monitoring_feeds(true)` then `_start_camera()` (§4).

Because scripts use `preload()` (not `class_name`), there's no dependence on the
editor's global class cache — everything resolves by resource path.

---

## 2. The furniture registry

The single source of truth for "what's in the room" is `_placed`, an `Array` of
dictionaries:

```gdscript
{ "item": "sofa", "label": "", "node": <Node3D>,
  "wall": "north", "slot": "center", "room": null }   # + "photo": true for wall photos
```

`_find_target(item, label)` searches it **newest-first**, preferring a `label` match
(custom/named objects) and falling back to an `item`-type match — that's how "move
the sofa" or "the plant" resolves to a specific node. `_remove_at(idx)` frees the
node (deselecting first if it was selected) and drops the entry.

---

## 3. Camera backdrop & feed

**The quad** (`_setup_camera`): a `QuadMesh` 170×128 units, parented to the camera at
`z = -60`, with `scale.x = -1` to **mirror horizontally** (selfie view). Its material
is `SHADING_MODE_UNSHADED`, `CULL_DISABLED`, so it always shows the raw texture
regardless of lighting or facing.

**The feed** (`_start_camera`, retries up to 10× at 0.3 s): `CameraServer.get_feed(0)`;
`_pick_format()` chooses the 640×480 format with the highest FPS; a `CameraTexture`
with `which_feed = FEED_RGBA_IMAGE` is bound to the backdrop material's
`albedo_texture`. On Godot 4.7/Linux the C270 exposes a single RGB image, so no
YCbCr conversion shader is needed. `Space` toggles `_feed.set_active()` and the
backdrop's visibility; `_exit_tree()` releases the feed (only one process may hold
`/dev/video0`).

---

## 4. Orbit camera

State is spherical: `_yaw`, `_pitch`, `_distance` around `_target`.
`_update_camera_transform()` computes

```
offset = ( d·cos(pitch)·sin(yaw),  d·sin(pitch),  d·cos(pitch)·cos(yaw) )
camera.position = target + offset ;  camera.look_at(target, UP)
```

In `_unhandled_input`: left-drag accumulates into yaw/pitch (pitch clamped to
`[0.02, 1.2]` so it never flips); the wheel changes `_distance` in `[2.5, 14]`. A
left press that moves < 6 px is treated as a **click → selection** (§10), not a drag.

---

## 5. Choosing and driving the LLM

`_load_llm()` loads `config/secrets.cfg` (git-ignored). `[general] provider` selects:

- `"ollama"` → `ollama_client.gd` configured with host + model (default `llama3.2`).
- `"claude"` → `claude_client.gd` configured with the key + model (default
  `claude-haiku-5-5`); if the key is blank it stays on the offline parser.
- anything else / missing file → offline keyword parser only.

Both clients share one interface so `room.gd` treats them identically: `configure()`,
`enabled`, `request_actions(text, context)`, and a `completed(result)` signal with
`{ ok, actions, error }`.

### Ollama (`ollama_client.gd`)

POSTs to `http://host/api/chat` with **structured outputs**:

```json
{ "model": "llama3.2", "stream": false,
  "format": <the JSON schema>,         // constrains the reply to the action schema
  "keep_alive": "30m",
  "options": { "temperature": 0.0, "top_p": 0.9, "seed": 42,
               "num_ctx": 4096, "num_predict": 512 },
  "messages": [ {system}, {few-shot user/assistant pairs…}, {live user} ] }
```

- `format` is the schema itself — Ollama forces `message.content` to be JSON matching
  it. `temperature 0` + `seed 42` make it deterministic. `num_ctx 4096` guarantees the
  system prompt **and** all few-shot examples fit (a smaller window would silently
  truncate them and wreck accuracy).
- The reply's `message.content` is a JSON *string*; it's parsed, and the actions are
  passed through `LlmSchema.normalize_actions(actions, _last_text)` before emitting.
- Error handling maps common cases to actionable messages, e.g. a "model not found"
  becomes "run: ollama pull llama3.2".

### Claude (`claude_client.gd`)

POSTs to `api.anthropic.com/v1/messages` (header `anthropic-version: 2026-10-21`,
`x-api-key`), with `output_config.format = {type: json_schema, schema: …}` and
`effort: "low"`. The first `text` content block is the JSON; `stop_reason == "refusal"`
is handled; the actions go through the same `normalize_actions`. Raw HTTP is used
because GDScript has no Anthropic SDK; nothing logs or transmits the key anywhere but
Anthropic.

Both are "best effort": on *any* failure `room.gd::_on_llm_result` calls the offline
parser instead.

---

## 6. UI & theme (`_build_ui`, `_build_theme`)

A `CanvasLayer` holds two `PanelContainer` cards (header, bottom bar). The theme is
built once and assigned to both panels; children inherit it.

- `_build_theme()` sets styleboxes for `Button`/`OptionButton` (normal / hover /
  pressed / disabled / empty-focus), `LineEdit` (normal + accent focus-glow),
  `Label`, `PanelContainer`, `HSeparator`. `_sb(bg, radius, border, width, pad_h,
  pad_v)` builds each `StyleBoxFlat`; `_make_primary()` overrides the Send button to
  a solid-accent look.
- The bottom bar is anchored to the bottom edge with `offset_top = 0` and
  `grow_vertical = BEGIN`, so its height comes from its content and **grows upward**;
  a wrapped feedback line never clips.
- `_controls` collects the inputs. `_set_busy(true)` (while the LLM thinks) sets
  `LineEdit.editable = false` and `BaseButton.disabled = true`, so a second command
  can't race the first.
- `_set_feedback(text, kind)` recolours the status line: info / ok (green) / error
  (amber) / think (accent).

Quick-add buttons call `_quick_add(item)` which places instantly (no model round
trip) and cycles the slot by `_placed.size() % 3` to avoid stacking.

---

## 7. Command routing

`_on_command(text)`:
1. clears the field, re-grabs focus, ignores empty input;
2. if an LLM is enabled: stash `_pending_text`, `_set_busy(true)`, show "Thinking…",
   call `request_actions(text, _scene_context())`;
3. otherwise run the offline parser directly.

`_scene_context()` builds the one-line situational string the model needs to resolve
references:
- with a plan: `"Floor plan loaded. Rooms and where each sits: A=back-left, B=…"`
  plus the rule that inside a room north=back/south=front/east=right/west=left;
- then either "no furniture placed yet" or a list of placed items with their location
  (`room X`, or `wall slot`).

`_on_llm_result(result)` clears busy, refocuses, and either applies the actions or
falls back to the offline parser with the error noted.

---

## 8. The action schema & the accuracy layer (`llm_schema.gd`)

### The schema

`SCHEMA` is a strict JSON-Schema object: `actions` is an array of objects whose
`required` lists **every** field (`op, item, wall, slot, x, z, rotation_deg, scale,
label, model, room`) and `additionalProperties: false`. Enums pin `op`, `item`,
`wall`, `slot`. This is what both backends hand to their structured-output machinery.

`SYSTEM` is the prompt (room layout, per-field rules, synonym mapping, one-action-
per-thing). `EXAMPLES` are worked user→assistant pairs that teach a small model the
exact shape (including an empty-actions example for non-commands). `user_content()`
prepends the room context to the user's line.

### `normalize_actions(raw, text)` — the core accuracy win

A small local model returns *schema-valid* JSON with *wrong values*. This runs on
every LLM reply from both backends:

1. **`_clean_action(r)`** repairs one action:
   - `op`/`wall`/`slot` → validated against their sets, else safe defaults
     (`add`/`north`/`center`).
   - `item` → if not one of the six, mapped via the synonym table, else `table`.
   - `x`,`z` → `_coord_or_null`: coerce (accepts numeric strings), clamp to ±1.9;
     **both must be non-null** or neither is used (a lone coordinate is meaningless).
   - `rotation_deg` → `_num_or_null`. `scale` → `_scale_or_null` (positive, clamped
     `[0.2, 5]`). `label`,`model` → `_str_or_null`. `room` → `_room_or_null` (a single
     A–Z letter, upper-cased).
2. **Grounding** (`_ground`), only for a *single* action — with several actions you
   can't attribute one "east" to each. `CommandParser.detect_signals(text)` extracts
   facts the user stated **unambiguously**; each non-null one overrides the model:
   explicit wall, slot, size word, angle, exact coordinates (which also force
   `wall = center`), a `.glb` path, a room letter, and `remove`/`move`. A literal
   instruction beats a 3B-parameter guess.

The result is the same action JSON the renderer consumes — now repaired and grounded.

---

## 9. The offline parser (`command_parser.gd`)

`parse(text)` returns `{ actions, note }` (a non-empty `note` is a user-facing
message when nothing could be understood). It detects item (longest synonym key
first so "coffee table" beats "table"), op, wall, slot, explicit coordinates,
rotation, scale, a `.glb`/URL `model`, a `label` for custom objects, and a `room`.

`detect_signals(text)` is the **grounding** entry point: it returns the same fields
but each is `""`/`null` **unless stated explicitly**, so overriding the LLM with a
non-null value is always safe. Key subtleties:
- `_detect_op_opt` is deliberately conservative — only unambiguous verbs
  (remove/delete/move/reposition/relocate); it excludes "rotate/turn/face/spin",
  which can mean "add, rotated" and which only the LLM can disambiguate.
- `_detect_wall_opt`/`_detect_slot_opt` return `""` when no direction/side is named.
  A **named side wins over "corner"** ("right corner" → slot `right`), and a bare
  "corner" → `left`.
- Coordinates use regex `\bx\s*=?\s*(-?\d+(?:\.\d+)?)` (and `z…`); both must match.
- `_detect_room` matches `\broom\s+([a-z])\b` and upper-cases the letter.

---

## 10. Applying actions & placement math

`_apply_action(a)` switches on `op`:
- **remove** → `_find_target` then `_remove_at`.
- **move** → `_find_target`; if missing, it falls through to an add; else it
  re-`_place_node`s the existing node and updates its registry `wall/slot/room`.
- **add** (default) → `_add_item`.

`_add_item(a, verb)`: if the action has a `model`, it's **asynchronous** — stash the
params under an id in `_pending_models`, call `ModelLoader.load_model`, and return
"Loading…"; the node is placed later in `_on_model_loaded` (which falls back to the
box primitive if the load failed). Otherwise it builds the primitive, applies scale,
adds it, `_place_node`s it, and registers it.

### `_place_node(node, wall, slot, a)` — the dispatcher

1. Resolve rotation: `rotation_deg` if given, else `_default_rot(wall)`
   (south 180°, east −90°, west 90°, else 0° — so an item faces into the room).
2. If **explicit x/z** → `_clamp_pos` and return.
3. If a **floor plan is loaded** → resolve the room (named, else A) and
   `_place_in_room` (§13) and return.
4. Otherwise **seat flush against the default room's wall**: offset the free axis by
   `_slot_sign(slot)·SLOT_OFFSET`, and set the wall axis to `±half ∓ (WALL_GAP + ext)`
   where `ext` is the item's rotated half-extent on that axis — so a deep item sits
   against the wall without clipping through it.

### `_rotated_half_extents(node, y_rot_deg)` — the key geometry helper

Takes the item's local AABB (from `FurnitureLibrary.aabb_of`), scales it by the
node's uniform scale, then projects its half-size through the Y rotation:

```
r  = deg_to_rad(y_rot)
hx = |h.x·cos r| + |h.z·sin r|
hz = |h.x·sin r| + |h.z·cos r|
```

That's the half-width of the rotated footprint along world X and Z — used both to
seat items flush and to keep them inside bounds.

### `_clamp_pos(pos, node, y_rot)`

Clamps X/Z into the footprint minus `WALL_GAP + ext`, forcing `y = 0`. The footprint
is the **plan's** `world_w × world_h` when a plan is loaded, else the 4 m square.

---

## 11. Selection & keyboard fine-placement

`_select_at(screen_pos)` casts a ray (`project_ray_origin/normal`) and tests it
against each item's **world AABB** (`_world_aabb` transforms the 8 local-AABB corners
by the node's global transform and bounds them); the nearest hit is selected, else
everything deselects.

`_select(node)` releases the text field's focus (so arrow/Q/E keys reach
`_unhandled_input`) and shows a translucent yellow **selection box**. `_update_sel_box`
sizes a `BoxMesh` to the item's scaled AABB + a small margin and positions it at the
item's rotated local-centre in world space:
`global_transform = Transform3D(basis, global_position + basis·center)`.

`_handle_selected_key(event)` consumes keys while something is selected:
- **wall photos** (`node.has_meta("photo")`) allow only Delete — the floor-nudge keys
  would detach them from the wall; everything else falls through (so Esc still
  deselects).
- otherwise: arrows `_nudge` (Shift = coarse), Q/E `_rotate_selected`, −/= `_scale_
  selected` (clamped `[0.2, 5]`), Delete `_delete_selected`. Each re-clamps the
  position so fine edits can't push an item out of bounds.

---

## 12. Furniture & model loading

**`furniture_library.gd`** — `build(item)` assembles each of the six items from
coloured `BoxMesh` primitives (origin at floor-centre, front +Z). `TARGET` holds a
`(footprint, height)` fit per type. `aabb_of(root)` walks all `MeshInstance3D`
descendants and merges their mesh AABBs **in the root's local space** (root's own
transform ignored, children's applied) via `_xform_aabb` (transform 8 corners, bound
them) — this is what placement, clamping, and the selection box all measure against.

**`model_loader.gd`** — `load_model(id, source, item, scale)`. A URL is queued and
downloaded with `HTTPRequest` (cached by Godot; capped at 64 MB); a local path is read
directly. The bytes are parsed by `GLTFDocument` **only** (no script execution), then
`_normalise()`:

```
foot   = max(aabb.x, aabb.z)
s_foot = target.footprint / foot
s_hght = target.height    / aabb.y
s      = min(s_foot, s_hght)  (× the user's scale if given)
```

The model is scaled by `s`, then re-seated so its origin is floor-centre and it rests
on `y = 0`, and wrapped in a node shaped exactly like a primitive. Loading is async;
`room.gd` applies the stashed placement when `loaded` fires.

---

## 13. Floor plans (`floor_plan.gd` + rendering in `room.gd`)

### `analyze(src) -> plan` — pixels to rooms

1. **Grid** — duplicate, convert to RGB8, resize (nearest) so the longer edge is
   `MAX_GRID = 128`, preserving aspect.
2. **Wall mask** — per cell, luminance `0.2126 R + 0.7152 G + 0.0722 B`; `< 0.5` ⇒
   `WALL (-1)`, else `UNLABELED (0)`.
3. **`_label_rooms(state, …, mark_outside = true)`**:
   - **Outside** — flood-fill (`_flood`, iterative stack, 4-connectivity) from every
     open **border** cell, marking it `OUTSIDE (-2)`. This is what distinguishes rooms
     (enclosed) from the area around the building (border-reachable).
   - **Components** — scan for `UNLABELED` cells; each starts a new component id, a
     stack flood collects its cells while accumulating `area`, bbox, and centroid
     sums.
   - **Specks** — components below `MIN_ROOM_FRAC (0.4%)` of the grid are relabelled
     back to `OUTSIDE`.
   - **Reading order** — kept components sort top→bottom (centroid Y, with a 12%
     band), then left→right; they're renumbered `1..m` and the state grid is rewritten
     so each room's cells carry its final index.
   - Each room gets a letter via `char("A" + i)`.
   - **Fallback** — if nothing survived (no closed outer wall ⇒ everything leaked to
     the border), the outside mark is undone and labelling re-runs, so a single open
     area still becomes one room.
4. **`_finish_rooms`** maps pixels → metres with `mpp = WORLD_SPAN / max(gw, gh)`:
   - cell `(cx, cy)` centre → world `((cx+0.5 − gw/2)·mpp, (cy+0.5 − gh/2)·mpp)` as
     `(x, z)`. So **image row 0 (top) → −Z (north)** and **column 0 (left) → −X
     (west)** — matching the world axes.
   - `bounds_m` is a `Rect2(x0, z0, w, h)` over the room's pixel bbox; `center_m` is
     the centroid; `color` is `Color.from_hsv(i/m, 0.5, 0.97)`.

`room_by_id(rooms, "B")` looks a room up by letter.

### Rendering (`_build_floor_plan`)

Frees any previous plan, hides `_default_room_root`, clears furniture, then builds
three things **all from the same cell→world mapping** (so colours, walls and
furniture can never drift apart):

- **Floor** (`_build_plan_floor_mesh`) — one flat **vertex-coloured quad per cell** at
  `y = 0.012` via `SurfaceTool`: walls dark, each room its colour (α 0.5), outside
  skipped. Using geometry + vertex colours (not a textured `QuadMesh`) removes any
  UV-orientation ambiguity.
- **Walls** (`_build_plan_walls`) — a single mesh extruding each wall cell to
  `WALL_HEIGHT = 2.4 m`, emitting **only exposed faces** (top, plus a side where the
  neighbour via `_is_wall` is not a wall) to keep the geometry light; translucent so
  the tilted view still reads.
- **Labels** (`_add_room_label`) — a billboarded `Label3D` of the letter at the room
  centroid, `no_depth_test` so it's always visible.

Finally the camera pulls back (`_distance` from the plan size) and tilts down
(`_pitch = 0.95`) to read the plan.

### Placing into a room — `_place_in_room(node, r, wall, slot, y_rot)`

Scopes the default room's wall-seating to one room's `bounds_m`:
- compute the valid centre range `[x_lo, x_hi] × [z_lo, z_hi]` = bounds inset by
  `gap + ext`;
- `north/south` seat at `z_lo`/`z_hi` (back/front wall of the room) with the slot
  shifting X by `±0.3·width`; `east/west` seat at `x_hi`/`x_lo` with the slot shifting
  Z; `center` goes to the room centre;
- clamp into the room, with a guard: if the range inverts (item larger than the room)
  it falls back to the room centre.

---

## 14. Single image → 3D model (`image3d_client.gd` + `tools/image3d/serve.py`)

A single photo becomes a placed 3D model, offline, via a local **TripoSR** service.

- **Service** (`tools/image3d/serve.py`) — a stdlib HTTP server that loads TripoSR
  once (CUDA if available, else CPU; marching-cubes resolution 128 to fit a 4 GB GPU).
  `POST /generate` reads the raw image bytes, removes the background (`rembg`),
  composites onto grey, runs the model, extracts a vertex-coloured mesh, orients it
  Y-up, and returns a binary `.glb`. Requests are serialised with a lock (shared
  model + limited VRAM). Like `ollama serve`, it stays running and nothing leaves the
  machine.
- **Client** (`image3d_client.gd`) — mirrors the LLM clients: `configure(host)`,
  `request(id, image_bytes)`, a `completed({ok, id, bytes, error})` signal. It POSTs
  the bytes with `HTTPRequest.request_raw` (a 10-minute timeout, since CPU generation
  is slow) and returns the `.glb` bytes.
- **Integration** (`room.gd`) — the **IMAGE → 3D** row: a "fit as" `OptionButton`
  (which built-in type's size to match) and a *Generate from image…* button.
  `_on_make3d_chosen` reads the file's bytes, stashes placement params under a request
  id in `_pending_models` (reusing the custom-model pipeline), and calls
  `_image3d.request`. `_on_image3d_result` hands the returned bytes to
  `ModelLoader.load_from_buffer`, which builds the node (`_build_from_buffer`),
  enables vertex colours on its materials (so TripoSR's per-vertex colour shows), and
  emits `loaded` — so the existing `_on_model_loaded` places and registers it exactly
  like a downloaded `.glb`. Any failure (service down, bad image) is reported, never
  fatal. The host is overridable via `[image3d] host` in `secrets.cfg`.


## 15. Invariants & gotchas (for anyone extending this)

- **One action shape, everywhere.** The keyword parser, both LLM clients, and the
  renderer all speak the same JSON. Add a field → update `SCHEMA` (+ `required`), the
  few-shot examples, `_clean_action`, the parser, and the placement code together.
- **Grounding is single-action only.** Multi-action commands keep the model's split.
- **Only one process can hold `/dev/video0`** — kill stale Godot windows by PID.
- **Coordinate mapping is shared** between `floor_plan.gd` (metres) and the three
  render passes + placement; change one, change all, or they misalign.
- **`:=` can't infer** from a `Dictionary`/`Array` index or a ternary — annotate the
  type or it's a parse error.
- **Testing HTTP needs a real scene** — a `--script` `SceneTree` harness runs before
  the tree is ready, so `HTTPRequest.request()` returns `ERR_UNCONFIGURED`. Run a
  headless `.tscn` instead; pure logic (parsing, floor-plan analysis) is fine under
  `--script`.
