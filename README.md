# VR Room Designer

An AI-assisted room designer: see your real room through the laptop webcam, type
what furniture you want ("put a sofa against the back wall"), and it appears in a
virtual square room laid over the camera feed.

Built with **Blender** (furniture assets) + **Godot 4.7** (engine) + the
**Claude API** (turns your sentence into furniture placements).

> For a spoken demo script and a "how it works" tour, see
> [`docs/walkthrough.md`](docs/walkthrough.md); for a function-level, in-depth
> explanation of the code, see [`docs/code-internals.md`](docs/code-internals.md).

## Status

| Step | Feature | State |
|------|---------|-------|
| 1 | Live webcam backdrop | ✅ done |
| 2 | Virtual square room + one placed object (sofa) | ✅ done |
| 3 | Text box → keyword parser → placement (offline) | ✅ done |
| 4 | Claude parser (structured JSON) + keyword fallback | ✅ done |
| 5 | add / move / remove + full furniture set | ✅ done |
| 6 | load real `.glb` models (URL or path) + precise placement | ✅ done |
| 7 | upload an image → hang it as a wall photo + UI polish + grounded LLM | ✅ done |
| 8 | upload a top-down floor plan → labelled rooms (A, B, C…) + place by room | ✅ done |
| 9 | single image → 3D model (local TripoSR) → placed in the room | ✅ done |

Step 3 already supports **add / move / remove** and all six built-in types
(sofa, chair, table, bed, lamp, shelf) as Godot box primitives. Step 4 adds the
Claude API path alongside the keyword parser (emitting the same action shape).
Step 6 lets you drop in **any public `.glb`/`.gltf` model** by URL or local path
— it is auto-scaled to fit the room — and adds **click-to-select fine
placement** (nudge, rotate, resize) so items land exactly where you want.

The main scene is `scenes/Room.tscn` (step 2). The step-1 webcam-only scene is
kept at `scenes/Main.tscn` for reference — set `run/main_scene` in
`project.godot` back to it if you want to test the camera in isolation.

## Run it

Requires Godot **4.7+** (the Linux camera backend is not in older versions) and a
connected webcam.

```bash
# from the project root:
godot --path .
# or just: godot   (if you launch from this folder)
```

You should see a translucent square room with a sofa against the back wall,
composited over the live camera.

The bottom bar has three rows: a free-text command box, a row of **quick-add
buttons** (one per item — instant, no LLM round-trip), and a **wall-photo
uploader** (pick a wall, click *Upload image…*). While the LLM is thinking the
inputs are disabled and the status line turns cyan.

Type a command in the command box and press **Enter** (or click **Send**), e.g.:
- `put a sofa on the back wall`
- `add a chair by the east wall`
- `move the sofa to the right`
- `remove the lamp`
- `place a table in the middle of the room`

