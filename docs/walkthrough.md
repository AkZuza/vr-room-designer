# VR Room Designer — demo & how-it-works script

A script you can read aloud while demoing, plus the technical explanation behind
each step. Target length for the spoken demo: **3–4 minutes**.

---

## 0. One-line pitch

> "This is an AI-assisted room designer. I see my real room through the laptop
> webcam, and I design a virtual room over it just by *typing* what I want — the
> furniture appears where I asked. I can also drop in a real 3D model, hang a
> photo on a wall, and even upload a floor plan so the whole layout is rebuilt in
> 3D with named rooms. I can even show it a *photo* of a piece of furniture — a
> local AI works out what the thing is and builds a 3D model of it to place in the
> room."

It demonstrates three things the course cares about: **computer graphics**
(procedural geometry, 3D rendering), **mixed reality** (camera backdrop + virtual
scene), and **human–AI interaction** (natural-language control).

---

## 1. The spoken demo (what to say, what to do)

**[Launch]** `godot --path .`

> "When it starts, the laptop camera becomes the backdrop, and a translucent
> square room is drawn over it with a sofa already placed. I can left-drag to
> orbit, scroll to zoom."

*(orbit a little)*

**[Type a command]** → `add a chair by the east wall`

> "I type in plain English. A local AI model reads it and the chair appears on the
> right wall. Notice I never clicked a menu — it understood 'east wall'."

**[Loose phrasing]** → `make it cosy with a lamp and an armchair`

> "It also handles vague phrasing — 'cosy' isn't a keyword, but the model maps it
> to a lamp and a chair, and places both in one go."

**[Move / remove]** → `move the sofa to the front` → `remove the lamp`

> "I can rearrange and delete the same way. It remembers what's in the room, so
> 'the sofa' and 'the lamp' resolve to the right objects."

**[Fine-tune]** *(click the chair)*

> "Clicking any item selects it — the yellow box — and now the arrow keys nudge
> it, Q/E rotate, minus/equals resize, Delete removes. So the AI gets it roughly
> right and I fine-tune by hand."

**[Real model]** → `add a plant from <url>.glb in the left corner`

> "I can load a real `.glb` model by URL or from disk. It's downloaded, auto-scaled
> to a believable size, and seated on the floor. Only the geometry is read — no
> code from the file runs."

**[Wall photo]** *(pick a wall, Upload image…)*

> "I can hang a photo: pick a wall, choose an image, and it's framed and mounted
> flat against that wall."

**[Floor plan — the highlight]** *(Load floor plan…, pick `samples/floorplan_example.png`)*

> "And this is the big one. I upload a top-down floor plan — just a line drawing —
> and the app rebuilds it in 3D: it finds the walls, detects each separate room,
> and labels them A, B, C, D. Now I place furniture *by room*:"

→ `put a sofa against the back wall of room B` → `add a lamp in the corner of room C`

> "The sofa goes against room B's back wall, the lamp into room C's corner. The
> model knows the rooms because I tell it the layout in the prompt."

**[Photo → 3D model — the newest piece]** *(IMAGE → 3D row, keep **auto-detect** ticked, click **Generate from image…**, pick a furniture photo)*

> "Last one, and my favourite. Instead of describing furniture, I hand it a single
> *photo* of a real piece. First a local vision model *looks* at the picture and
> tells me what it is — here it reads this as a 'wooden dining chair' and sets the
> size to match. Then a second local model reconstructs an actual 3D mesh from that
> one image, and it drops into the room like any other model — I click it to rotate
> so its best side faces me."

*(Presenter tip: the reconstruction runs on the CPU and takes a minute or two, so
either pre-generate one model before the talk — it stays in the room — or narrate
the instant recognition step while it works. The recognition is the novel part; the
wait is just the mesh being built.)*

**[Close]**

> "Everything runs locally — the AI is an Ollama model on this laptop, nothing
> leaves the machine — and if the AI ever fails, it falls back to a keyword parser
> so the app never breaks."

---

## 2. How it works (architecture)

### 2.1 The scene (`room.gd` + `scenes/Room.tscn`)

One `Node3D` scene owns everything: the camera feed, the virtual room, the UI, the
furniture registry, selection, and the command router.

- **Camera backdrop** — `CameraServer` exposes the webcam as a `CameraTexture`,
  painted (mirrored, selfie-style) on a large quad far behind the scene. Verified
  on Godot 4.7 / Linux: the feed is a single RGB image, so no colour-space shader
  is needed.
