import unittest

import product_matching as pm

SIZE = (100.0, 50.0, 80.0)


def candidate(unique_id, width, depth, height, score=0.8):
    row = {"unique_id": unique_id, "width_cm": width, "depth_cm": depth, "height_cm": height}
    return pm.Candidate(row=row, score=score, size_cm=SIZE)


class SizeFilterTest(unittest.TestCase):
    def test_floor_sides_may_be_swapped(self):
        self.assertTrue(candidate("a", 50, 100, 80).fits_size)

    def test_every_listed_size_must_be_within_15_percent(self):
        self.assertTrue(candidate("a", 114, 43, 91).fits_size)
        self.assertFalse(candidate("b", 116, 50, 80).fits_size)
        self.assertFalse(candidate("c", 100, 50, 95).fits_size)

    def test_a_missing_depth_is_skipped_but_one_size_alone_is_not_enough(self):
        self.assertTrue(candidate("a", 100, None, 80).fits_size)
        self.assertFalse(candidate("b", 100, None, None).fits_size)

    def test_only_fitting_products_are_kept(self):
        kept = pm.apply_size_filter([candidate("big", 200, 50, 80, 0.9), candidate("ok", 100, 50, 80)])
        self.assertEqual([c.row["unique_id"] for c in kept], ["ok"])

    def test_closest_sizes_come_first_when_nothing_fits(self):
        kept = pm.apply_size_filter([
            candidate("far", 300, 50, 80, 0.9),
            candidate("unknown", None, None, None, 0.95),
            candidate("near", 130, 50, 80),
        ])
        self.assertEqual([c.row["unique_id"] for c in kept], ["near", "far", "unknown"])


if __name__ == "__main__":
    unittest.main()