Items: sofa, chair, table, bed, lamp, shelf. Walls: back/front/left/right (or
north/south/west/east), plus "middle of the room". Slots: left / center / right.
Size words ("big", "small", "huge", "tiny") and an explicit angle ("turn it 45
degrees") are understood too.

### Loading real models (`.glb` / `.gltf`)

Point at any publicly hosted model or a file on disk and it is downloaded (URLs
are cached), **auto-scaled to a believable size** for its type, and seated on the
floor:

- `add a plant from https://example.com/plant.glb in the left corner`
- `put a chair from /home/me/models/eames.glb on the east wall`
- `add a huge statue from models/statue.glb in the middle`

Name the generic type it's closest to (chair, table, lamp…) so it gets a sensible
fit size; if the download or file fails, it falls back to the matching box so the
command still lands. Only the glTF data is parsed — no code from the file runs.

### Precise placement & orientation

**Click any item** to select it (a yellow box highlights it), then fine-tune with
the keyboard — the command box loses focus so the keys reach the scene:

- **Arrow keys** — nudge along the floor (**Shift** = bigger steps)
- **Q / E** — rotate (**Shift** = 1° at a time)
- **- / =** — shrink / grow
- **Delete** — remove it
- **Esc** or click empty space — deselect; click the text box to type again

You can also place exactly from a command: `put a table at x 1.2 z -0.5 turned 45
degrees`. Items now sit **flush against their wall** regardless of size (a bed no
longer clips through the back wall), and nothing can be pushed outside the room.

### Hanging a photo on a wall

Pick a wall in the **Wall photo on** dropdown (back / left / right / front), click
**Upload image…**, and choose a `.png` / `.jpg` / `.webp` / `.bmp` from disk. The
image is loaded locally (never uploaded anywhere), aspect-corrected, framed, and
hung flat against that wall facing into the room. Click it and press **Delete** to
take it down. Only the pixels are read — no file is executed.

### Floor plans → rooms A, B, C

Click **Load floor plan…** and choose a **top-down plan image** (walls as dark
lines on a light background works best). The app, entirely offline:

1. downscales the image and thresholds dark pixels as walls,
2. flood-fills the space reachable from the border as "outside",
3. labels each remaining enclosed region as a room, dropping specks,
4. names the rooms **A, B, C…** in reading order (top-to-bottom, left-to-right),
5. maps everything into world metres.

The square room is replaced by the generated plan: coloured floor regions, low
extruded walls, and a floating **A / B / C** label floating over each room. Then
place furniture **by room**:

- `put a sofa in room B`
- `add a lamp in the corner of room C`
- `add a big table in room A on the left`

A command with no room named drops into room A. It's all deterministic — the same
image always produces the same rooms. (Analysis is tuned for clean line drawings;
a photographed or heavily shaded plan may merge or split rooms.)

### Turning a photo into a 3D model (local, offline)

The **IMAGE → 3D** row generates a model from a single image using a local
[TripoSR](https://github.com/VAST-AI-Research/TripoSR) service — no cloud, the image
never leaves the machine. Pick what to *fit as* (so it lands at a believable size),
click **Generate from image…**, choose a photo, and the resulting `.glb` is
auto-scaled and dropped into the room (then clickable to nudge/rotate/resize).

With **auto-detect** ticked (the default), a local **vision model** looks at the
photo first and *understands what the furniture is* — it sets the fit type and names
the object automatically, so you don't have to pick from the dropdown. It runs
through [Ollama](https://ollama.com) with a small vision model; pull one once:

```bash
ollama pull moondream     # ~1.7B, light enough for a 4 GB GPU
```

The image is sent only to your local Ollama server. The answer is grammar-constrained
to one of the fit types (so even a tiny model gives a usable result), and if Ollama or
the model isn't reachable it silently falls back to whatever the dropdown shows — so
generation never blocks. Configure it under `[vision]` in `config/secrets.cfg`
(defaults to the `[ollama]` host + `moondream`).

It needs the service running — a one-time setup, then `python serve.py`, just like
`ollama serve`. See [`tools/image3d/setup.md`](tools/image3d/setup.md). Best results:
one object, plain background, shot head-on (the unseen back is inferred from the one
view). Without the service running, the button simply reports it's unreachable.

### Other controls
- **Left-drag** — orbit the camera
- **Wheel** — zoom
- **Space** — toggle the webcam backdrop
- **R** — reset the view
- **Esc** — deselect (or quit when nothing is selected)

> Note: only one program can hold the webcam at a time. If the feed is black,
> close any other app (or an earlier copy of this one) using `/dev/video0`.

## Enabling the LLM parser (step 4)

Without `config/secrets.cfg` the app uses the **offline keyword parser** (exact
words only). An LLM upgrades it to understand loose phrasing like "make the room
cosy". Either backend **always falls back to the keyword parser** on any error,
so the app never breaks. Pick one with `provider` in `config/secrets.cfg`
(copy `config/secrets.example.cfg` to start):

```ini
[general]
provider="ollama"   ; "ollama" (local), "claude" (cloud), or "off"
```

### Option A — Ollama (local, private, free) — recommended

Runs a model entirely on your machine; nothing leaves the laptop, no API key.

1. Start the Ollama server and leave it running: `ollama serve`
2. Pull a model if needed (small and works well here): `ollama pull llama3.2`
3. In `config/secrets.cfg`:
   ```ini
   [general]
   provider="ollama"
   [ollama]
   host="http://localhost:11434"
   model="llama3.2"
   ```
4. Run the app. The bar should say **"Local LLM ON — Ollama (llama3.2)"**.
   Try: `make it cosy with a lamp and an armchair`.

The first command after launch is slower (the model loads into memory), then it's
fast. It uses Ollama's structured-outputs `format` field, so the model is
constrained to return exactly the placement schema.

### Option B — Claude API (cloud)

1. Get a key from `console.anthropic.com` → API keys (`sk-ant-...`).
2. In `config/secrets.cfg`:
   ```ini
   [general]
   provider="claude"
   [anthropic]
   api_key="sk-ant-xxxxxxxx..."
   model="claude-haiku-5-5"
   ```
3. Run the app — the bar should say **"Claude parser ON"**.

The key is sent only to `api.anthropic.com`. Billing: Haiku 5.5 is ~$0.10 per
million input tokens, so testing costs fractions of a cent. Desktop only (the
Anthropic API can't be called from a web export).

`config/secrets.cfg` is git-ignored, so no key is ever committed.

## Verified environment

- Godot 4.7.2, Arch Linux
- Logitech C270 on `/dev/video0`, 640×480 @ 30 fps
- The Linux backend exposes the feed as a single **RGB** image, so no YCbCr
  conversion shader is needed — a plain `CameraTexture → TextureRect` works.

## Troubleshooting

- **"No camera found"**: another app may be holding the camera, or your user
  can't read `/dev/video0`. Check with `ls -l /dev/video*`; if the group is
  `video` and you're not in it, either add yourself (`sudo usermod -aG video
  $USER`, then re-login) or rely on the per-session ACL that logind sets for the
  active seat.
- **Black window**: confirm the device works outside Godot:
  `ffmpeg -f v4l2 -i /dev/video0 -frames:v 1 test.jpg`

## Project layout

```
cgvr_lab/
├── project.godot                 # Godot project config (main scene = Room.tscn)
├── scenes/
│   ├── Room.tscn                 # main scene (steps 2-4)
│   └── Main.tscn                 # step-1 webcam-only scene (reference)
├── scripts/
│   ├── room.gd                   # scene: room, camera, UI, placement, selection, router
│   ├── camera_backdrop.gd        # step-1 webcam backdrop (reference)
│   ├── furniture_library.gd      # builds each item from primitives; fit sizes + AABB utils
│   ├── model_loader.gd           # downloads/loads a .glb/.gltf and auto-scales it
│   ├── floor_plan.gd             # top-down image → labelled rooms (offline analysis)
│   ├── image3d_client.gd         # sends an image to the local TripoSR service, gets a .glb
│   ├── llm_schema.gd             # shared action schema + prompt + few-shot examples
│   ├── command_parser.gd         # offline keyword parser → action JSON
│   ├── claude_client.gd          # Claude API path (structured outputs)
│   └── ollama_client.gd          # local Ollama path (structured outputs)
├── furniture/                    # .glb files from Blender (optional local assets)
├── tools/
│   └── image3d/                  # local single-image → 3D (.glb) service (TripoSR)
│       ├── serve.py              #   POST an image → get a .glb back
│       └── setup.md              #   how to install & run it
└── config/
    ├── secrets.example.cfg       # copy to secrets.cfg, add your Claude key
    └── secrets.cfg               # git-ignored (your key)
```

## How parsing works (step 3 + 4)

`room.gd` routes each typed command to the backend chosen by `provider` in
`secrets.cfg`: `ollama_client.gd` (local llama3.2) or `claude_client.gd` (Claude
Haiku 5.5), both using **structured outputs** to force the action schema. On any
failure — or with no config — it falls back to `command_parser.gd`. All three
emit the identical shape, so the renderer is parser-agnostic:

```json
{ "actions": [
    { "op": "add", "item": "sofa", "wall": "north", "slot": "center",
      "x": null, "z": null, "rotation_deg": null,
      "scale": null, "label": null, "model": null, "room": null }
] }
```

`x`/`z` are exact floor metres (override wall/slot when set), `scale` is a size
multiplier, `label` names a specific/custom object, `model` is a `.glb`/`.gltf`
URL or path to load instead of the box primitive, and `room` is a floor-plan room
letter (A, B, C…) to place inside when a plan is loaded. The schema, system prompt and
few-shot examples live once in `scripts/llm_schema.gd`, shared by both LLM
clients so they can't drift. Each command also carries a short description of
what's already in the room, so the model can resolve "move it" or "the chair".

### Accuracy: normalisation + grounding

A small local model (llama3.2, 3B) returns schema-valid JSON but often with the
wrong *values* — a misread direction, a string where a number belongs, an
out-of-range coordinate. `LlmSchema.normalize_actions()` runs on every LLM reply
(both backends) and:

1. **Repairs each action** — coerces types, clamps `x`/`z` into the room, drops a
   lone coordinate, validates every enum (bad values fall back to safe defaults),
   and maps item synonyms (`couch → sofa`).
2. **Grounds single-action commands against the user's own words** — when the text
   states something unambiguously (an explicit wall, a size word, an angle, exact
   coordinates, or "remove"/"delete"), that fact overrides the model, since a
   literal instruction beats a 3B model's guess. `CommandParser.detect_signals()`
   extracts those high-confidence signals. Grounding is skipped when there are
   several actions (a single "east" can't be attributed to each).

To keep the few-shot context from being truncated the Ollama request sets
`num_ctx` 4096 and a fixed `seed`, so the same sentence maps the same way. The
offline keyword parser also now understands explicit `x`/`z` coordinates.
