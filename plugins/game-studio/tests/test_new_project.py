#!/usr/bin/env python3
"""new_project.py: scaffolding refuses bad input without writing anything."""
import os
import pathlib
import tempfile
import unittest

from _support import ok, run


class NewProjectTest(unittest.TestCase):
    def test_bad_platform_writes_nothing(self):
        with tempfile.TemporaryDirectory() as tmp:
            env = dict(os.environ, GAME_STUDIO_HOME=str(pathlib.Path(tmp) / "home"))
            target = pathlib.Path(tmp) / "demo"
            res = run("new_project.py", str(target), "--name", "Demo", "--platforms", "steam-win,xbox", env=env)
            self.assertNotEqual(res.returncode, 0)
            self.assertIn("xbox", res.stderr)
            self.assertEqual(list(target.rglob("*")) if target.exists() else [], [])

    def test_a_name_without_latin_letters_needs_a_slug(self):
        with tempfile.TemporaryDirectory() as tmp:
            env = dict(os.environ, GAME_STUDIO_HOME=str(pathlib.Path(tmp) / "home"))
            target = pathlib.Path(tmp) / "demo"
            res = run("new_project.py", str(target), "--name", "星の旅", "--engine", "swift", env=env)
            self.assertIn("add --slug", res.stderr)
            self.assertFalse(target.exists())
            ok(self, "new_project.py", str(target), "--name", "星の旅", "--slug", "star-trip", "--engine", "swift", env=env)
            self.assertIn("PRODUCT_BUNDLE_IDENTIFIER = com.example.startrip\n", (target / "Config" / "App.xcconfig").read_text())


if __name__ == "__main__":
    unittest.main()