- **Virtual room** — a 4 m square built from box primitives (floor, four
  translucent walls, glowing edge strips). Furniture is modelled origin-at-floor,
  front = +Z, so one piece of code can position and rotate any item.
- **Orbit camera** — spherical coordinates (yaw/pitch/distance) around a target;
  left-drag orbits, wheel zooms, **R** resets.

### 2.2 From a sentence to furniture (the parsing pipeline)

Every command produces the **same action JSON**, so the renderer never cares which
parser made it:

```json
{ "op": "add", "item": "sofa", "wall": "north", "slot": "center",
  "x": null, "z": null, "rotation_deg": null, "scale": null,
  "label": null, "model": null, "room": null }
```

- `op` — add / move / remove
- `item` — one of sofa, chair, table, bed, lamp, shelf
- `wall` + `slot` — coarse placement (north/south/east/west/center + left/center/right)
- `x`, `z` — exact floor metres (override wall/slot)
- `rotation_deg`, `scale` — orientation and size
- `label`, `model` — a named / custom object and a `.glb` to load
- `room` — a floor-plan room letter (A, B, C…)

The router in `room.gd::_on_command` sends the text to the configured backend:

```
typed text
   │
   ▼
 LLM backend  ──►  normalize_actions()  ──►  _apply_action()  ──►  render
 (Ollama or                 │  (repair + ground)
  Claude)                   │
   │ any failure            │
   ▼                        ▼
 CommandParser  ───────────►  (same action JSON)
 (offline keywords)
```

- **LLM backend** (`ollama_client.gd` / `claude_client.gd`) — both use **structured
  outputs**: the model is *forced* to return JSON matching the action schema. They
  share the schema, system prompt and few-shot examples (`llm_schema.gd`) so the two
  can't drift. The backend is chosen by `provider` in the git-ignored
  `config/secrets.cfg` (`ollama` = local & private, `claude` = cloud, `off`).
- **Accuracy layer** (`llm_schema.gd::normalize_actions`) — a small local model
  returns valid JSON but with *wrong values*. This pass (1) **repairs** each action
  (coerce types, clamp coordinates into the room, validate every enum, map synonyms
  like couch→sofa) and (2) **grounds** a single-action command against the user's
  own explicit words — if the text literally says "east", "big", "45 degrees", a
  coordinate, or "remove", that fact overrides the model. A literal instruction
  beats a 3-billion-parameter guess.
- **Offline fallback** (`command_parser.gd`) — pure keyword matching. It runs when
  no LLM is configured and on *any* LLM error, so the app always does something.

Each command also carries a one-line description of **what's already in the room**,
so "move it" / "the chair" can be resolved.

### 2.3 Furniture & real models

- `furniture_library.gd` builds each of the six items from box primitives and knows
  a target fit-size per type.
- `model_loader.gd` downloads (URLs are cached) or reads a local `.glb`/`.gltf`,
  parses it with Godot's glTF importer only (no script execution), and normalises it
  to the same convention — origin at floor-centre, auto-scaled to a believable size.

### 2.4 Wall photos

