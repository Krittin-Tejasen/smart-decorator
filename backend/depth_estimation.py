"""
depth_estimation.py
───────────────────
Monocular metric depth estimation for uploaded room photos, used when the
user scanned the room with LiDAR but chose to upload their own photo instead
of capturing one inside the AR session.

Model: Depth-Anything-V2-Metric-Indoor-Small-hf
  • ~24 M parameters, CPU-friendly (~1–2 s per 640-px image)
  • Returns absolute depth in metres, calibrated for indoor scenes
  • Auto-downloaded from HuggingFace on first call and cached

Output format matches the iOS LiDAR depth encoding used by the rest of the
pipeline (closer = brighter, 0 = no valid depth), so spatial_measurement.py's
decode_depth_png() can consume it unchanged.
"""

from __future__ import annotations

import base64
import os
import threading
import time
from io import BytesIO
from typing import TYPE_CHECKING

import numpy as np
from PIL import Image

_DEBUG = os.getenv("DEBUG_SIZING", "").lower() in ("1", "true")
_DEBUG_DIR = os.path.join(os.path.dirname(__file__), "debug_sizing")

if TYPE_CHECKING:
    from transformers import Pipeline

_MODEL_ID = "depth-anything/Depth-Anything-V2-Metric-Indoor-Small-hf"
_pipe: "Pipeline | None" = None
_lock = threading.Lock()


def _get_pipeline() -> "Pipeline":
    global _pipe
    if _pipe is None:
        with _lock:
            if _pipe is None:
                from transformers import pipeline as hf_pipeline
                _pipe = hf_pipeline(
                    task="depth-estimation",
                    model=_MODEL_ID,
                )
    return _pipe


def predict_depth(
    image_bytes: bytes,
    target_size: int = 640,
) -> tuple[np.ndarray, tuple[int, int]]:
    """(depth in metres at inference size, original (width, height))."""
    original = Image.open(BytesIO(image_bytes)).convert("RGB")
    orig_w, orig_h = original.size

    # Downscale for inference — Depth Anything V2 works at any resolution but
    # smaller is faster and accuracy is nearly identical at 640 px.
    scale = min(target_size / max(orig_w, orig_h), 1.0)
    infer_w = max(int(orig_w * scale) // 14 * 14, 14)  # multiple of patch size
    infer_h = max(int(orig_h * scale) // 14 * 14, 14)
    infer_img = original.resize((infer_w, infer_h), Image.LANCZOS)

    t0 = time.time()
    pipe = _get_pipeline()
    result = pipe(infer_img)
    elapsed = time.time() - t0
    # result["predicted_depth"] is the metric depth tensor (metres).
    # result["depth"] is a normalized PIL image (0-255) for visualization only —
    # treating it as metres would give depths of 0-255 m instead of 0-10 m.
    pt = result["predicted_depth"]
    depth_arr: np.ndarray = (
        pt.squeeze().numpy() if hasattr(pt, "numpy") else np.asarray(pt).squeeze()
    ).astype(np.float32)

    print(f"[depth_est] orig={orig_w}x{orig_h} infer={infer_w}x{infer_h} "
          f"scale={scale:.3f} elapsed={elapsed:.2f}s "
          f"raw_output_shape={depth_arr.shape}")

    return depth_arr, (orig_w, orig_h)


def estimate_depth(
    image_bytes: bytes,
    target_size: int = 640,
) -> tuple[str, float, float]:
    """Run monocular depth estimation on a room photo.

    Returns (depth_png_b64, depth_min_m, depth_max_m) using the same encoding
    as the iOS LiDAR pipeline: pixel = (1 - (d - min) / range) * 255, so
    closer pixels are brighter and 0 marks invalid/missing depth.

    ``target_size`` caps the longer side before inference for speed; the
    output depth map is resized back to the original image dimensions.
    """
    depth_arr, (orig_w, orig_h) = predict_depth(image_bytes, target_size)

    # Resize back to original dimensions so masks from the full-res segmentation
    # align correctly when spatial_measurement.py scales pixel coordinates.
    depth_pil = Image.fromarray(depth_arr).resize((orig_w, orig_h), Image.BILINEAR)
    depth_arr = np.array(depth_pil, dtype=np.float32)

    # Replace any non-positive values (sky/background with no valid depth) with
    # a large sentinel so they don't corrupt the min, then mask them to 0.
    valid = depth_arr > 0.05
    depth_min_m = float(depth_arr[valid].min()) if valid.any() else 0.1
    depth_max_m = float(depth_arr[valid].max()) if valid.any() else 5.0

    if valid.any():
        vals = depth_arr[valid]
        print(f"[depth_est] resized_to={orig_w}x{orig_h} valid_px={int(valid.sum())}/{depth_arr.size} "
              f"depth: min={depth_min_m:.3f}m max={depth_max_m:.3f}m "
              f"mean={float(vals.mean()):.3f}m p25={float(np.percentile(vals,25)):.3f}m "
              f"p50={float(np.median(vals)):.3f}m p75={float(np.percentile(vals,75)):.3f}m")
    else:
        print("[depth_est] WARNING: no valid depth pixels after resize!")

    # Encode to the same greyscale PNG format as iOS LiDAR:
    # pixel = (1 - (depth - min) / range) * 255, invalid → 0
    depth_range = max(depth_max_m - depth_min_m, 1e-4)
    encoded = np.where(
        valid,
        ((1.0 - (depth_arr - depth_min_m) / depth_range) * 255).clip(0, 255),
        0,
    ).astype(np.uint8)

    buf = BytesIO()
    Image.fromarray(encoded, mode="L").save(buf, format="PNG")
    b64 = base64.b64encode(buf.getvalue()).decode()

    if _DEBUG:
        os.makedirs(_DEBUG_DIR, exist_ok=True)
        ts = f"{int(time.time() * 1000) % 100_000_000:08d}"
        # Save raw metric depth as false-colour PNG (closer = brighter)
        vis = np.zeros(depth_arr.shape, dtype=np.uint8)
        if valid.any():
            d_range = max(depth_max_m - depth_min_m, 1e-4)
            vis[valid] = ((1.0 - (depth_arr[valid] - depth_min_m) / d_range) * 255).clip(0, 255).astype(np.uint8)
        raw_path = os.path.join(_DEBUG_DIR, f"{ts}_depth_est_raw.png")
        Image.fromarray(vis, mode="L").save(raw_path)
        # Save the encoded PNG (what gets sent to spatial_measurement)
        enc_path = os.path.join(_DEBUG_DIR, f"{ts}_depth_est_encoded.png")
        Image.fromarray(encoded, mode="L").save(enc_path)
        print(f"[debug] depth_est raw PNG saved: {raw_path}")
        print(f"[debug] depth_est encoded PNG saved: {enc_path}")

    return b64, depth_min_m, depth_max_m
