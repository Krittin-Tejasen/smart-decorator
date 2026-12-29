"""
spatial_measurement.py
───────────────────────
Estimates real-world furniture dimensions (width, depth, height) for items
segmented in a generated room image, using the room's LiDAR depth map and
camera intrinsics/extrinsics captured during the original scan.

This relies on generation.py's prompt explicitly preserving camera framing
and room layout (see _STRUCTURE_PRESERVATION_CLAUSE there) — the original
scan's floor depth is only valid for the generated image's pixels because
the camera angle/perspective is guaranteed not to change. If that prompt
constraint is ever relaxed to allow re-framing the scene, these numbers
would be wrong without any error being raised. Treat it as load-bearing.

LiDAR approach (measure_furniture):
  1. Look up the original scan's depth at every pixel inside the segmentation
     mask, and unproject each one into a 3-D world point (ARKit: +Y is up).
  2. Height = top of those points minus the floor level, which is read from the
     whole depth map. Items that hang or sit on other furniture are measured
     from their own lowest point instead.
  3. Width/depth = sides of the tightest rectangle around the points seen from
     above, so they follow the item's own edges and not the camera's view.

Only surfaces the camera saw are measured, so a side hidden from view (the
far half of a chair, say) makes that dimension come out short.

Returns None (never a guessed number) whenever too few valid depth samples
survive — e.g. the original floor was occluded at that spot, or the scan
simply has no depth data there.

Known limitation: this assumes the mask's pixel grid, the depth map's pixel
grid, and the intrinsics' image space all share one consistent orientation
(landscape, matching ARFrame.capturedImage and ARDepthData.depthMap).
"""

from __future__ import annotations

import base64
import itertools
import json
import math
import os
import re
import time
from io import BytesIO
from typing import Any

import numpy as np
from PIL import Image, ImageDraw

# Minimum number of valid depth samples before an item is trusted enough to
# report a size.
_MIN_VALID_SAMPLES = 5

# Items measured from their own lowest point, because they don't stand on the
# floor. Every other label is measured from the floor, which also covers legs
# the mask or the depth map missed.
_OFF_FLOOR_LABELS = frozenset({
    "artwork", "mirror", "curtain", "blinds", "pendant lamp", "chandelier",
    "table lamp", "vase", "decoration",
})

# A mask wider than this share of the image has almost certainly swallowed
# the background. Long tables seen at an angle reach about 75 %.
_MAX_MASK_WIDTH_FRACTION = 0.90

# Depth values at or below this (metres) are treated as "no real sample" —
# matches how the iOS encoder leaves unmeasured pixels at 0.
_MIN_VALID_DEPTH_M = 0.05

# Set DEBUG_SIZING=true in backend/.env (or env) to dump intermediate images
# and verbose per-sample logs to backend/debug_sizing/.
_DEBUG = os.getenv("DEBUG_SIZING", "").lower() in ("1", "true")
_DEBUG_DIR = os.path.join(os.path.dirname(__file__), "debug_sizing")


def _dbg_dir() -> str:
    os.makedirs(_DEBUG_DIR, exist_ok=True)
    return _DEBUG_DIR


def _ts() -> str:
    """Short timestamp for unique debug filenames."""
    return f"{int(time.time() * 1000) % 100_000_000:08d}"


def _save_depth_png(depth: np.ndarray, label: str) -> str:
    """Save depth array as a grayscale false-colour PNG (closer = brighter).
    Returns the saved path."""
    valid = depth > 0
    vis = np.zeros(depth.shape, dtype=np.uint8)
    if valid.any():
        d_min, d_max = float(depth[valid].min()), float(depth[valid].max())
        d_range = max(d_max - d_min, 1e-4)
        vis[valid] = ((1.0 - (depth[valid] - d_min) / d_range) * 255).clip(0, 255).astype(np.uint8)
    path = os.path.join(_dbg_dir(), f"{label}.png")
    Image.fromarray(vis, mode="L").save(path)
    return path


