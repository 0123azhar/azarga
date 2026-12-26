#!/usr/bin/env python3
"""studio/app/release_files.py: what stands beside a packaged app, and what an installed copy may take as an update."""
import hashlib, json, plistlib, subprocess, sys, tempfile, unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[3] / "studio" / "app" / "release_files.py"

@unittest.skipUnless(SCRIPT.exists(), "only in the repository, not in the installed toolkit")
class ReleaseFiles(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory(); self.addCleanup(folder.cleanup)
        self.dist = Path(folder.name); self.app = self.dist / "Azarga.app"
        (self.app / "Contents" / "Resources").mkdir(parents=True)
        info = {"CFBundleName": "Azarga", "CFBundleShortVersionString": "1.2.3", "CFBundleVersion": "77", "CFBundleIdentifier": "org.example.azarga", "LSMinimumSystemVersion": "14.0"}
        with open(self.app / "Contents" / "Info.plist", "wb") as f: plistlib.dump(info, f)
        self.resource("swilchain", "0.4.8 b2d17a9\n"); self.resource("commit", "abc1234")
        self.zip = self.dist / "Azarga-1.2.3.zip"; self.zip.write_bytes(b"zip"); self.dmg = self.dist / "Azarga-1.2.3.dmg"; self.dmg.write_bytes(b"dmg")

    def resource(self, name, text): (self.app / "Contents" / "Resources" / name).write_text(text)
    def run_it(self, *more): return subprocess.run([sys.executable, str(SCRIPT), str(self.app), str(self.zip), str(self.dmg), "--repo", "me/mine", *more], capture_output=True, text=True)
    def sha(self, path): return hashlib.sha256(path.read_bytes()).hexdigest()

    def test_only_an_official_build_is_offered_to_installed_copies(self):
        self.assertEqual(self.run_it("--official").returncode, 0)
        note = json.loads((self.dist / "update.json").read_text())
        self.assertEqual(note, {"version": "1.2.3", "build": "77", "minimum": "14.0", "sha256": self.sha(self.zip), "size": 3,
                                "url": "https://github.com/me/mine/releases/download/v1.2.3/Azarga-1.2.3.zip", "page": "https://github.com/me/mine/releases/tag/v1.2.3"})
        self.assertEqual(self.run_it().returncode, 0)
        self.assertFalse((self.dist / "update.json").exists(), "the note of an earlier build would offer this one")

    def test_checksums_fit_the_files(self):
        self.run_it()
        lines = dict(reversed(line.split("  ")) for line in (self.dist / "SHA256SUMS").read_text().splitlines())
        self.assertEqual(sorted(lines), ["Azarga-1.2.3.cdx.json", "Azarga-1.2.3.dmg", "Azarga-1.2.3.zip"])
        for name, digest in lines.items(): self.assertEqual(digest, self.sha(self.dist / name), name)

    def test_the_cask_names_the_image_and_its_digest(self):
        self.run_it()
        cask = (self.dist / "azarga.rb").read_text()
        for part in ['version "1.2.3"', f'sha256 "{self.sha(self.dmg)}"', "github.com/me/mine/releases/download/v#{version}/Azarga-#{version}.dmg", 'depends_on macos: ">= :sonoma"', 'quit:      "org.example.azarga"']:
            self.assertIn(part, cask)

    def test_the_parts_name_the_framework_but_no_folder_of_the_builder(self):
        self.run_it()
        bom = lambda: json.loads((self.dist / "Azarga-1.2.3.cdx.json").read_text())
        self.assertEqual([(c["name"], c["version"]) for c in bom()["components"]], [("swilchain-public", "0.4.8")])
        self.resource("swilchain", "local /Volumes/somebody/swilchain b2d17a9"); self.run_it()
        self.assertEqual(bom()["components"][0]["version"], "local"); self.assertNotIn("somebody", json.dumps(bom()))

if __name__ == "__main__": unittest.main()
