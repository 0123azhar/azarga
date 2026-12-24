#!/usr/bin/env python3
"""gstate.py: task and resume state in .game/state.json."""
import json
import os
import pathlib
import sys
import tempfile
import time
import unittest
from concurrent.futures import ThreadPoolExecutor
from unittest import mock

from _support import SCRIPTS, ok, run

sys.path.insert(0, str(SCRIPTS))
import gstate  # noqa: E402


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

    def test_an_app_that_is_no_game_gets_only_the_release_tasks(self):
        app = pathlib.Path(self.tmp.name) / "app"
        ok(self, "gstate.py", "init", "--name", "Tide", "--kind", "app", str(app), env=self.env)
        self.assertIn("seeded 0 tasks", ok(self, "gstate.py", "phase", "next", "--force", cwd=app, env=self.env).stdout)
        self.assertIn("seeded 5 tasks", ok(self, "gstate.py", "phase", "set", "release-prep", "--force", cwd=app, env=self.env).stdout)
        self.assertIn("seeded 4 tasks", self.gs_ok("phase", "next", "--force").stdout)     # a game, and every project made before there was a kind
        self.assertIn("--kind must be one of", run("gstate.py", "init", "--name", "T", "--kind", "gmae", str(app / "x"), env=self.env).stderr)

    def test_dropping_the_resume_task_clears_the_resume_note(self):
        self.gs_ok("resume", "T1", "halfway through the pitch")
        self.assertIn("halfway through the pitch", self.gs_ok("brief").stdout)
        self.gs_ok("task", "drop", "T1")
        self.assertNotIn("RESUME", self.gs_ok("brief").stdout)

    def test_a_merge_conflict_in_the_state_is_named_and_left_alone(self):
        state = self.root / ".game" / "state.json"
        broken = "<<<<<<< HEAD\n" + state.read_text()
        state.write_text(broken)
        for args in (["brief"], ["log", "x"]):
            res = self.gs(*args)
            self.assertEqual((res.returncode, len(res.stderr.splitlines())), (1, 1), res.stderr)
            self.assertIn("state.json is not valid JSON", res.stderr)
        self.assertEqual(state.read_text(), broken)
        self.assertIn("toolkit=", self.gs_ok("hook").stdout)  # the session still learns where the toolkit is, and what is broken
        self.assertIn("state.json is not valid JSON", self.gs_ok("hook").stdout)
        self.assertIn("g: BROKEN", self.gs_ok("portfolio").stdout)

    def test_a_typo_in_the_config_does_not_cost_the_other_settings(self):
        config = pathlib.Path(self.env["GAME_STUDIO_HOME"]) / "config.json"
        typo = '{"bundle_prefix": "com.me",}'
        config.write_text(typo)
        self.assertIn("config.json is not valid JSON", self.gs("config", "toolkit_src", "/x").stderr)
        self.assertEqual(config.read_text(), typo)
        config.write_text('{"bundle_prefix": "com.me"}')
        self.gs_ok("config", "toolkit_src", "/x")
        self.assertEqual(json.loads(config.read_text()), {"bundle_prefix": "com.me", "toolkit_src": "/x"})

    def test_a_version_or_phase_that_breaks_later_commands_is_refused(self):
        self.gs_ok("set", "version", "1.10")  # not the number 1.1
        self.assertEqual(self.gs_ok("version", "patch").stdout, "1.10.1 build 2\n")
        for key, value in (("version", "1.0-beta"), ("phase", "Production")):
            res = self.gs("set", key, value)
            self.assertEqual((res.returncode, len(res.stderr.splitlines())), (1, 1), res.stderr)
        self.assertIn("v1.10.1b2 | phase concept", self.gs_ok("brief").stdout)

    def test_projects_that_save_at_once_all_stay_registered(self):
        home, read = pathlib.Path(self.env["GAME_STUDIO_HOME"]), gstate.jload

        def slow(*args):  # long enough for the others to read the same text
            registry = read(*args)
            time.sleep(0.05)
            return registry

        def put(i):
            gstate.registry_put(self.root, {"slug": f"p{i}", "name": "P", "phase": "concept", "updated": ""})

        with mock.patch.multiple(gstate, HOME=home, jload=slow), ThreadPoolExecutor(6) as pool:
            list(pool.map(put, range(6)))
        self.assertEqual(sorted(json.loads((home / "registry.json").read_text())["projects"]), ["g"] + [f"p{i}" for i in range(6)])


if __name__ == "__main__":
    unittest.main()
