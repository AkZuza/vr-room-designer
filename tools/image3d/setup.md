# Image → 3D service (local TripoSR)

Turns a single image into a `.glb` model, entirely on your machine, and serves it
over HTTP so the VR Room Designer can drop it into the room. Mirrors the local
Ollama parser: a small service you start and leave running.

> Your laptop's RTX 3050 has **4 GB VRAM**, which is marginal for image-to-3D. The
> defaults here (marching-cubes resolution 128) are chosen to fit; if you still hit
> CUDA out-of-memory, run on the **CPU** (`DEVICE=cpu`) — slower (minutes per model)
> but reliable.

## 1. Install TripoSR

`serve.py` imports TripoSR's `tsr` package, so run it from a TripoSR checkout.

```bash
git clone https://github.com/VAST-AI-Research/TripoSR
cd TripoSR
python -m venv venv && source venv/bin/activate
pip install --upgrade pip wheel

# PyTorch first — pick the build that matches your setup:
#   CUDA 12.x GPU:  pip install torch torchvision --index-url https://download.pytorch.org/whl/cu121
#   CPU only:       pip install torch torchvision --index-url https://download.pytorch.org/whl/cpu
pip install -r requirements.txt       # TripoSR's deps (includes rembg, trimesh, torchmcubes)
```

If `torchmcubes` fails to build, install it on its own (it needs a C++/CUDA
toolchain): `pip install git+https://github.com/tatsy/torchmcubes.git`. On the CPU
path a CPU build is fine.

## 2. Start the service

Copy `serve.py` from this folder into the TripoSR checkout (so `tsr` is importable),
then:

```bash
# GPU, low-VRAM defaults (mc-resolution 128):
python serve.py

# If the GPU runs out of memory, fall back to CPU (slow but safe):
DEVICE=cpu python serve.py

# Other knobs:
MC_RESOLUTION=96 CHUNK_SIZE=4096 PORT=8008 python serve.py
```

The **first run downloads** the ~1.7 GB TripoSR weights from Hugging Face. When you
see `[image3d] ready.` it's listening on `http://127.0.0.1:8008`.

Check it:

```bash
curl http://127.0.0.1:8008/health          # -> ok
curl --data-binary @chair.png http://127.0.0.1:8008/generate -o out.glb
```

## 3. Use it in the app

In the designer's bottom bar, the **IMAGE → 3D** row: pick what to *fit as* (so the
model lands at a believable size — a chair-sized thing vs. a sofa-sized thing), click
**Generate from image…**, and choose a photo. The app POSTs the image to the service,
receives the `.glb`, auto-scales it and drops it into the room (room A / back wall by
default); then click it to nudge, rotate or resize.

Point the app at a non-default host/port with `config/secrets.cfg`:

```ini
[image3d]
host="http://localhost:8008"
```

## Tips for a good result

- **One object, plain background, shot roughly head-on.** Background removal runs
  automatically, but a clean subject helps a lot.
- The **unseen back is inferred** — single-image reconstruction guesses the far side.
  Expect a good front, an approximate back. Rotate it so its best side faces the room.
- Furniture-like objects (chairs, lamps, plants, appliances) reconstruct better than
  thin or transparent things.
- Lower `MC_RESOLUTION` for speed/VRAM, raise it (e.g. 192/256 on the CPU) for detail.
