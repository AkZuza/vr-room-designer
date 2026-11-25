#!/usr/bin/env python3
"""Local single-image -> 3D (.glb) service for the VR Room Designer, backed by TripoSR.

POST the raw bytes of an image to /generate and get a binary glTF (.glb) back;
GET /health returns "ok". Everything runs on this machine, so the image never
leaves the laptop — the same privacy story as the local Ollama parser.

It is tuned for a low-VRAM laptop (e.g. a 4 GB RTX 3050): a modest marching-cubes
resolution and an automatic CPU fallback. Tune with environment variables:

    PORT=8008              # TCP port to listen on
    DEVICE=cuda:0|cpu      # default: cuda if available, else cpu
    MC_RESOLUTION=128      # marching-cubes grid; lower = less VRAM, coarser mesh
    CHUNK_SIZE=8192        # renderer chunk; lower if you hit CUDA out-of-memory
    FOREGROUND_RATIO=0.85  # how much of the frame the object fills after bg removal
    NO_REMOVE_BG=1         # skip background removal (input is already cut out)

Run it from inside a checkout of TripoSR (so the `tsr` package is importable):
see setup.md in this folder.
"""

import io
import os
import threading
import http.server
import socketserver

import numpy as np
import torch
from PIL import Image
import rembg

from tsr.system import TSR
from tsr.utils import remove_background, resize_foreground, to_gradio_3d_orientation


PORT = int(os.environ.get("PORT", "8008"))
DEVICE = os.environ.get("DEVICE") or ("cuda:0" if torch.cuda.is_available() else "cpu")
MC_RESOLUTION = int(os.environ.get("MC_RESOLUTION", "128"))
CHUNK_SIZE = int(os.environ.get("CHUNK_SIZE", "8192"))
FOREGROUND_RATIO = float(os.environ.get("FOREGROUND_RATIO", "0.85"))
REMOVE_BG = os.environ.get("NO_REMOVE_BG", "") == ""

print(f"[image3d] loading TripoSR on {DEVICE} (mc_resolution={MC_RESOLUTION}) …", flush=True)
_model = TSR.from_pretrained("stabilityai/TripoSR", config_name="config.yaml", weight_name="model.ckpt")
_model.renderer.set_chunk_size(CHUNK_SIZE)
_model.to(DEVICE)
_rembg = rembg.new_session()
_lock = threading.Lock()   # the model + GPU memory are shared; serialise requests
print("[image3d] ready.", flush=True)


def generate_glb(image_bytes: bytes) -> bytes:
    """One image's worth of bytes -> a .glb byte string (vertex-coloured mesh)."""
    img = Image.open(io.BytesIO(image_bytes)).convert("RGBA")
    if REMOVE_BG:
        img = remove_background(img, _rembg)
        img = resize_foreground(img, FOREGROUND_RATIO)
    # Composite onto a neutral grey background (what TripoSR expects).
    arr = np.array(img).astype(np.float32) / 255.0
    if arr.shape[2] == 4:
        arr = arr[:, :, :3] * arr[:, :, 3:4] + (1.0 - arr[:, :, 3:4]) * 0.5
    img = Image.fromarray((arr * 255.0).astype(np.uint8))

    with torch.no_grad():
        scene_codes = _model([img], device=DEVICE)
    # has_vertex_color=True -> the mesh carries per-vertex colour (no UV bake needed).
    meshes = _model.extract_mesh(scene_codes, True, resolution=MC_RESOLUTION)
    mesh = to_gradio_3d_orientation(meshes[0])   # upright, +Y up, for Godot
    data = mesh.export(file_type="glb")
    return data if isinstance(data, (bytes, bytearray)) else bytes(data)


class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path.startswith("/health"):
            self._send(200, b"ok", "text/plain")
        else:
            self._send(404, b"not found", "text/plain")

    def do_POST(self):
        if not self.path.startswith("/generate"):
            self._send(404, b"not found", "text/plain")
            return
        n = int(self.headers.get("Content-Length", 0))
        body = self.rfile.read(n) if n else b""
        if not body:
            self._send(400, b"empty image", "text/plain")
            return
        try:
            with _lock:
                glb = generate_glb(body)
        except Exception as exc:   # report, don't crash the server
            self._send(500, f"generation failed: {exc}".encode("utf-8"), "text/plain")
            return
        self._send(200, glb, "model/gltf-binary")

    def _send(self, code: int, data: bytes, ctype: str):
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def log_message(self, *_args):
        pass   # quiet


class Server(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True


if __name__ == "__main__":
    print(f"[image3d] serving on http://127.0.0.1:{PORT}  (POST /generate, GET /health)", flush=True)
    Server(("127.0.0.1", PORT), Handler).serve_forever()