def _save_mask_png(mask: np.ndarray, label: str) -> str:
    path = os.path.join(_dbg_dir(), f"{label}.png")
    Image.fromarray((mask * 255).astype(np.uint8), mode="L").save(path)
    return path


def _save_composite(
    depth: np.ndarray,
    mask: np.ndarray,
    sample_pixels: list[tuple[int, int]],  # (depth-space col, depth-space row)
    label: str,
) -> str:
    """Depth map (greyscale) with mask boundary and sample points overlaid."""
    valid = depth > 0
    vis = np.zeros(depth.shape, dtype=np.uint8)
    if valid.any():
        d_min, d_max = float(depth[valid].min()), float(depth[valid].max())
        d_range = max(d_max - d_min, 1e-4)
        vis[valid] = ((1.0 - (depth[valid] - d_min) / d_range) * 255).clip(0, 255).astype(np.uint8)

    img = Image.fromarray(vis, mode="L").convert("RGB")
    dh, dw = depth.shape
    mh, mw = mask.shape

    # Scale mask to depth-map size and draw its outline in green
    if mw != dw or mh != dh:
        mask_pil = Image.fromarray((mask * 255).astype(np.uint8)).resize((dw, dh), Image.NEAREST)
        mask_scaled = np.array(mask_pil) > 127
    else:
        mask_scaled = mask

    draw = ImageDraw.Draw(img)
    # Highlight mask boundary pixels
    for r in range(dh):
        for c in range(dw):
            if not mask_scaled[r, c]:
                continue
            is_edge = (
                (r == 0 or not mask_scaled[r - 1, c])
                or (r == dh - 1 or not mask_scaled[r + 1, c])
                or (c == 0 or not mask_scaled[r, c - 1])
                or (c == dw - 1 or not mask_scaled[r, c + 1])
            )
            if is_edge:
                img.putpixel((c, r), (0, 200, 0))

    # Draw sample points as small red circles
    for (sc, sr) in sample_pixels:
        draw.ellipse([sc - 2, sr - 2, sc + 2, sr + 2], fill=(255, 50, 50))

    path = os.path.join(_dbg_dir(), f"{label}.png")
    img.save(path)
    return path


def decode_depth_png(png_b64: str, min_m: float, max_m: float) -> np.ndarray:
    """Inverse of iOS's RoomCaptureState.extractDepthPNG, which encodes
    pixel = (1 - (depth - min)/range) * 255 (closer = brighter). Returns a
    float32 array in metres; 0.0 marks pixels with no valid depth at capture.
    """
    raw = base64.b64decode(png_b64)
    img = Image.open(BytesIO(raw)).convert("L")
    pixels = np.asarray(img, dtype=np.float32)
    depth_range = max(max_m - min_m, 1e-4)
    depth_m = max_m - (pixels / 255.0) * depth_range
    # iOS leaves "no valid depth" pixels at 0, which decodes to max_m above —
    # mask those back out to 0 so they're correctly treated as missing.
    result = np.where(pixels > 0, depth_m, 0.0)

    if _DEBUG:
        valid = result > _MIN_VALID_DEPTH_M
        if valid.any():
            vals = result[valid]
            print(
                f"  [depth_decode] raw_png={pixels.shape[1]}x{pixels.shape[0]} "
                f"encoded_range=[{min_m:.3f},{max_m:.3f}]m "
                f"decoded valid_px={int(valid.sum())}/{result.size} "
                f"decoded_min={vals.min():.3f}m decoded_max={vals.max():.3f}m "
                f"decoded_mean={vals.mean():.3f}m decoded_p50={float(np.median(vals)):.3f}m"
            )
        else:
            print(f"  [depth_decode] WARNING: no valid pixels after decode! "
                  f"raw_png={pixels.shape[1]}x{pixels.shape[0]} range=[{min_m},{max_m}]")

    return result


