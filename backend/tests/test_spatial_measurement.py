import base64
import math
import unittest
from io import BytesIO

import numpy as np
from PIL import Image

import spatial_measurement as sm

# A level camera 1.4 m above the floor, looking along -Z.
CAMERA_Y = 0.4
FLOOR_Y = -1.0
WIDTH, HEIGHT = 1920, 1440
INTRINSICS = [1450.0, 0.0, 960.0, 0.0, 1450.0, 720.0, 0.0, 0.0, 1.0]
EXTRINSICS = [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, CAMERA_Y, 0, 1]


def _png(array):
    buf = BytesIO()
    Image.fromarray(array).save(buf, format="PNG")
    return base64.b64encode(buf.getvalue()).decode()


def _render(size, centre, yaw_deg):
    """Ray-cast a box of (width, height, depth) over a floor and a back wall.
    Returns (z-depth map, mask of the box) at full image resolution."""
    rows, cols = np.mgrid[0:HEIGHT, 0:WIDTH]
    ray = np.stack([(cols + 0.5 - 960) / 1450, (720 - rows - 0.5) / 1450,
                    -np.ones((HEIGHT, WIDTH))], axis=-1)
    origin = np.array([0.0, CAMERA_Y, 0.0])

    depth = np.full((HEIGHT, WIDTH), 6.0)
    down = ray[..., 1] < 0
    depth[down] = np.minimum(6.0, (FLOOR_Y - CAMERA_Y) / ray[..., 1][down])

    a = math.radians(yaw_deg)
    to_box = np.array([[math.cos(a), 0, -math.sin(a)], [0, 1, 0],
                       [math.sin(a), 0, math.cos(a)]])
    o = to_box @ (origin - centre)
    d = ray @ to_box.T
    half = np.array(size) / 2
    t1, t2 = (-half - o) / d, (half - o) / d
    near = np.minimum(t1, t2).max(axis=-1)
    far = np.maximum(t1, t2).min(axis=-1)
    mask = (near <= far) & (near > 0) & (near < depth)
    depth[mask] = near[mask]
    return depth, mask


def _measure(size, centre, yaw_deg, label):
    depth, mask = _render(size, np.array(centre), yaw_deg)
    # Downsample to the LiDAR depth map's 256x192.
    rows = ((np.arange(192) + 0.5) * HEIGHT / 192).astype(int)
    cols = ((np.arange(256) + 0.5) * WIDTH / 256).astype(int)
    small = depth[np.ix_(rows, cols)]
    lo, hi = small.min(), small.max()
    encoded = np.clip((1 - (small - lo) / (hi - lo)) * 255, 1, 255).astype(np.uint8)
    return sm.measure_furniture(
        _png(mask.astype(np.uint8) * 255), _png(encoded), float(lo), float(hi),
        INTRINSICS, EXTRINSICS, [], label=label,
    )


class MeasureFurnitureTest(unittest.TestCase):
    def test_table_turned_away_from_the_camera(self):
        size = (1.6, 0.75, 0.8)
        result = _measure(size, [0.0, FLOOR_Y + 0.375, -3.0], 30, "desk")
        self.assertAlmostEqual(result["width_m"], 1.6, delta=0.12)
        self.assertAlmostEqual(result["height_m"], 0.75, delta=0.05)
        self.assertAlmostEqual(result["depth_m"], 0.8, delta=0.12)

    def test_hanging_item_is_measured_from_its_own_bottom(self):
        result = _measure((1.0, 0.4, 0.3), [0.0, -0.1, -2.5], 0, "decoration")
        self.assertAlmostEqual(result["width_m"], 1.0, delta=0.08)
        self.assertAlmostEqual(result["height_m"], 0.4, delta=0.05)

    def test_estimated_depth_is_corrected_against_the_scan(self):
        rows, cols = np.mgrid[0:192, 0:256]
        scan = (2.0 + rows / 192 + cols / 256).astype(np.float32)
        estimate = (scan - 0.4) / 0.8  # wrong scale and offset
        estimate[60:140, 80:180] = 1.0  # new furniture, absent from the scan
        mask = np.zeros((192, 256), dtype=np.uint8)
        mask[60:140, 80:180] = 255

        png, lo, hi = sm.calibrate_to_scan(
            *sm._encode_depth_png(estimate.astype(np.float32)),
            *sm._encode_depth_png(scan), [_png(mask)],
        )
        corrected = sm.decode_depth_png(png, lo, hi)

        self.assertAlmostEqual(float(corrected[20, 20]), float(scan[20, 20]), delta=0.05)
        self.assertAlmostEqual(float(corrected[100, 130]), 0.8 * 1.0 + 0.4, delta=0.05)


if __name__ == "__main__":
    unittest.main()
