#!/usr/bin/env python3
"""new_project.py: scaffolding refuses bad input without writing anything, and what it writes builds whatever the app is called."""
import json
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

    def make(self, tmp, name, *args, engine="swift"):
        """Scaffold an app in a throwaway home; returns its folder."""
        env = dict(os.environ, GAME_STUDIO_HOME=str(pathlib.Path(tmp) / "home"))
        target = pathlib.Path(tmp) / "app"
        ok(self, "new_project.py", str(target), "--name", name, "--engine", engine, *args, env=env)
        return target

    def test_a_name_with_quotes_and_slashes_is_escaped_where_it_is_written(self):
        # Such a name used to end the Swift string early (the new app did not compile), and "//" starts a comment in an xcconfig.
        name = 'Bob\'s "Tea" & Co // 24\\7'
        with tempfile.TemporaryDirectory() as tmp:
            app = self.make(tmp, name)
            self.assertIn('Text("Bob\'s \\"Tea\\" & Co // 24\\\\7")', (app / "App" / "ContentView.swift").read_text())
            self.assertIn('INFOPLIST_KEY_CFBundleDisplayName = Bob\'s "Tea" & Co /$()/ 24\\7\n', (app / "Config" / "App.xcconfig").read_text())
            self.assertIn(f"# {name}\n", (app / "AGENTS.md").read_text())
            self.assertEqual(json.loads((app / ".game" / "state.json").read_text())["name"], name)
        with tempfile.TemporaryDirectory() as tmp:
            app = self.make(tmp, name, engine="godot")
            quoted = '"Bob\'s \\"Tea\\" & Co // 24\\\\7"'
            for file, key in (("project.godot", "config/name="), ("export_presets.cfg", "application/product_name="), ("scenes/main.tscn", "text = ")):
                self.assertIn(key + quoted + "\n", (app / file).read_text())

    def test_accented_letters_keep_their_base_letter(self):
        with tempfile.TemporaryDirectory() as tmp:
            app = self.make(tmp, "Café Übung Smørrebrød Straße")
            config = (app / "Config" / "App.xcconfig").read_text()
            self.assertIn("PRODUCT_NAME = CafeUbungSmorrebrodStrasse\n", config)
            self.assertIn("PRODUCT_BUNDLE_IDENTIFIER = com.example.cafeubungsmorrebrodstrasse\n", config)
            self.assertIn("CFBundleDisplayName = Café Übung Smørrebrød Straße\n", config)
            self.assertEqual(json.loads((app / ".game" / "state.json").read_text())["slug"], "cafe-ubung-smorrebrod-strasse")

    def test_the_module_never_has_the_name_of_an_apple_framework(self):
        # `import Charts` in a module that is called Charts imports the module itself, not Apple's framework.
        for name, module in (("Charts", "ChartsApp"), ("Swift UI", "SwiftUIApp"), ("Tests", "TestsApp"), ("星の旅", "StarTrip"),
                             ("Chart Room", "ChartRoom")):
            with tempfile.TemporaryDirectory() as tmp:
                app = self.make(tmp, name, "--slug", "star-trip")
                self.assertIn(f"PRODUCT_NAME = {module}\n", (app / "Config" / "App.xcconfig").read_text())
                self.assertIn(f"@testable import {module}\n", (app / "Tests" / "CounterTests.swift").read_text())

    def test_an_app_that_is_no_game_gets_no_game_documents_or_tasks(self):
        # The studio's search reads docs/ as the app's requirements: an empty game design document misled every agent.
        with tempfile.TemporaryDirectory() as tmp:
            app = self.make(tmp, "Tide Table", "--kind", "app")
            self.assertFalse((app / "docs" / "gdd.md").exists())
            state = json.loads((app / ".game" / "state.json").read_text())
            self.assertEqual((state["kind"], state["tasks"]), ("app", []))
        with tempfile.TemporaryDirectory() as tmp:
            game = self.make(tmp, "Star Trip")
            self.assertTrue((game / "docs" / "gdd.md").exists())
            self.assertEqual(len(json.loads((game / ".game" / "state.json").read_text())["tasks"]), 3)

    def test_an_identifier_that_apple_refuses_is_refused_first(self):
        with tempfile.TemporaryDirectory() as tmp:
            env = dict(os.environ, GAME_STUDIO_HOME=str(pathlib.Path(tmp) / "home"))
            for bundle in ("com.my company.app", "com.exämple.app", "app", "com..app"):
                target = pathlib.Path(tmp) / "app"
                res = run("new_project.py", str(target), "--name", "Tide", "--engine", "swift", "--bundle", bundle, env=env)
                self.assertNotEqual(res.returncode, 0, bundle)
                self.assertIn("letters, digits, hyphens and periods", res.stderr)
                self.assertFalse(target.exists())


if __name__ == "__main__":
    unittest.main()
