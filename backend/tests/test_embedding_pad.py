import unittest

from PIL import Image

from app.services.embedding import pad_to_square


class PadToSquare(unittest.TestCase):
    def test_wide_image_is_centred_on_white_without_stretching(self):
        wide = Image.new("RGB", (100, 40), (10, 20, 30))
        out = pad_to_square(wide)
        self.assertEqual(out.size, (100, 100))
        self.assertEqual(out.getpixel((50, 50)), (10, 20, 30))  # picture kept at its size
        self.assertEqual(out.getpixel((50, 5)), (255, 255, 255))  # white above
        self.assertEqual(out.getpixel((50, 95)), (255, 255, 255))  # white below

    def test_transparent_cutout_becomes_white_square(self):
        out = pad_to_square(Image.new("RGBA", (30, 60), (0, 0, 0, 0)))
        self.assertEqual(out.size, (60, 60))
        self.assertEqual(out.getpixel((30, 30)), (255, 255, 255))
        self.assertEqual(out.mode, "RGB")


if __name__ == "__main__":
    unittest.main()