def decode_mask_png(png_b64: str) -> np.ndarray:
    """Full-size binary mask (L mode, from segmentation.py) -> bool array."""
    raw = base64.b64decode(png_b64)
    img = Image.open(BytesIO(raw)).convert("L")
    return np.asarray(img) > 127


def unproject_pixel(
    u: float,
    v: float,
    depth_m: float,
    intrinsics: list[float],
    extrinsics: list[float],
) -> np.ndarray:
    """Pinhole unprojection into ARKit world space.

    `intrinsics`: row-major [fx,0,cx, 0,fy,cy, 0,0,1] (9 values).
    `extrinsics`: column-major 4x4 camera-to-world transform (16 values).
    """
    fx, cx = intrinsics[0], intrinsics[2]
    fy, cy = intrinsics[4], intrinsics[5]

    x_cam = (u - cx) / fx * depth_m
    y_cam = (cy - v) / fy * depth_m  # image rows grow down, camera Y grows up
    cam_point = np.array([x_cam, y_cam, -depth_m, 1.0])  # ARKit: camera looks down -Z

    m = np.array(extrinsics, dtype=np.float64).reshape(4, 4, order="F")
    world_point = m @ cam_point
    return world_point[:3]


def camera_position(extrinsics: list[float]) -> np.ndarray:
    """Camera world position = column 3 of the extrinsics matrix (indices 12-14)."""
    return np.array(extrinsics[12:15], dtype=np.float64)


def _unproject_grid(
    depth: np.ndarray,
    cam_w: float,
    cam_h: float,
    intrinsics: list[float],
    extrinsics: list[float],
) -> np.ndarray:
    """unproject_pixel for every depth-map pixel at once: (rows, cols, 3)."""
    fx, cx = intrinsics[0], intrinsics[2]
    fy, cy = intrinsics[4], intrinsics[5]
    dh, dw = depth.shape
    rows, cols = np.mgrid[0:dh, 0:dw]
    u = (cols + 0.5) / dw * cam_w
    v = (rows + 0.5) / dh * cam_h
    cam_points = np.stack(
        [(u - cx) / fx * depth, (cy - v) / fy * depth, -depth, np.ones_like(depth)],
        axis=-1,
    )
    m = np.array(extrinsics, dtype=np.float64).reshape(4, 4, order="F")
    return (cam_points @ m.T)[..., :3]


def _largest_cluster(points: np.ndarray, voxel: float = 0.12) -> np.ndarray:
    """The biggest connected group of points. Mask pixels that land on the wall
    or on furniture behind the item form separate groups and would stretch its
    footprint by metres."""
    cells: dict[tuple[int, ...], list[int]] = {}
    for i, key in enumerate(np.floor(points / voxel).astype(int).tolist()):
        cells.setdefault(tuple(key), []).append(i)
    neighbours = list(itertools.product((-1, 0, 1), repeat=3))
    best: list[int] = []
    seen: set[tuple[int, ...]] = set()
    for start in cells:
        if start in seen:
            continue
        seen.add(start)
        stack, group = [start], []
        while stack:
            x, y, z = stack.pop()
            group += cells[x, y, z]
            for dx, dy, dz in neighbours:
                near = (x + dx, y + dy, z + dz)
                if near in cells and near not in seen:
                    seen.add(near)
                    stack.append(near)
        if len(group) > len(best):
            best = group
    return points[best]


def _floor_level(heights: np.ndarray, camera_y: float) -> float:
    """World Y of the floor: the lowest well-populated 2 cm band of the depth
    points at least 0.5 m under the camera. The scan's own floorY can be off by
    15 cm, so it isn't used."""
    low = heights[heights < camera_y - 0.5]
    if low.size < _MIN_VALID_SAMPLES:
        return float(np.percentile(heights, 1))
    edges = np.arange(low.min(), low.max() + 0.04, 0.02)
    counts, edges = np.histogram(low, bins=edges)
    first = int(np.argmax(counts >= counts.max() * 0.3))
    band = first + int(np.argmax(counts[first:first + 3]))
    return float((edges[band] + edges[band + 1]) / 2)


