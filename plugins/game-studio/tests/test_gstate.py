#!/usr/bin/env python3
"""gstate.py: task and resume state in .game/state.json."""
import os
import pathlib
import tempfile
import unittest

from _support import ok, run


class GstateTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = pathlib.Path(self.tmp.name) / "g"
        self.env = dict(os.environ, GAME_STUDIO_HOME=str(pathlib.Path(self.tmp.name) / "home"))
        ok(self, "gstate.py", "init", "--name", "G", str(self.root), env=self.env)

    def gs(self, *args):
        return run("gstate.py", *args, cwd=self.root, env=self.env)

    def gs_ok(self, *args):
        return ok(self, "gstate.py", *args, cwd=self.root, env=self.env)

    def test_empty_task_id_is_a_clean_error(self):
        res = self.gs("task", "done", "")
        self.assertEqual(res.returncode, 1)
        self.assertNotIn("Traceback", res.stderr)

    def test_dropping_the_resume_task_clears_the_resume_note(self):
        self.gs_ok("resume", "T1", "halfway through the pitch")
        self.assertIn("halfway through the pitch", self.gs_ok("brief").stdout)
        self.gs_ok("task", "drop", "T1")
        self.assertNotIn("RESUME", self.gs_ok("brief").stdout)


if __name__ == "__main__":
    unittest.main()
