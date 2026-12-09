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
    NO_STRAIGHTEN=1        # skip the auto-upright/axis-align pass (keep raw camera tilt)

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
import trimesh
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
STRAIGHTEN = os.environ.get("NO_STRAIGHTEN", "") == ""

print(f"[image3d] loading TripoSR on {DEVICE} (mc_resolution={MC_RESOLUTION}) …", flush=True)
_model = TSR.from_pretrained("stabilityai/TripoSR", config_name="config.yaml", weight_name="model.ckpt")
_model.renderer.set_chunk_size(CHUNK_SIZE)
_model.to(DEVICE)
_rembg = rembg.new_session()
_lock = threading.Lock()   # the model + GPU memory are shared; serialise requests
print("[image3d] ready.", flush=True)


def straighten(mesh):
    """Snap a tilted reconstruction to axis-aligned & upright.

    TripoSR reconstructs the object in the camera's view, so a photo shot at a
    slight angle or from above yields a mesh that leans. We find the object's
    own box axes (the minimum-volume oriented bounding box) and rotate the mesh
    so those axes line up with the world axes — keeping whichever box axis is
    nearest the current 'up' (+Y, set by to_gradio_3d_orientation) as the new up,
    and whichever is nearest the current 'right' as the new X. The object's
    overall facing is preserved; only the lean is removed. The result stands
    perpendicular to the floor with its faces parallel to the walls.

    Best-effort: if the OBB can't be computed, the mesh is returned untouched.
    """
    try:
        # transform maps the mesh into its OBB frame (axis-aligned, centred);
        # R is its rotation part, so world axis k lands on column R[:, k].
        transform, _extents = trimesh.bounds.oriented_bounds(mesh)
    except Exception as exc:
        print(f"[image3d] straighten skipped: {exc}", flush=True)
        return mesh

    R = transform[:3, :3]
    up_in_box = R @ np.array([0.0, 1.0, 0.0])      # current up, in the OBB frame
    right_in_box = R @ np.array([1.0, 0.0, 0.0])   # current right, in the OBB frame

    # The OBB axis most aligned with the current up becomes the new +Y.
    up_idx = int(np.argmax(np.abs(up_in_box)))
    up_sign = 1.0 if up_in_box[up_idx] >= 0.0 else -1.0

    # Of the two remaining OBB axes, the one most aligned with the current
    # right becomes the new +X; the third is fixed by a right-handed cross.
    remaining = [i for i in (0, 1, 2) if i != up_idx]
    x_idx = remaining[int(np.argmax(np.abs(right_in_box[remaining])))]
    x_sign = 1.0 if right_in_box[x_idx] >= 0.0 else -1.0

    ex = np.zeros(3); ex[x_idx] = x_sign     # new X basis vector, in the OBB frame
    ey = np.zeros(3); ey[up_idx] = up_sign   # new Y basis vector, in the OBB frame
    ez = np.cross(ex, ey)                    # new Z, right-handed

    # P rotates OBB-frame coords onto the upright world frame (rows are the
    # new basis vectors). Compose with `transform` so it's one rigid move.
    P = np.eye(4)
    P[:3, :3] = np.vstack([ex, ey, ez])
    out = mesh.copy()
    out.apply_transform(P @ transform)
    return out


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
    mesh = to_gradio_3d_orientation(meshes[0])   # rough +Y up, for Godot
    if STRAIGHTEN:
        mesh = straighten(mesh)   # remove the camera-angle lean; square to the axes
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
