import runpy
import unittest
from pathlib import Path

check = runpy.run_path(str(Path(__file__).with_name("check-version.py")))["check"]


class StableReleases(unittest.TestCase):
    def test_first_version(self):
        check("0.1.0", [[]])

    def test_numeric_order_and_pagination(self):
        pages = [[], [dict(tag_name="v0.9.9", draft=False, prerelease=False)]]
        check("0.10.0", pages)
        for version in ["0.9.9", "0.9.8", "0.1.0"]:
            with self.assertRaises(ValueError):
                check(version, pages)

    def test_stable_only(self):
        for version in ["", "v1.0.0", "0.1", "2.1.0-beta", "2.1.0\n", "01.0.0"]:
            with self.assertRaises(ValueError):
                check(version, [[]])

    def test_draft_collision(self):
        pages = [[dict(tag_name="v0.2.0", draft=True, prerelease=False)]]
        with self.assertRaises(ValueError):
            check("0.2.0", pages)


if __name__ == "__main__":
    unittest.main()