def _footprint(xz: np.ndarray, camera_right: np.ndarray) -> tuple[float, float, float]:
    """(width, depth, angle in degrees) of the smallest rectangle around the
    points seen from above. Width is the side closer to the image's horizontal."""
    best = None
    for degrees in range(90):
        a = math.radians(degrees)
        axes = np.array([[math.cos(a), math.sin(a)], [-math.sin(a), math.cos(a)]])
        lo, hi = np.percentile(xz @ axes.T, [1, 99], axis=0)  # ignore stray points
        sides = hi - lo
        if best is None or sides[0] * sides[1] < best[0]:
            best = (sides[0] * sides[1], sides, axes, degrees)
    _, sides, axes, degrees = best
    wide = int(np.argmax(np.abs(axes @ camera_right)))
    return float(sides[wide]), float(sides[1 - wide]), float(degrees)


def _encode_depth_png(depth: np.ndarray) -> tuple[str, float, float]:
    """Inverse of decode_depth_png."""
    valid = depth > _MIN_VALID_DEPTH_M
    lo, hi = float(depth[valid].min()), float(depth[valid].max())
    scaled = (1 - (depth - lo) / max(hi - lo, 1e-4)) * 255
    buf = BytesIO()
    Image.fromarray(np.where(valid, np.clip(scaled, 1, 255), 0).astype(np.uint8)).save(buf, format="PNG")
    return base64.b64encode(buf.getvalue()).decode(), lo, hi


def scan_floor_level(
    depth_map_png_b64: str,
    depth_min_m: float,
    depth_max_m: float,
    intrinsics: list[float],
    extrinsics: list[float],
) -> float:
    """Floor height in the original scan, for measuring with another depth map."""
    depth = decode_depth_png(depth_map_png_b64, depth_min_m, depth_max_m)
    dh, dw = depth.shape
    cam_w = intrinsics[2] * 2.0
    points = _unproject_grid(depth, cam_w, cam_w * dh / dw, intrinsics, extrinsics)
    return _floor_level(
        points[depth > _MIN_VALID_DEPTH_M][:, 1], float(camera_position(extrinsics)[1])
    )


def calibrate_to_scan(
    estimate_png_b64: str,
    estimate_min_m: float,
    estimate_max_m: float,
    scan_png_b64: str,
    scan_min_m: float,
    scan_max_m: float,
    furniture_masks_b64: list[str],
) -> tuple[str, float, float]:
    """Correct a model's depth estimate of a generated image against the scan.

    The scan knows nothing about furniture the image model drew, but the floor,
    walls and ceiling are meant to be unchanged. Fit scale and offset there
    (ignoring furniture, and dropping the worst disagreements such as removed
    objects), then apply them to the whole estimate. Raises ValueError when
    there is too little unchanged room to fit against.
    """
    scan = decode_depth_png(scan_png_b64, scan_min_m, scan_max_m)
    size = (scan.shape[1], scan.shape[0])
    estimate = np.asarray(
        Image.fromarray(decode_depth_png(estimate_png_b64, estimate_min_m, estimate_max_m))
        .resize(size, Image.BILINEAR)
    )
    room = (scan > _MIN_VALID_DEPTH_M) & (estimate > _MIN_VALID_DEPTH_M)
    for mask_b64 in furniture_masks_b64:
        mask = decode_mask_png(mask_b64)
        room &= ~(np.asarray(Image.fromarray(mask.astype(np.uint8) * 255).resize(size, Image.BOX)) > 0)
    x, y = estimate[room], scan[room]
    if x.size < 500:
        raise ValueError(f"only {x.size} unchanged room pixels to calibrate depth against")

    keep = np.ones(x.size, dtype=bool)
    for _ in range(8):
        scale, offset = np.polyfit(x[keep], y[keep], 1)
        error = np.abs(scale * x + offset - y) / y
        keep = error <= np.percentile(error, 60)
    if scale <= 0:
        raise ValueError("estimated depth does not follow the scan")
    print(f"[sizing/generated] depth fit: scan = {scale:.2f} * estimate {offset:+.2f} m, "
          f"median error {np.median(error):.1%}")
    corrected = np.where(estimate > _MIN_VALID_DEPTH_M,
                         np.maximum(scale * estimate + offset, 0.1), 0.0)
    return _encode_depth_png(corrected.astype(np.float32))


