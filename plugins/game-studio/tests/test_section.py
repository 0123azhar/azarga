#!/usr/bin/env python3
"""section.py: headings, sections and outlines."""
import pathlib
import tempfile
import unittest

from _support import ok


class SectionTest(unittest.TestCase):
    def test_comment_lines_in_code_fences_are_not_headings(self):
        with tempfile.TemporaryDirectory() as tmp:
            doc = pathlib.Path(tmp) / "doc.md"
            doc.write_text("# Build\nSteps:\n```bash\n# install deps\nmake\n```\nafter\n## Sub\nx\n# Next\ny\n")
            out = ok(self, "section.py", str(doc), "build").stdout
            self.assertIn("make", out)
            self.assertIn("after", out)
            self.assertNotIn("Next", out)
            outline = ok(self, "section.py", str(doc)).stdout
            self.assertNotIn("install deps", outline)


if __name__ == "__main__":
    unittest.main()
