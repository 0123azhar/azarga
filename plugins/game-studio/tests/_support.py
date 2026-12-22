"""Shared helpers for the toolkit script tests: run a script, and run it expecting success."""
import pathlib
import subprocess
import sys

SCRIPTS = pathlib.Path(__file__).resolve().parents[1] / "scripts"


def run(script, *args, cwd=None, env=None):
    return subprocess.run([sys.executable, str(SCRIPTS / script), *args], stdin=subprocess.DEVNULL, capture_output=True, text=True,
                          cwd=cwd, env=env)


def ok(test, script, *args, cwd=None, env=None):
    """Run and assert exit 0, so a negative stdout assertion can never pass on a failed command's empty output."""
    res = run(script, *args, cwd=cwd, env=env)
    test.assertEqual(res.returncode, 0, f"{script} {' '.join(args)}: {res.stderr}")
    return res
