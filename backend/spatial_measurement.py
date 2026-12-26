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

Approach, mirroring the iOS app's own depth-sampling math
(ARCameraView.swift's depthSamplePoint):
  1. Take the segmentation mask's bottom contour (assumes the item rests on
     the floor — wrong for wall-mounted items or furniture stacked on other
     furniture, e.g. a lamp on a table).
  2. Look up real depth at those pixels from the original scan's depth map
     (the floor itself didn't move, even though what's drawn on it is new).
  3. Unproject into 3-D world points via the pinhole camera model, then
     rotate into room-aligned axes using the floor-plan corner points.
  4. width/depth = footprint extents; height via similar triangles, using
     the mask's vertical pixel extent at a reliable reference column and
     that column's known camera distance.

Returns None (never a guessed number) whenever too few valid depth samples
survive — e.g. the original floor was occluded at that spot, or the scan
simply has no depth data there.

Known limitation to verify on a real device: this assumes the mask's pixel
grid, the depth map's pixel grid, and the intrinsics' image space all share
one consistent orientation (landscape, matching ARFrame.capturedImage and
ARDepthData.depthMap's native sensor orientation). If measured dimensions
come out swapped or nonsensical, check orientation handling in the capture
pipeline (ARCameraView.swift's handleCapturePhoto saves the JPEG without an
explicit UIImage orientation) before suspecting the math below.
"""

from __future__ import annotations

import base64
import json
import math
import os
import re
import time
from io import BytesIO
from typing import Any

import numpy as np
from PIL import Image, ImageDraw

# Minimum number of valid depth samples along the mask's bottom contour
# before a footprint is trusted enough to report a size.
_MIN_VALID_SAMPLES = 5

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
    """Pinhole unprojection — mirrors ARCameraView.swift's depthSamplePoint.

    `intrinsics`: row-major [fx,0,cx, 0,fy,cy, 0,0,1] (9 values).
    `extrinsics`: column-major 4x4 camera-to-world transform (16 values).
    """
    fx, cx = intrinsics[0], intrinsics[2]
    fy, cy = intrinsics[4], intrinsics[5]

    x_cam = (u - cx) / fx * depth_m
    y_cam = (v - cy) / fy * depth_m
    cam_point = np.array([x_cam, y_cam, -depth_m, 1.0])  # ARKit: camera looks down -Z

    m = np.array(extrinsics, dtype=np.float64).reshape(4, 4, order="F")
    world_point = m @ cam_point
    return world_point[:3]


def camera_position(extrinsics: list[float]) -> np.ndarray:
    """Camera world position = column 3 of the extrinsics matrix (indices 12-14)."""
    return np.array(extrinsics[12:15], dtype=np.float64)


def room_rotation_angle(floor_plan_points: list[dict[str, Any]]) -> float:
    """Angle (radians) to rotate world X/Z so the room's walls align to the
    axes, taken from the floor polygon's longest edge.

    Points are {"x":, "y":} where "y" holds world Z (matches the Flutter app's
    lidar_view.dart, which stores floor-plan points as Offset(x, z)).
    """
    if len(floor_plan_points) < 2:
        return 0.0
    pts = [(float(p["x"]), float(p["y"])) for p in floor_plan_points]
    best_len = -1.0
    best_angle = 0.0
    for i in range(len(pts)):
        x1, z1 = pts[i]
        x2, z2 = pts[(i + 1) % len(pts)]
        dx, dz = x2 - x1, z2 - z1
        length = math.hypot(dx, dz)
        if length > best_len:
            best_len = length
            best_angle = math.atan2(dz, dx)
    return -best_angle


def _rotate_xz(x: float, z: float, angle: float) -> tuple[float, float]:
    cos_a, sin_a = math.cos(angle), math.sin(angle)
    return x * cos_a - z * sin_a, x * sin_a + z * cos_a


def measure_furniture(
    mask_png_b64: str,
    depth_map_png_b64: str,
    depth_min_m: float,
    depth_max_m: float,
    intrinsics: list[float],
    extrinsics: list[float],
    floor_plan_points: list[dict[str, Any]],
    label: str = "",
) -> dict[str, float] | None:
    """Returns {"width_m", "depth_m", "height_m"}, or None if there wasn't
    enough valid depth under this item's footprint to trust a result."""
    mask = decode_mask_png(mask_png_b64)
    depth = decode_depth_png(depth_map_png_b64, depth_min_m, depth_max_m)

    mh, mw = mask.shape
    dh, dw = depth.shape
    valid_depth_px = int(np.count_nonzero(depth > _MIN_VALID_DEPTH_M))
    print(f"[sizing/lidar] label={label!r} mask={mw}x{mh} depth_map={dw}x{dh} "
          f"depth_range=[{depth_min_m:.2f},{depth_max_m:.2f}]m "
          f"valid_depth_px={valid_depth_px}/{depth.size}")
    if mw == 0 or mh == 0 or dw == 0 or dh == 0:
        print("[sizing/lidar] -> None: empty mask or depth map")
        return None

    cols_with_mask = np.where(np.any(mask, axis=0))[0]
    if cols_with_mask.size == 0:
        print("[sizing/lidar] -> None: mask is entirely empty (no True pixels)")
        return None

    # Reject masks that span too much of the image width — these almost always
    # capture multiple objects (e.g. desk + surrounding chairs + background)
    # rather than a single furniture item, making width wildly overestimated.
    # 70 % is generous; a desk filling a third of the frame at typical scan
    # distance spans ~25–35 % of a wide-angle image.
    _MAX_MASK_WIDTH_FRACTION = 0.70
    mask_width_fraction = cols_with_mask.size / mw
    if mask_width_fraction > _MAX_MASK_WIDTH_FRACTION:
        print(f"[sizing/lidar] -> None: mask spans {mask_width_fraction:.0%} of image width "
              f"(limit {_MAX_MASK_WIDTH_FRACTION:.0%}) — likely over-segmented, skipping")
        return None

    angle = room_rotation_angle(floor_plan_points)
    print(f"[sizing/lidar] floor_plan_pts={len(floor_plan_points)} "
          f"room_rotation_angle={math.degrees(angle):.2f}°")

    # The intrinsics (fx, fy, cx, cy) are in camera-image space; the depth
    # map is a lower-resolution thumbnail of the same frustum.  Mask pixels
    # must be mapped to camera-image coordinates before unprojection, not to
    # depth-buffer coordinates — using depth-buffer coordinates directly with
    # camera-image intrinsics produces a ~10–15× scale error and large angular
    # offsets.  We derive camera image dimensions from the principal point
    # (cx * 2 ≈ imageWidth; cy * 2 ≈ imageHeight), which is accurate to <1 px
    # for every ARKit sensor tested.
    cam_w = intrinsics[2] * 2.0  # cx * 2 ≈ imageWidth
    cam_h = intrinsics[5] * 2.0  # cy * 2 ≈ imageHeight
    fx, fy = intrinsics[0], intrinsics[4]
    cx, cy = intrinsics[2], intrinsics[5]
    print(f"[sizing/lidar] intrinsics: fx={fx:.1f} fy={fy:.1f} cx={cx:.1f} cy={cy:.1f} "
          f"-> cam_img={cam_w:.0f}x{cam_h:.0f}")
    print(f"[sizing/lidar] mask_cols_with_pixels={cols_with_mask.size} "
          f"mask_col_span=[{int(cols_with_mask.min())},{int(cols_with_mask.max())}]")

    footprint_xz: list[tuple[float, float]] = []
    sample_world: list[np.ndarray] = []
    sample_mask_col: list[int] = []
    sample_floor_z_depth: list[float] = []  # Z-axis depth (not Euclidean) for height
    _dbg_sample_pixels: list[tuple[int, int]] = []  # depth-space (du, dv) for image overlay
    _dbg_samples: list[dict] = []

    # Sample a bounded number of columns across the footprint — the depth
    # map's resolution is much lower than the mask's, so every column isn't
    # needed or meaningful.
    step = max(1, cols_with_mask.size // 64)
    skipped_no_depth = 0
    for col in cols_with_mask[::step]:
        rows_in_col = np.where(mask[:, col])[0]
        if rows_in_col.size == 0:
            continue
        bottom_row = int(rows_in_col.max())

        # Scale mask-space pixel → depth-buffer space for the depth lookup.
        du = min(max(int(col / mw * dw), 0), dw - 1)
        dv = min(max(int(bottom_row / mh * dh), 0), dh - 1)

        depth_m = float(depth[dv, du])
        if depth_m <= _MIN_VALID_DEPTH_M:
            skipped_no_depth += 1
            if _DEBUG:
                print(f"    [sample] mask_col={col} bottom_row={bottom_row} "
                      f"-> depth[{dv},{du}]={depth_m:.4f}m SKIP (no valid depth)")
            continue  # occluded or missing in the original scan

        # Scale mask-space pixel → camera-image space for correct unprojection.
        img_u = col / mw * cam_w
        img_v = bottom_row / mh * cam_h
        world = unproject_pixel(img_u, img_v, depth_m, intrinsics, extrinsics)
        rx, rz = _rotate_xz(float(world[0]), float(world[2]), angle)
        footprint_xz.append((rx, rz))
        sample_world.append(world)
        sample_mask_col.append(int(col))
        sample_floor_z_depth.append(depth_m)
        _dbg_sample_pixels.append((du, dv))

        if _DEBUG:
            _dbg_samples.append({
                "mask_col": int(col), "bottom_row": int(bottom_row),
                "depth_px": [int(du), int(dv)], "depth_m": round(depth_m, 4),
                "img_uv": [round(img_u, 1), round(img_v, 1)],
                "world_xyz": [round(float(world[0]), 4), round(float(world[1]), 4), round(float(world[2]), 4)],
                "rotated_xz": [round(rx, 4), round(rz, 4)],
            })
            print(f"    [sample] mask({col},{bottom_row}) -> depth({du},{dv})={depth_m:.3f}m "
                  f"img_uv=({img_u:.1f},{img_v:.1f}) world=({world[0]:.3f},{world[1]:.3f},{world[2]:.3f}) "
                  f"rotated=({rx:.3f},{rz:.3f})")

    print(f"[sizing/lidar] columns_sampled={len(cols_with_mask[::step])} "
          f"valid={len(footprint_xz)} skipped_no_depth={skipped_no_depth}")

    if len(footprint_xz) < _MIN_VALID_SAMPLES:
        print(f"[sizing/lidar] -> None: only {len(footprint_xz)} valid depth samples "
              f"under the footprint (need {_MIN_VALID_SAMPLES}), out of "
              f"{len(cols_with_mask[::step])} columns checked")
        return None

    # Remove depth outliers — background objects captured by an over-sized mask
    # (chairs behind a desk, wall, far furniture) produce footprint points metres
    # beyond the actual item, inflating W and D by 2–3×.  Keep only samples
    # whose floor depth is within 1.5 × IQR of the median depth.
    _med_d = float(np.median(sample_floor_z_depth))
    _q25 = float(np.percentile(sample_floor_z_depth, 25))
    _q75 = float(np.percentile(sample_floor_z_depth, 75))
    _iqr_d = _q75 - _q25
    _lo_d = _med_d - 1.5 * _iqr_d
    _hi_d = _med_d + 1.5 * _iqr_d
    _keep = [i for i, d in enumerate(sample_floor_z_depth) if _lo_d <= d <= _hi_d]
    if len(_keep) >= _MIN_VALID_SAMPLES:
        n_removed = len(footprint_xz) - len(_keep)
        if n_removed > 0:
            print(f"[sizing/lidar] depth_iqr_filter: kept {len(_keep)}/{len(footprint_xz)} samples "
                  f"(removed {n_removed} outliers outside depth [{_lo_d:.2f},{_hi_d:.2f}]m, "
                  f"median={_med_d:.2f}m IQR={_iqr_d:.3f}m)")
        footprint_xz = [footprint_xz[i] for i in _keep]
        sample_world = [sample_world[i] for i in _keep]
        sample_mask_col = [sample_mask_col[i] for i in _keep]
        sample_floor_z_depth = [sample_floor_z_depth[i] for i in _keep]
        _dbg_sample_pixels = [_dbg_sample_pixels[i] for i in _keep]
        if _DEBUG:
            _dbg_samples = [_dbg_samples[i] for i in _keep]
    else:
        print(f"[sizing/lidar] depth_iqr_filter: only {len(_keep)} samples would remain "
              f"— skipping filter to preserve {len(footprint_xz)} original samples")

    # Project footprint onto camera-relative axes so that:
    #   width  = horizontal span across the image (perpendicular to camera forward)
    #   depth  = span into the scene (along camera forward)
    # This fixes the W/D swap that occurs when the room rotation aligns the
    # floor-plan's longest wall to the X axis regardless of where the camera
    # is pointing — if the camera faces along the room's long axis, raw X-span
    # ends up measuring the room depth instead of the furniture width.
    m_ext = np.array(extrinsics, dtype=np.float64).reshape(4, 4, order="F")
    # ARKit: camera looks toward -Z in camera space → forward in world = -m[:3,2]
    cam_fwd_rx, cam_fwd_rz = _rotate_xz(
        float(-m_ext[0, 2]), float(-m_ext[2, 2]), angle
    )
    fwd_norm = math.hypot(cam_fwd_rx, cam_fwd_rz)
    if fwd_norm > 1e-6:
        cam_fwd_rx /= fwd_norm
        cam_fwd_rz /= fwd_norm
    else:
        cam_fwd_rx, cam_fwd_rz = 0.0, 1.0  # camera looking straight up/down

    # Width axis = 90° CCW from forward (points left in image)
    cam_right_rx, cam_right_rz = -cam_fwd_rz, cam_fwd_rx

    width_projs = [x * cam_right_rx + z * cam_right_rz for x, z in footprint_xz]
    depth_projs = [x * cam_fwd_rx   + z * cam_fwd_rz   for x, z in footprint_xz]

    width_m = abs(max(width_projs) - min(width_projs))
    depth_m_out = abs(max(depth_projs) - min(depth_projs))
    print(f"[sizing/lidar] cam_fwd_room=({cam_fwd_rx:.3f},{cam_fwd_rz:.3f}) "
          f"width_proj=[{min(width_projs):.3f},{max(width_projs):.3f}] -> width={width_m:.3f}m  "
          f"depth_proj=[{min(depth_projs):.3f},{max(depth_projs):.3f}] -> depth={depth_m_out:.3f}m")

    # Height: pick reference columns whose floor depth is closest to the median
    # floor depth across the whole footprint.  Using near-edge columns (minimum
    # Euclidean distance from camera) systematically underestimates height for
    # deep furniture like a conference table — the front edge may be only 0.5 m
    # away while the true representative depth is 2–3 m, compressing the height
    # estimate by the same ratio.  Median depth is a more stable representative.
    cam_pos = camera_position(extrinsics)
    print(f"[sizing/lidar] camera_world_pos=({cam_pos[0]:.3f},{cam_pos[1]:.3f},{cam_pos[2]:.3f})")
    median_floor_depth = float(np.median(sample_floor_z_depth))
    depth_diffs = [abs(d - median_floor_depth) for d in sample_floor_z_depth]
    n_ref = min(3, len(depth_diffs))
    ref_indices = sorted(range(len(depth_diffs)), key=lambda i: depth_diffs[i])[:n_ref]
    print(f"[sizing/lidar] height ref: median_floor_depth={median_floor_depth:.3f}m "
          f"ref_cols={[sample_mask_col[i] for i in ref_indices]}")

    heights: list[float] = []
    for ref_idx in ref_indices:
        ref_col = sample_mask_col[ref_idx]
        # Use the Z-axis depth from the depth map — NOT the Euclidean distance.
        # unproject_pixel expects depth along the camera's -Z axis; Euclidean
        # distance differs by up to 10-15% for off-centre pixels and would
        # stretch height estimates by that margin.
        ref_floor_depth = sample_floor_z_depth[ref_idx]

        rows_in_ref_col = np.where(mask[:, ref_col])[0]
        ref_u_cam = ref_col / mw * cam_w
        ref_v_bot_cam = float(rows_in_ref_col.max()) / mh * cam_h
        ref_v_top_cam = float(rows_in_ref_col.min()) / mh * cam_h

        # Bottom point: floor surface at the base of the furniture.
        P_bot_3d = unproject_pixel(ref_u_cam, ref_v_bot_cam, ref_floor_depth,
                                   intrinsics, extrinsics)

        # Top point: try to use the actual surface depth from the LiDAR depth
        # map at the top of the mask.  LiDAR scans the furniture surface, so
        # the top pixel should have a valid, shallower depth than the floor.
        # Fall back to the floor depth if the top pixel has no valid reading
        # (e.g. the furniture top is out of the LiDAR range or unlit).
        top_du = min(max(int(ref_col / mw * dw), 0), dw - 1)
        top_dv = min(max(int(rows_in_ref_col.min() / mh * dh), 0), dh - 1)
        top_depth_m = float(depth[top_dv, top_du])
        use_top_depth = top_depth_m > _MIN_VALID_DEPTH_M and top_depth_m < ref_floor_depth

        if use_top_depth:
            P_top_3d = unproject_pixel(
                ref_u_cam, ref_v_top_cam, top_depth_m, intrinsics, extrinsics,
            )
            h = abs(float(P_top_3d[1]) - float(P_bot_3d[1]))
            h_method = "lidar_top"
        else:
            # LiDAR couldn't read the furniture's top surface.  Instead, use the
            # known camera height to constrain the top pixel's 3-D position:
            #
            #   The top of a rectangular piece of furniture sits directly above
            #   its base (same X,Z as P_bot).  Cast the ray from the camera
            #   through the top pixel and find the t where it passes through
            #   X = P_bot.x and Z = P_bot.z — that gives the furniture height.
            #
            #   P_top = cam_pos + t × d_world
            #   constraint: P_top.x ≈ P_bot.x  and  P_top.z ≈ P_bot.z
            d_cam = np.array([
                (ref_u_cam - cx) / fx,
                (ref_v_top_cam - cy) / fy,
                -1.0,
            ])
            m_ext = np.array(extrinsics, dtype=np.float64).reshape(4, 4, order="F")
            d_world = m_ext[:3, :3] @ d_cam  # rotation only

            # Solve for t using the more numerically stable component (X or Z)
            dx = float(P_bot_3d[0]) - cam_pos[0]
            dz = float(P_bot_3d[2]) - cam_pos[2]
            t_cand: float | None = None
            if abs(d_world[0]) > abs(d_world[2]) and abs(d_world[0]) > 1e-6:
                t_cand = dx / d_world[0]
            elif abs(d_world[2]) > 1e-6:
                t_cand = dz / d_world[2]

            if t_cand is not None and t_cand > 0.1:
                h_cam = cam_pos[1] + t_cand * d_world[1] - float(P_bot_3d[1])
                if 0.01 < h_cam < 6.0:
                    h = h_cam
                    h_method = "cam_height"
                else:
                    # Geometric result is physically impossible — fall back to
                    # the floor-depth projection (original method)
                    P_top_3d = unproject_pixel(
                        ref_u_cam, ref_v_top_cam, ref_floor_depth, intrinsics, extrinsics,
                    )
                    h = abs(float(P_top_3d[1]) - float(P_bot_3d[1]))
                    h_method = "floor_depth_fallback"
            else:
                P_top_3d = unproject_pixel(
                    ref_u_cam, ref_v_top_cam, ref_floor_depth, intrinsics, extrinsics,
                )
                h = abs(float(P_top_3d[1]) - float(P_bot_3d[1]))
                h_method = "floor_depth_fallback"

        print(f"  [height ref_idx={ref_idx}] mask_col={ref_col} "
              f"floor_depth={ref_floor_depth:.3f}m "
              f"top_depth={top_depth_m:.3f}m use_top_depth={use_top_depth} h_method={h_method} "
              f"bot_px=({ref_u_cam:.1f},{ref_v_bot_cam:.1f}) "
              f"top_px=({ref_u_cam:.1f},{ref_v_top_cam:.1f}) "
              f"P_bot_y={P_bot_3d[1]:.4f}m "
              f"h={h:.4f}m {'ACCEPTED' if h > 0.01 else 'DISCARDED (degenerate)'}")

        if h > 0.01:  # discard degenerate estimates
            heights.append(h)

    if not heights:
        print("[sizing/lidar] -> None: all height estimates were degenerate (h <= 0.01)")
        return None
    height_m = float(np.median(heights))

    # Sanity check: discard measurements that are physically implausible for
    # furniture. Near-zero values indicate the mask captured a flat surface
    # (table edge, floor strip) rather than a 3-D object.
    _MIN_HEIGHT = 0.15  # 15 cm — no piece of furniture is shorter than this
    _MIN_DIM = 0.05     # 5 cm for width/depth (narrow items like a shelf are OK)
    if height_m < _MIN_HEIGHT or width_m < _MIN_DIM or depth_m_out < _MIN_DIM:
        print(f"[sizing/lidar] -> None: degenerate result "
              f"W={width_m:.3f}m D={depth_m_out:.3f}m H={height_m:.3f}m "
              f"(H<{_MIN_HEIGHT}m or W/D<{_MIN_DIM}m — likely mis-segmented mask)")
        return None

    if _DEBUG:
        ts = _ts()
        dbg = {
            "path": "lidar",
            "label": label,
            "mask_shape": [mw, mh], "depth_shape": [dw, dh],
            "depth_range_m": [depth_min_m, depth_max_m],
            "cam_img": [cam_w, cam_h],
            "intrinsics_fxfycxcy": [fx, fy, cx, cy],
            "extrinsics": [round(v, 6) for v in extrinsics],
            "cam_pos": [round(float(v), 4) for v in cam_pos],
            "rotation_angle_deg": round(math.degrees(angle), 3),
            "samples": _dbg_samples,
            "footprint_width_span": [round(min(width_projs), 4), round(max(width_projs), 4)],
            "footprint_depth_span": [round(min(depth_projs), 4), round(max(depth_projs), 4)],
            "result": {"width_m": round(width_m, 3), "depth_m": round(depth_m_out, 3), "height_m": round(height_m, 3)},
        }
        safe = re.sub(r"[^\w]+", "_", label).strip("_") or "item"
        json_path = os.path.join(_dbg_dir(), f"{ts}_{safe}_lidar.json")
        with open(json_path, "w") as f:
            json.dump(dbg, f, indent=2)
        depth_path = _save_depth_png(depth, f"{ts}_{safe}_lidar_depth")
        mask_path = _save_mask_png(mask, f"{ts}_{safe}_lidar_mask")
        composite_path = _save_composite(depth, mask, _dbg_sample_pixels, f"{ts}_{safe}_lidar_composite")
        print(f"[debug] saved: {json_path}")
        print(f"[debug] saved: {depth_path}")
        print(f"[debug] saved: {mask_path}")
        print(f"[debug] saved: {composite_path}")

    print(f"[sizing/lidar] -> OK: {len(footprint_xz)} samples, "
          f"W={width_m:.2f}m D={depth_m_out:.2f}m H={height_m:.2f}m")
    return {
        "width_m": round(width_m, 3),
        "depth_m": round(depth_m_out, 3),
        "height_m": round(height_m, 3),
    }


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
