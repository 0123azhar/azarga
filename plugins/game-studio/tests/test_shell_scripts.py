#!/usr/bin/env python3
"""Shell scripts, run the way `gs run` starts them, from a toolkit in a folder with spaces (as in "Game Studio.app")."""
import os
import pathlib
import shutil
import subprocess
import sys
import tempfile
import unittest

from _support import SCRIPTS


class ShellScriptsTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        tmp = pathlib.Path(self.tmp.name)
        self.gstate = tmp / "Game Studio.app" / "toolkit" / "scripts" / "gstate.py"
        shutil.copytree(SCRIPTS, self.gstate.parent, ignore=shutil.ignore_patterns("__pycache__"))
        self.root = tmp / "my game"
        self.env = dict(os.environ, GAME_STUDIO_HOME=str(tmp / "home"))
        self.gs("init", "--name", "G", "--platforms", "steam-linux", "--bundle", "com.example.g", str(self.root), cwd=tmp)

    def gs(self, *args, cwd=None):
        return subprocess.run([sys.executable, str(self.gstate), *args], stdin=subprocess.DEVNULL, capture_output=True, text=True, cwd=cwd or self.root, env=self.env)

    def test_a_script_reads_the_project_state(self):
        res = self.gs("run", "preflight")
        self.assertEqual(res.stderr, "")
        self.assertIn("MISSING: Steam app id", res.stdout)  # not set
        self.assertNotIn("bundle_id", res.stdout)  # set
        self.assertTrue(res.stdout.rstrip().endswith("missing for: steam-linux"), res.stdout)

    @unittest.skipUnless(sys.platform == "darwin", "needs sips")
    def test_no_icons_from_a_file_that_is_no_image(self):
        (self.root / "notes.png").write_text("not a picture")
        for name in ("missing.png", "notes.png"):
            res = self.gs("run", "make_icons", name)
            self.assertEqual((res.returncode, res.stdout), (1, f"ICONS FAIL (not an image: {name})\n"), res.stderr)
        self.assertFalse((self.root / "icon.png").exists())


if __name__ == "__main__":
    unittest.main()
