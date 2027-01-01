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
import io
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
# LiDAR blurs an item's outline into what is behind it. Pixels where depth
# changes faster than this (relative to depth, per pixel of a 640-wide map) are
# dropped. Chosen on scans of one room.
_LIDAR_MAX_DEPTH_GRADIENT = 0.04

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
    gy, gx = np.gradient(depth)
    gradient = np.hypot(gx, gy) * (dw / 640) / np.maximum(depth, _MIN_VALID_DEPTH_M)
    smooth = small & valid & (gradient < _LIDAR_MAX_DEPTH_GRADIENT)
    if np.count_nonzero(smooth) >= 50:
        small = smooth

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

# Focal lengths here are in units of the photo's long side. The default is a
# 26 mm-equivalent lens (iPhone main camera), used when the photo says nothing.
_DEFAULT_FOCAL = 0.751
# The metric indoor model hardly notices the lens: it reads depth as if every
# photo were taken with this focal length, so its depths are rescaled by
# (photo's focal / this). Fitted against LiDAR on scans 5, 6, 8 and 9, and
# checked on centre crops of them standing in for longer lenses.
_MODEL_FOCAL = 0.927


def focal_from_exif(image_bytes: bytes) -> float | None:
    """The photo's focal length from its 35 mm-equivalent EXIF tag (which
    includes digital zoom), or None when the tag is missing."""
    try:
        with Image.open(io.BytesIO(image_bytes)) as image:
            equivalent = float(image.getexif().get_ifd(0x8769).get(0xA405) or 0)
            width, height = image.size
    except Exception:
        return None
    if equivalent <= 0:
        return None
    # 35 mm equivalence is by diagonal: 43.27 mm on a full-frame sensor.
    return equivalent / 43.27 * math.hypot(width, height) / max(width, height)


_MONO_GRID = 640  # long side of the point grid
# Depth changes faster than this (per pixel, relative to depth) on the smeared
# rim between an item and what is behind it.
_MONO_MAX_DEPTH_GRADIENT = 0.02
_MONO_FLOOR_MAX_TILT_DEG = 55.0


def _fit_floor(points: np.ndarray) -> tuple[np.ndarray, float] | None:
    """(unit up vector, offset) of the floor in camera coordinates (x right,
    y up, z back): the large level-ish plane with little beneath it. None when
    the photo shows no usable floor."""
    sample = points[points.shape[0] // 3 :: 4, ::4].reshape(-1, 3)
    rng = np.random.default_rng(0)  # same photo, same answer
    min_up = math.cos(math.radians(_MONO_FLOOR_MAX_TILT_DEG))
    best_score, best_inliers = 0, None
    for _ in range(400):
        a, b, c = sample[rng.choice(len(sample), 3, replace=False)]
        normal = np.cross(b - a, c - a)
        length = np.linalg.norm(normal)
        if length < 1e-9:
            continue
        normal /= length if normal[1] >= 0 else -length
        offset = normal @ a
        if normal[1] < min_up or offset > -0.5:  # floor is well below the camera
            continue
        distance = sample @ normal - offset
        inliers = np.abs(distance) < 0.04
        score = int(inliers.sum()) - 2 * int((distance < -0.08).sum())
        if score > best_score:
            best_score, best_inliers = score, inliers
    if best_inliers is None or best_inliers.sum() < 0.03 * len(sample):
        return None
    floor = sample[best_inliers]
    centre = floor.mean(axis=0)
    up = np.linalg.svd(floor - centre, full_matrices=False)[2][2]
    if up[1] < 0:
        up = -up
    return up, float(up @ centre)


def monocular_scene(depth_m: np.ndarray, focal: float | None = None) -> tuple[np.ndarray, float, np.ndarray] | None:
    """Turns a model depth map (metres) into (points, floor height, relative
    depth gradient), with +y up. Computed once per photo."""
    k = _MONO_GRID / max(depth_m.shape)
    size = (round(depth_m.shape[1] * k), round(depth_m.shape[0] * k))
    depth = np.asarray(Image.fromarray(depth_m.astype(np.float32)).resize(size, Image.BILINEAR))
    focal = focal or _DEFAULT_FOCAL
    depth = depth * (focal / _MODEL_FOCAL)
    h, w = depth.shape
    focal_px = focal * max(w, h)  # long side, so portrait photos work too
    u, v = np.meshgrid(np.arange(w) + 0.5, np.arange(h) + 0.5)
    points = np.stack([(u - w / 2) / focal_px * depth, (h / 2 - v) / focal_px * depth, -depth], axis=-1)
    floor = _fit_floor(points)
    if floor is None:
        return None
    up, floor_y = floor
    right = np.array([1.0, 0.0, 0.0]) - up[0] * up
    right /= np.linalg.norm(right)
    level = points @ np.stack([right, up, np.cross(right, up)]).T
    gy, gx = np.gradient(depth)
    return level, floor_y, np.hypot(gx, gy) / np.maximum(depth, _MIN_VALID_DEPTH_M)


def measure_furniture_monocular(
    mask_png_b64: str,
    scene: tuple[np.ndarray, float, np.ndarray] | None,
    room_height_m: float | None = None,
    label: str = "",
) -> dict[str, float] | None:
    """Furniture size from one photo, no scan pose or LiDAR. Same geometry as
    measure_furniture(), with camera tilt and floor read from the model depth
    (see monocular_scene) and the focal length from its EXIF."""
    if scene is None:
        print("[sizing/mono] -> None: no floor visible in the photo")
        return None
    points, floor_y, gradient = scene
    h, w = gradient.shape
    mask = decode_mask_png(mask_png_b64)
    if not mask.any():
        return None
    if np.any(mask, axis=0).sum() / mask.shape[1] > _MAX_MASK_WIDTH_FRACTION:
        return None
    small = np.asarray(
        Image.fromarray(mask.astype(np.uint8) * 255).resize((w, h), Image.BOX)
    ) > 127
    inner = small.copy()
    inner[1:] &= small[:-1]
    inner[:-1] &= small[1:]
    inner[:, 1:] &= small[:, :-1]
    inner[:, :-1] &= small[:, 1:]
    if np.count_nonzero(inner) >= 50:
        small = inner
    smooth = small & (gradient < _MONO_MAX_DEPTH_GRADIENT)
    if np.count_nonzero(smooth) >= 50:
        small = smooth
    item = points[small]
    if len(item) < _MIN_VALID_SAMPLES:
        return None
    item = _largest_cluster(item)

    bottom_y, top_y = np.percentile(item[:, 1], [1, 99])
    base_y = bottom_y if label.strip().lower() in _OFF_FLOOR_LABELS else floor_y
    height_m = float(top_y - base_y)
    if room_height_m:
        height_m = min(height_m, room_height_m)
    width_m, depth_m_out, _ = _footprint(item[:, [0, 2]], np.array([1.0, 0.0]))
    if height_m < 0.15 or width_m < 0.05 or depth_m_out < 0.05:
        return None
    print(f"[sizing/mono] {label}: W={width_m:.2f}m D={depth_m_out:.2f}m H={height_m:.2f}m")
    return {
        "width_m": round(width_m, 3),
        "depth_m": round(depth_m_out, 3),
        "height_m": round(height_m, 3),
    }
