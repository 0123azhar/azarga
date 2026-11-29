#!/usr/bin/env python3
"""Regression tests for the Codex installer."""
import pathlib
import sys
import tempfile
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1] / "scripts"))
import install_codex


class CleanupPreviousTest(unittest.TestCase):
    def test_only_expected_gs_paths_are_removed(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            skills = root / "agents-home" / "skills"
            agents = root / "codex-home" / "agents"
            skills.mkdir(parents=True)
            agents.mkdir(parents=True)

            old_skill = skills / "gs-old"
            old_skill.mkdir()
            (old_skill / "SKILL.md").write_text("old")
            old_agent = agents / "gs-old.toml"
            old_agent.write_text("old")

            outside = root / "unrelated" / "gs-important"
            outside.mkdir(parents=True)
            (outside / "keep").write_text("keep")
            non_gs_skill = skills / "important"
            non_gs_skill.mkdir()
            non_gs_agent = agents / "important.toml"
            non_gs_agent.write_text("keep")
            wrong_agent_type = agents / "gs-directory.toml"
            wrong_agent_type.mkdir()
            outside_agent = root / "important.toml"
            outside_agent.write_text("keep")
            agent_link = agents / "gs-link.toml"
            agent_link.symlink_to(outside_agent)

            install_codex.cleanup_previous(
                [str(old_skill), str(old_agent), str(outside), str(non_gs_skill),
                 str(non_gs_agent), str(wrong_agent_type), str(agent_link),
                 "~__game_studio_no_such_user__/gs-old", str(skills / "gs-\0bad"), 42],
                skills,
                agents,
            )

            self.assertFalse(old_skill.exists())
            self.assertFalse(old_agent.exists())
            self.assertTrue(outside.is_dir())
            self.assertTrue(non_gs_skill.is_dir())
            self.assertTrue(non_gs_agent.is_file())
            self.assertTrue(wrong_agent_type.is_dir())
            self.assertFalse(agent_link.exists())
            self.assertEqual(outside_agent.read_text(), "keep")

    def test_skill_symlink_is_unlinked_without_following_target(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            skills = root / "agents-home" / "skills"
            agents = root / "codex-home" / "agents"
            target = root / "important"
            skills.mkdir(parents=True)
            agents.mkdir(parents=True)
            target.mkdir()
            (target / "keep").write_text("keep")
            link = skills / "gs-link"
            link.symlink_to(target, target_is_directory=True)

            install_codex.cleanup_previous([str(link)], skills, agents)

            self.assertFalse(link.exists())
            self.assertEqual((target / "keep").read_text(), "keep")



class InstallAgentTomlTest(unittest.TestCase):
    def test_non_bmp_characters_produce_valid_toml(self):
        import tomllib
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            src = root / "emoji.md"
            src.write_text("---\nname: emoji\ndescription: Ships it \U0001F680\nmodel: sonnet\n---\nCelebrate \u2705 \U0001F389 done\n")
            install_codex.install_agent(src, root, {}, [])
            data = tomllib.loads((root / "gs-emoji.toml").read_text(encoding="utf-8"))
            self.assertEqual(data["description"], "Ships it \U0001F680")
            self.assertIn("\U0001F389", data["developer_instructions"])

if __name__ == "__main__":
    unittest.main()