def measure_furniture(
    mask_png_b64: str,
    depth_map_png_b64: str,
    depth_min_m: float,
    depth_max_m: float,
    intrinsics: list[float],
    extrinsics: list[float],
    floor_plan_points: list[dict[str, Any]],
    label: str = "",
    floor_y: float | None = None,
) -> dict[str, float] | None:
    """Returns {"width_m", "depth_m", "height_m"}, or None if there wasn't
    enough valid depth under this item to trust a result."""
    mask = decode_mask_png(mask_png_b64)
    depth = decode_depth_png(depth_map_png_b64, depth_min_m, depth_max_m)

    mh, mw = mask.shape
    dh, dw = depth.shape
    print(f"[sizing/lidar] label={label!r} mask={mw}x{mh} depth_map={dw}x{dh} "
          f"depth_range=[{depth_min_m:.2f},{depth_max_m:.2f}]m")
    if not mask.any():
        print("[sizing/lidar] -> None: mask is entirely empty (no True pixels)")
        return None

    mask_width_fraction = np.any(mask, axis=0).sum() / mw
    if mask_width_fraction > _MAX_MASK_WIDTH_FRACTION:
        print(f"[sizing/lidar] -> None: mask spans {mask_width_fraction:.0%} of image width "
              f"(limit {_MAX_MASK_WIDTH_FRACTION:.0%}) — likely over-segmented, skipping")
        return None

    # The intrinsics are in camera-image space. cx * 2 is the image width to
    # within a few pixels; cy sits further off centre, so the height comes from
    # the mask's aspect ratio instead.
    cam_w = intrinsics[2] * 2.0
    cam_h = cam_w * mh / mw

    valid = depth > _MIN_VALID_DEPTH_M
    points = _unproject_grid(depth, cam_w, cam_h, intrinsics, extrinsics)

    small = np.asarray(
        Image.fromarray(mask.astype(np.uint8) * 255).resize((dw, dh), Image.BOX)
    ) > 127
    # Depth pixels on the outline mix the item with whatever is behind it, so
    # drop them when enough of the item is left without.
    inner = small.copy()
    inner[1:] &= small[:-1]
    inner[:-1] &= small[1:]
    inner[:, 1:] &= small[:, :-1]
    inner[:, :-1] &= small[:, 1:]
    if np.count_nonzero(inner & valid) >= 50:
        small = inner

    item = points[small & valid]
    if len(item) < _MIN_VALID_SAMPLES:
        print(f"[sizing/lidar] -> None: only {len(item)} valid depth samples "
              f"inside the mask (need {_MIN_VALID_SAMPLES})")
        return None

    item = _largest_cluster(item)

    camera_y = float(camera_position(extrinsics)[1])
    if floor_y is None:
        floor_y = _floor_level(points[valid][:, 1], camera_y)
    bottom_y, top_y = np.percentile(item[:, 1], [1, 99])
    base_y = bottom_y if label.strip().lower() in _OFF_FLOOR_LABELS else floor_y
    height_m = float(top_y - base_y)

    right = np.array([extrinsics[0], extrinsics[2]], dtype=np.float64)
    width_m, depth_m_out, angle = _footprint(item[:, [0, 2]], right)

    # Sanity check: discard measurements that are physically implausible for
    # furniture.
    _MIN_HEIGHT = 0.15  # 15 cm — no piece of furniture is shorter than this
    _MIN_DIM = 0.05     # 5 cm for width/depth (narrow items like a shelf are OK)
    if height_m < _MIN_HEIGHT or width_m < _MIN_DIM or depth_m_out < _MIN_DIM:
        print(f"[sizing/lidar] -> None: degenerate result "
              f"W={width_m:.3f}m D={depth_m_out:.3f}m H={height_m:.3f}m "
              f"(H<{_MIN_HEIGHT}m or W/D<{_MIN_DIM}m — likely mis-segmented mask)")
        return None

    result = {
        "width_m": round(width_m, 3),
        "depth_m": round(depth_m_out, 3),
        "height_m": round(height_m, 3),
    }

    if _DEBUG:
        ts = _ts()
        dbg = {
            "path": "lidar",
            "label": label,
            "mask_shape": [mw, mh], "depth_shape": [dw, dh],
            "depth_range_m": [depth_min_m, depth_max_m],
            "cam_img": [cam_w, cam_h],
            "intrinsics_fxfycxcy": [intrinsics[0], intrinsics[4], intrinsics[2], intrinsics[5]],
            "extrinsics": [round(v, 6) for v in extrinsics],
            "point_count": len(item),
            "camera_y": round(camera_y, 4),
            "floor_y": round(floor_y, 4),
            "bottom_y": round(float(bottom_y), 4),
            "top_y": round(float(top_y), 4),
            "rotation_angle_deg": angle,
            "result": result,
        }
        safe = re.sub(r"[^\w]+", "_", label).strip("_") or "item"
        json_path = os.path.join(_dbg_dir(), f"{ts}_{safe}_lidar.json")
        with open(json_path, "w") as f:
            json.dump(dbg, f, indent=2)
        sample_pixels = [(int(c), int(r)) for r, c in np.argwhere(small & valid)[::40]]
        _save_depth_png(depth, f"{ts}_{safe}_lidar_depth")
        _save_mask_png(mask, f"{ts}_{safe}_lidar_mask")
        _save_composite(depth, mask, sample_pixels, f"{ts}_{safe}_lidar_composite")
        print(f"[debug] saved: {json_path}")

    print(f"[sizing/lidar] -> OK: {len(item)} samples, floor_y={floor_y:.2f} "
          f"W={width_m:.2f}m D={depth_m_out:.2f}m H={height_m:.2f}m")
    return result