Pick a wall and upload an image; it's loaded locally, aspect-corrected, framed, and
mounted on the **inner face of that wall** facing into the room (plan-aware: it uses
the floor-plan's outer wall when a plan is loaded, else the default room).

### 2.5 Floor plans → rooms A, B, C (`floor_plan.gd`)

A top-down plan image becomes labelled rooms, entirely offline — no CV library, no
network:

1. **Downscale** the image to a 128-cell grid and **threshold** dark pixels as walls.
2. **Flood-fill** the open space reachable from the image border → that's *outside*.
3. **Connected-component label** the remaining enclosed regions → each is a room.
4. **Drop specks**, then **sort rooms in reading order** (top→bottom, left→right) and
   name them **A, B, C, …**.
5. **Map** every room's centroid and bounds from pixels into world metres.

`room.gd` then renders it: a flat **floor mesh** (one coloured quad per cell), low
**extruded walls** (a single mesh of only the exposed faces), and a floating **A/B/C
label** over each room. Crucially the floor, the walls and furniture placement all use
the *same* cell→world mapping, so they can never drift out of alignment.

**Placement becomes room-aware:** the `room` field flows through the schema, both
LLM clients, the keyword parser and the grounding layer. `_place_in_room` seats an
item flush against the named room's own north/south/east/west wall, with the slot
shifting it along that wall, clamped inside the room. The scene context tells the
model where each room sits ("A=back-left, B=back-right…") so it can resolve "the
room on the left".

### 2.6 Photo → 3D model (`vision_client.gd` + `image3d_client.gd`)

The newest step turns a single **photo of real furniture** into a placed 3D model,
in two local stages:

1. **Understand it (`vision_client.gd`).** The image is sent to a local **vision
   model** (moondream, via Ollama) using the same **structured-outputs** trick as the
   text parser: the reply is grammar-constrained to one of the six fit types plus a
   free-form label. So even a tiny model can't return anything but a usable answer —
   it picks the closest category (which sets the *fit-as* size) and names the object.
   The photo is downscaled first (faster, steadier), and, as everywhere, a failure is
   non-fatal: it just falls back to the manually chosen fit type.
2. **Reconstruct it (`image3d_client.gd` + `tools/image3d/serve.py`).** The same image
   is POSTed to a small **local TripoSR service** that infers a full 3D mesh from the
   single view and returns a `.glb`. That `.glb` goes through the *exact* custom-model
   path (`model_loader.gd`): normalised to origin-at-floor, auto-scaled to the fit-size
   the vision step chose, placed, and made clickable.

Both stages run on the machine — the image never leaves it — and both are optional
add-ons: with neither service running, the rest of the app is unaffected.

---

## 3. Why these choices (design rationale)

- **Camera as a backdrop, not true AR anchoring** — SLAM/plane-tracking is a project
  on its own; a virtual room over the feed still demonstrates mixed reality and keeps
  the scope achievable.
- **Two parsers behind one schema** — the renderer is parser-agnostic, so the LLM is
  an *upgrade*, never a dependency. The keyword parser guarantees the app works with
  no model and no network.
- **Local-first (Ollama)** — private, free, offline; the Claude path is there for a
  stronger model when wanted.
- **Grounding over trusting the model** — the cheapest, most reliable accuracy win
  for a small local model is to trust the user's unambiguous words.
- **Offline image analysis for floor plans** — deterministic (same image → same
  rooms), no dependencies, and it directly demonstrates CG: turning pixels into
  geometry.

---

## 4. Likely questions (and answers)

- **"Is this real AR?"** — No: the furniture lives in a virtual room composited over
  the camera, not anchored to real surfaces. That (SLAM) is deferred future work.
- **"What if the AI is wrong or offline?"** — Three safety nets: structured outputs
  force valid JSON, the normalisation/grounding layer corrects values, and any
  failure falls back to the offline keyword parser.
- **"Is my API key / webcam data sent anywhere?"** — With Ollama, nothing leaves the
  laptop. With Claude, only the typed text goes to Anthropic; the key is in a
  git-ignored file. The webcam feed is never transmitted.
- **"How does it know which room is B?"** — The floor-plan analyser labels rooms in a
  fixed reading order and passes their letters and positions to the model in context.
- **"What floor-plan images work?"** — Clean line drawings: dark walls, light
  background, a closed outer boundary, and solid dividers (a doorway gap merges two
  rooms). See the README's floor-plan section.
- **"How does the photo become a 3D model?"** — Two local models: a vision model
  (moondream) first identifies the furniture and its size class, then TripoSR
  reconstructs a mesh from the single image. Single-view reconstruction *guesses* the
  unseen back, so rotate the result so its good side faces the room. Best input is one
  object, plain background, shot head-on.
- **"Isn't that slow?"** — On a GPU it's seconds; on this laptop it runs on the CPU, so
  a minute or two per model. Nothing about the *method* is slow — it's just CPU vs GPU.
  For a live demo, pre-generate or talk over the instant recognition step.

---

## 5. Module map

| File | Responsibility |
|------|----------------|
| `scripts/room.gd` | scene, camera, UI/theme, placement, selection, command router, floor-plan rendering |
| `scripts/llm_schema.gd` | shared action schema, system prompt, few-shot examples, normalise + ground |
| `scripts/ollama_client.gd` | local LLM path (Ollama, structured outputs) |
| `scripts/claude_client.gd` | cloud LLM path (Claude API, structured outputs) |
| `scripts/command_parser.gd` | offline keyword parser + explicit-signal detector for grounding |
| `scripts/furniture_library.gd` | box-primitive furniture + fit sizes + AABB utils |
| `scripts/model_loader.gd` | download/load and auto-scale `.glb`/`.gltf` models |
| `scripts/floor_plan.gd` | top-down image → labelled rooms (offline analysis) |
| `scripts/vision_client.gd` | identify furniture in a photo (local vision model via Ollama) |
| `scripts/image3d_client.gd` | send a photo to the local TripoSR service, receive a `.glb` |
| `tools/image3d/serve.py` | local single-image → 3D (`.glb`) HTTP service (TripoSR) |
