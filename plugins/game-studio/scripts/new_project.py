#!/usr/bin/env python3
"""Scaffold a new game repo, or --adopt an existing one: new_project.py DIR --name "Name" [--slug s] [--platforms a,b] [--bundle id] [--engine godot|swift] [--kind game|app|tool] [--adopt --phase P --version X]"""
import os
import pathlib
import re
import shutil
import subprocess
import sys

TK = pathlib.Path(__file__).resolve().parent.parent
sys.path.insert(0, str(TK / "scripts"))
import gstate  # noqa: E402

TEXT_EXT = {".godot", ".cfg", ".gd", ".tscn", ".md", ".svg", ".gitignore", ".plist", ".tres", "", ".swift", ".pbxproj",
            ".xcscheme", ".xcconfig", ".entitlements", ".xcprivacy", ".xcworkspacedata"}
SHIM = """#!/bin/sh
# game-studio state shim (Claude Code + Codex): forwards to the installed toolkit
H="$(cd "$(dirname "$0")" && pwd)"
for T in "${GAME_STUDIO_ROOT:-}" "$(cat "$H/.toolkit" 2>/dev/null)" "$(cat "${GAME_STUDIO_HOME:-$HOME/.game-studio}/toolkit" 2>/dev/null)"; do
  [ -f "$T/scripts/gstate.py" ] && exec python3 "$T/scripts/gstate.py" "$@"
done
echo "gs: toolkit not found - install game-studio (Claude plugin or scripts/install_codex.py) or export GAME_STUDIO_ROOT" >&2; exit 1
"""


# Modules that an app may import: one with the same name could only import itself. "Tests" is the app's own test target.
TAKEN_MODULES = set("""Accelerate Accessibility Accounts Charts Cinematic Combine Contacts Foundation Intents Matter Messages Metal Network Observation
    Photos Quartz Security Social Speech Swift Symbols Synchronization System Testing Tests Translation Vision""".split())


def product_name(name, slug=""):
    """A valid Swift module / executable name: 'Pocket Pomodoro 2' -> 'PocketPomodoro2'. A name without Latin letters takes the slug's."""
    words = re.findall(r"[A-Za-z0-9]+", gstate.latin(name)) or re.findall(r"[a-z0-9]+", slug)
    out = "".join(w[:1].upper() + w[1:] for w in words) or "App"
    out = out if out[0].isalpha() else "App" + out
    return out + "App" if out in TAKEN_MODULES or re.search(r"[a-z](Kit|UI)$", out) else out


def escaped(value, suffix):
    """Free text (the app's name) as a file of this type needs it: inside a quoted string, or in a build setting, where // starts a comment."""
    if suffix in (".swift", ".godot", ".cfg", ".tscn"):
        return value.replace("\\", "\\\\").replace('"', '\\"')
    return re.sub("/(?=/)", "/$()", value) if suffix == ".xcconfig" else value


def godot_version():
    for b in (os.environ.get("GODOT"), shutil.which("godot"), "/Applications/Godot.app/Contents/MacOS/Godot"):
        if b and os.path.exists(b):
            try:
                out = subprocess.run([b, "--version"], capture_output=True, text=True, timeout=20).stdout
                m = re.match(r"(\d+\.\d+)", out.strip())
                if m:
                    return m.group(1)
            except (OSError, subprocess.SubprocessError):
                pass
    return "4.5"


def install_shim(root):
    shim = root / ".game" / "gs"
    shim.write_text(SHIM)
    shim.chmod(0o755)
    (root / ".game" / ".toolkit").write_text(str(TK))
    gstate.write_pointer()


ADOPT_FILES = {"CLAUDE.md", "AGENTS.md", "dot.codex/hooks.json", "tools/INDEX.md"}
ADOPT_BLOCK = """
## game-studio (state, handoff, commands — works in Claude Code and Codex)
- Project state lives in `.game/` and is changed ONLY via `.game/gs`. A brief is injected at session start
  (else run `.game/gs brief`); don't re-read long docs to rediscover status.
- After each unit of work: `.game/gs task done T<n> "<note quoting evidence, e.g. CHECK OK>"`; new work:
  `gs task add "..." --owner <role> [--sev P0-P3]`; decisions `gs decide`; user-needed blockers `gs block`.
- Handoff: after each step of multi-step work and before stopping, `.game/gs resume T<n> "<done; next step; files>"` + commit.
- Read long docs by section: `.game/gs run section <file.md> "<heading>"` (no heading = outline).
- Commands: Claude Code `/game-studio:next|status|ship|forge-tool`; Codex `$gs-next|$gs-status|$gs-ship|$gs-forge-tool`.
- Project tools in `tools/` (listed in `tools/INDEX.md`) override toolkit scripts of the same name.
"""