# ── Monocular-depth path ──────────────────────────────────────────────────────

# Assumed horizontal field-of-view for an uploaded photo when no EXIF focal
# length is available — 68° is typical for a modern smartphone wide camera.
_DEFAULT_HFOV_DEG = 68.0


def _estimate_intrinsics(image_w: int, image_h: int) -> list[float]:
    """Return a synthetic 3×3 row-major intrinsics matrix from image dimensions
    and an assumed horizontal FOV. Good enough for furniture-size estimation
    from monocular depth; actual FOV error of ±10° produces ~15% size error.
    """
    hfov_rad = math.radians(_DEFAULT_HFOV_DEG)
    fx = (image_w / 2.0) / math.tan(hfov_rad / 2.0)
    fy = fx  # assume square pixels
    cx = image_w / 2.0
    cy = image_h / 2.0
    return [fx, 0.0, cx, 0.0, fy, cy, 0.0, 0.0, 1.0]


def measure_furniture_monocular(
    mask_png_b64: str,
    depth_map_png_b64: str,
    depth_min_m: float,
    depth_max_m: float,
    floor_plan_points: list[dict[str, Any]],
    room_height_m: float | None = None,
    label: str = "",
) -> dict[str, float] | None:
    """Estimate furniture dimensions from a monocular metric depth map.

    Compared with measure_furniture() (the LiDAR path), this uses:
      • Pinhole formula directly in camera space (no extrinsics needed — the
        camera orientation is unknown for an uploaded photo).
      • Width and height via angular size × depth — accurate to ~15% assuming
        a roughly frontal view of the furniture.
      • Furniture depth (near-to-far) from the depth variance inside the mask —
        less reliable; treated as a secondary dimension.

    ``room_height_m`` is used as a sanity-clamp: if the computed height exceeds
    the known ceiling height, it's clamped to that value.

    Returns None when fewer than _MIN_VALID_SAMPLES survive the depth filter,
    matching the behaviour of the LiDAR path.
    """
    mask = decode_mask_png(mask_png_b64)
    depth = decode_depth_png(depth_map_png_b64, depth_min_m, depth_max_m)

    mh, mw = mask.shape
    dh, dw = depth.shape
    valid_depth_px = int(np.count_nonzero(depth > _MIN_VALID_DEPTH_M))
    print(f"[sizing/mono] mask={mw}x{mh} depth_map={dw}x{dh} "
          f"depth_range=[{depth_min_m:.2f},{depth_max_m:.2f}]m "
          f"valid_depth_px={valid_depth_px}/{depth.size}")
    if mw == 0 or mh == 0 or dw == 0 or dh == 0:
        print("[sizing/mono] -> None: empty mask or depth map")
        return None

    intrinsics = _estimate_intrinsics(mw, mh)
    fx, fy, cx, cy = intrinsics[0], intrinsics[4], intrinsics[2], intrinsics[5]
    print(f"[sizing/mono] assumed_hfov={_DEFAULT_HFOV_DEG}° -> "
          f"intrinsics: fx={fx:.1f} fy={fy:.1f} cx={cx:.1f} cy={cy:.1f}")

    # Sample depth at mask pixels (scaled to depth map resolution)
    mask_rows, mask_cols = np.where(mask)
    if mask_rows.size == 0:
        print("[sizing/mono] -> None: mask is entirely empty (no True pixels)")
        return None

    print(f"[sizing/mono] mask_pixel_count={mask_rows.size} "
          f"col_span=[{int(mask_cols.min())},{int(mask_cols.max())}] "
          f"row_span=[{int(mask_rows.min())},{int(mask_rows.max())}]")

    step = max(1, mask_rows.size // 256)
    sampled_rows = mask_rows[::step]
    sampled_cols = mask_cols[::step]

    dv = np.clip((sampled_rows / mh * dh).astype(int), 0, dh - 1)
    du = np.clip((sampled_cols / mw * dw).astype(int), 0, dw - 1)
    depths = depth[dv, du]

    valid = depths > _MIN_VALID_DEPTH_M
    if valid.sum() < _MIN_VALID_SAMPLES:
        print(f"[sizing/mono] -> None: only {int(valid.sum())} valid depth samples "
              f"in the mask (need {_MIN_VALID_SAMPLES}), out of {depths.size} sampled pixels")
        return None

    valid_depths = depths[valid]
    valid_cols = sampled_cols[valid].astype(float)
    valid_rows = sampled_rows[valid].astype(float)

    # Median depth of the item — more robust than mean for partially-occluded masks
    median_depth = float(np.median(valid_depths))
    print(f"[sizing/mono] valid_samples={int(valid.sum())} "
          f"depth_in_mask: min={valid_depths.min():.3f}m max={valid_depths.max():.3f}m "
          f"mean={valid_depths.mean():.3f}m median={median_depth:.3f}m")

    # Width: angular span of the mask's column extent at median depth
    col_min = float(valid_cols.min())
    col_max = float(valid_cols.max())
    width_m = abs((col_max - col_min) / fx * median_depth)
    print(f"[sizing/mono] width: col_span=[{col_min:.0f},{col_max:.0f}] "
          f"pixel_width={col_max-col_min:.0f}px "
          f"= ({col_max-col_min:.1f} / {fx:.1f}) * {median_depth:.3f}m = {width_m:.3f}m")

    # Height: angular span of the mask's row extent at median depth
    row_min = float(valid_rows.min())
    row_max = float(valid_rows.max())
    height_m = abs((row_max - row_min) / fy * median_depth)
    height_clamped = room_height_m is not None and room_height_m > 0 and height_m > room_height_m
    if height_clamped:
        height_m = room_height_m
    print(f"[sizing/mono] height: row_span=[{row_min:.0f},{row_max:.0f}] "
          f"pixel_height={row_max-row_min:.0f}px "
          f"= ({row_max-row_min:.1f} / {fy:.1f}) * {median_depth:.3f}m = {height_m:.3f}m"
          f"{' (clamped to room_height)' if height_clamped else ''}")

    # Furniture depth (near-to-far): depth range inside the mask. This is noisy
    # for monocular depth, so we use the IQR (25th–75th percentile) to suppress
    # outliers, then multiply by a small scale factor to compensate for the
    # known tendency of monocular models to under-estimate thin extents.
    p25, p75 = float(np.percentile(valid_depths, 25)), float(np.percentile(valid_depths, 75))
    iqr = abs(p75 - p25)
    furniture_depth_m = max(iqr * 1.5, 0.01)
    print(f"[sizing/mono] furniture_depth: depth_IQR=[{p25:.3f}m,{p75:.3f}m] "
          f"iqr={iqr:.3f}m * 1.5 = {iqr*1.5:.3f}m -> depth={furniture_depth_m:.3f}m")

    if _DEBUG:
        ts = _ts()
        dbg = {
            "path": "monocular",
            "label": label,
            "mask_shape": [mw, mh], "depth_shape": [dw, dh],
            "depth_range_m": [depth_min_m, depth_max_m],
            "assumed_hfov_deg": _DEFAULT_HFOV_DEG,
            "intrinsics_fxfycxcy": [fx, fy, cx, cy],
            "mask_pixel_count": int(mask_rows.size),
            "valid_sample_count": int(valid.sum()),
            "depth_in_mask": {
                "min": round(float(valid_depths.min()), 4),
                "max": round(float(valid_depths.max()), 4),
                "mean": round(float(valid_depths.mean()), 4),
                "median": round(median_depth, 4),
                "p25": round(p25, 4), "p75": round(p75, 4),
            },
            "col_span": [round(col_min, 1), round(col_max, 1)],
            "row_span": [round(row_min, 1), round(row_max, 1)],
            "result": {"width_m": round(width_m, 3), "depth_m": round(furniture_depth_m, 3), "height_m": round(height_m, 3)},
        }
        safe = re.sub(r"[^\w]+", "_", label).strip("_") or "item"
        json_path = os.path.join(_dbg_dir(), f"{ts}_{safe}_mono.json")
        with open(json_path, "w") as f:
            json.dump(dbg, f, indent=2)
        depth_path = _save_depth_png(depth, f"{ts}_{safe}_mono_depth")
        mask_path = _save_mask_png(mask, f"{ts}_{safe}_mono_mask")
        # Sample pixels in depth-space for overlay
        dbg_px = list(zip(du[valid].tolist(), dv[valid].tolist()))
        composite_path = _save_composite(depth, mask, dbg_px[::max(1, len(dbg_px)//200)], f"{ts}_{safe}_mono_composite")
        print(f"[debug] saved: {json_path}")
        print(f"[debug] saved: {depth_path}")
        print(f"[debug] saved: {mask_path}")
        print(f"[debug] saved: {composite_path}")

    print(f"[sizing/mono] -> OK: {int(valid.sum())} samples, "
          f"W={width_m:.2f}m D={furniture_depth_m:.2f}m H={height_m:.2f}m")
    return {
        "width_m": round(width_m, 3),
        "depth_m": round(furniture_depth_m, 3),
        "height_m": round(height_m, 3),
    }
