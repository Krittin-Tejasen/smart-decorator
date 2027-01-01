import base64
import io
import math
import unittest

import numpy as np
from PIL import Image

import spatial_measurement as sm

W, H = 640, 480
BOX_LOW, BOX_HIGH = np.array([-0.5, 0.0, -2.9]), np.array([0.5, 0.75, -2.3])  # 100 x 60 x 75 cm


def render(pitch_deg: float = 20.0, camera_height: float = 1.35, focal_rel: float = sm._DEFAULT_FOCAL):
    """Model-like depth (metres, over-read as the real model does) and the box's
    mask, for a camera looking down at a box on the floor."""
    focal = focal_rel * W
    u, v = np.meshgrid(np.arange(W) + 0.5, np.arange(H) + 0.5)
    rays = np.stack([(u - W / 2) / focal, (H / 2 - v) / focal, -np.ones_like(u)], axis=-1)
    p = math.radians(pitch_deg)
    rays = rays @ np.array([[1, 0, 0], [0, math.cos(p), -math.sin(p)], [0, math.sin(p), math.cos(p)]])
    rays = np.where(np.abs(rays) < 1e-9, 1e-9, rays)
    origin = np.array([0.0, camera_height, 0.0])

    depth = np.full((H, W), 4.0)  # far wall
    down = rays[..., 1] < 0
    depth[down] = np.minimum(depth[down], -camera_height / rays[..., 1][down])
    t1, t2 = (BOX_LOW - origin) / rays, (BOX_HIGH - origin) / rays
    near = np.minimum(t1, t2).max(axis=-1)
    hit = (near <= np.maximum(t1, t2).min(axis=-1)) & (near > 0) & (near < depth)
    depth[hit] = near[hit]

    buffer = io.BytesIO()
    Image.fromarray(hit.astype(np.uint8) * 255).save(buffer, format="PNG")
    return depth * sm._MODEL_FOCAL / focal_rel, base64.b64encode(buffer.getvalue()).decode()


class MonocularSizingTest(unittest.TestCase):
    def test_measures_a_box_seen_from_a_tilted_camera(self):
        depth, mask = render()
        size = sm.measure_furniture_monocular(mask, sm.monocular_scene(depth))
        self.assertAlmostEqual(size["height_m"], 0.75, delta=0.04)
        self.assertAlmostEqual(size["width_m"], 1.0, delta=0.08)
        self.assertAlmostEqual(size["depth_m"], 0.6, delta=0.08)

    def test_follows_the_lens_recorded_in_the_photo(self):
        photo = Image.new("RGB", (W, H))
        exif = photo.getexif()
        exif.get_ifd(0x8769)[0xA405] = 52  # 2x the main camera
        buffer = io.BytesIO()
        photo.save(buffer, format="JPEG", exif=exif)
        focal = sm.focal_from_exif(buffer.getvalue())
        self.assertAlmostEqual(focal, 1.502, delta=0.01)

        depth, mask = render(pitch_deg=35.0, camera_height=2.0, focal_rel=focal)
        size = sm.measure_furniture_monocular(mask, sm.monocular_scene(depth, focal))
        self.assertAlmostEqual(size["height_m"], 0.75, delta=0.05)
        self.assertAlmostEqual(size["width_m"], 1.0, delta=0.1)

    def test_no_size_when_the_photo_shows_no_floor(self):
        _, mask = render()
        wall = np.full((H, W), 2.0)
        self.assertIsNone(sm.measure_furniture_monocular(mask, sm.monocular_scene(wall)))


if __name__ == "__main__":
    unittest.main()