def adopt(root, name, slug, engine, kind, plats, bundle, phase, version):
    """Bring an existing repo under game-studio without touching its code or existing docs."""
    src = TK / "templates" / "project"
    subs = {"{{NAME}}": name, "{{PLATFORMS}}": plats}
    for rel in sorted(ADOPT_FILES):
        dst = root.joinpath(*(p[3:] if p.startswith("dot.") else p for p in pathlib.Path(rel).parts))
        if rel == "AGENTS.md" and dst.exists():
            if "## game-studio" not in dst.read_text():
                with open(dst, "a") as f:
                    f.write(ADOPT_BLOCK)
            continue
        if dst.exists():
            continue
        txt = (src / rel).read_text()
        for k, v in subs.items():
            txt = txt.replace(k, v)
        dst.parent.mkdir(parents=True, exist_ok=True)
        dst.write_text(txt)
    gi = root / ".gitignore"
    have = gi.read_text().splitlines() if gi.exists() else []
    add = [ln for ln in (".game/.toolkit", ".game/.lock") if ln not in have]
    if add:
        with open(gi, "a") as f:
            f.write(("\n" if have and have[-1] else "") + "# game-studio\n" + "\n".join(add) + "\n")
    gstate.cmd_init(["--name", name, "--slug", slug, "--engine", engine, "--kind", kind, "--platforms", plats, "--bundle", bundle, str(root)])
    s = gstate.load(root)
    s.update(tasks=[], phase=phase, version=version)  # existing project: no generic seed tasks
    gstate.save(root, s)
    gstate.append_log(root, f"adopted existing repo at phase {phase}")


def main(argv):
    a = list(argv)
    adopting = gstate.flag(a, "--adopt")
    phase = gstate.opt(a, "--phase", "concept")
    version = gstate.version_of(gstate.opt(a, "--version", "0.1.0"))
    if phase not in gstate.PHASES:
        gstate.die(f"--phase must be one of {','.join(gstate.PHASES)}")
    name = " ".join((gstate.opt(a, "--name") or "").split()) or gstate.die("--name required")
    engine = gstate.opt(a, "--engine", "godot")
    kind = gstate.kind_of(gstate.opt(a, "--kind"))
    plats = gstate.opt(a, "--platforms", "steam-win,steam-mac,ios,ipados")
    bad = [p for p in plats.split(",") if p and p not in gstate.PLATFORMS]
    if bad:  # validate before scaffolding: cmd_init would reject them only after templates were written
        gstate.die(f"unknown platforms {bad}; valid: {','.join(gstate.PLATFORMS)}")
    slug = gstate.opt(a, "--slug") or gstate.slug_of(name)
    prefix = gstate.jload(gstate.HOME / "config.json", {}).get("bundle_prefix", "com.example")
    bundle = gstate.opt(a, "--bundle") or f"{prefix}.{slug.replace('-', '')}"
    if not re.fullmatch(r"[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+", bundle):
        gstate.die(f"'{bundle}' is no app identifier: use letters, digits, hyphens and periods, like com.yourcompany.app")
    if not a:
        gstate.die("target DIR required")
    root = pathlib.Path(a[0]).expanduser().resolve()
    if (root / ".game").exists():
        gstate.die(f"{root} already has .game/")
    root.mkdir(parents=True, exist_ok=True)
    if adopting:
        adopt(root, name, slug, engine, kind, plats, bundle, phase, version)
        install_shim(root)
        print(f"adopted '{name}' ({engine}, {plats}) at phase {phase}; added .game/, CLAUDE.md/AGENTS.md block, .codex hook")
        return

    subs = {"{{NAME}}": name, "{{SLUG}}": slug, "{{BUNDLE}}": bundle, "{{PRODUCT}}": product_name(name, slug),
            "{{GODOT_VER}}": godot_version() if engine == "godot" else "", "{{PLATFORMS}}": plats}
    # engine template first: where both define a file (e.g. .gitignore), the engine's version wins
    srcs = ([TK / "templates" / engine] if (TK / "templates" / engine).exists() else []) + [TK / "templates" / "project"]
    for src in srcs:
        for f in src.rglob("*"):
            if f.is_dir():
                continue
            rel = f.relative_to(src)
            if kind != "game" and rel.as_posix() == "docs/gdd.md":
                continue  # docs/ is read as the app's requirements: an empty game design document misleads
            dst = root.joinpath(*(p[3:] if p.startswith("dot.") else p for p in rel.parts))
            if dst.exists():
                continue
            dst.parent.mkdir(parents=True, exist_ok=True)
            if f.suffix in TEXT_EXT or f.suffix == ".json" or f.name.startswith("dot."):
                txt = f.read_text()
                for k, v in subs.items():
                    txt = txt.replace(k, escaped(v, f.suffix) if k == "{{NAME}}" else v)
                dst.write_text(txt)
            else:
                shutil.copy2(f, dst)

    gstate.cmd_init(["--name", name, "--slug", slug, "--engine", engine, "--kind", kind, "--platforms", plats, "--bundle", bundle, str(root)])
    install_shim(root)
    if not (root / ".git").exists():
        subprocess.run(["git", "init", "-q", str(root)], check=False)
    print(f"scaffolded {engine} project '{name}' bundle={bundle} at {root}")
    print("next: open Claude Code (/game-studio:next) or Codex ($gs-next) in that folder")


if __name__ == "__main__":
    main(sys.argv[1:])
