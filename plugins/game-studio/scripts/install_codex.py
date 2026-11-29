#!/usr/bin/env python3
"""Install/refresh game-studio for OpenAI Codex (skills -> ~/.agents/skills/gs-*, agents -> ~/.codex/agents/gs-*.toml). Usage: install_codex [--uninstall] [--agents-home D] [--codex-home D]"""
import json
import os
import pathlib
import re
import shutil
import sys

TK = pathlib.Path(__file__).resolve().parent.parent
sys.path.insert(0, str(TK / "scripts"))
import gstate  # noqa: E402

CLAUDE_ONLY = {"disable-model-invocation", "argument-hint", "allowed-tools", "model", "user-invocable", "context", "agent"}
EFFORT = {"haiku": "low", "sonnet": "medium", "opus": "high", "inherit": None}


def split_front(text):
    m = re.match(r"---\n(.*?)\n---\n?(.*)", text, re.S)
    if not m:
        return {}, [], text
    lines, meta = m.group(1).splitlines(), {}
    for ln in lines:
        if ":" in ln and not ln.startswith(" "):
            k, v = ln.split(":", 1)
            meta[k.strip()] = v.strip().strip('"')
    return meta, lines, m.group(2)


def prefixed(name):
    return name if name.startswith("gs-") else "gs-" + name


def install_skill(src, dest_root, installed):
    meta, lines, body = split_front((src / "SKILL.md").read_text())
    name = prefixed(meta.get("name", src.name))
    dest = dest_root / name
    if dest.exists():
        shutil.rmtree(dest)
    shutil.copytree(src, dest)
    keep = [f"name: {name}"] + [ln for ln in lines if ln.split(":", 1)[0].strip() not in CLAUDE_ONLY | {"name"}]
    if "$ARGUMENTS" in body:
        body = body.replace("$ARGUMENTS", "(the text the user wrote after the skill name)")
        hint = meta.get("argument-hint")
        if hint:
            body = f"Arguments: {hint}\n\n" + body
    (dest / "SKILL.md").write_text("---\n" + "\n".join(keep) + "\n---\n" + body)
    if meta.get("disable-model-invocation") == "true":  # explicit-only, like Claude's user-invoked commands
        (dest / "agents").mkdir(exist_ok=True)
        (dest / "agents" / "openai.yaml").write_text("policy:\n  allow_implicit_invocation: false\n")
    installed.append(str(dest))
    return name


def toml_str(v):
    """TOML basic string. json.dumps' default \\uD83D\\uDE80 surrogate escapes are invalid TOML, so emit UTF-8 raw."""
    return json.dumps(v, ensure_ascii=False).replace("\x7f", "\\u007f")


def install_agent(src, dest_root, models, installed):
    meta, _, body = split_front(src.read_text())
    name = prefixed(meta.get("name", src.stem))
    tier = meta.get("model", "inherit")
    out = [f"name = {toml_str(name)}", f"description = {toml_str(meta.get('description', ''))}"]
    if models.get(tier):
        out.append(f"model = {toml_str(models[tier])}")
    if EFFORT.get(tier):
        out.append(f"model_reasoning_effort = {toml_str(EFFORT[tier])}")
    note = ("Runtime: OpenAI Codex. Toolkit skills are named gs-<skill> (e.g. 'load skill godot-dev' = $gs-godot-dev). "
            "Use shell commands for file search when a named tool is unavailable.\n\n")
    out.append(f"developer_instructions = {toml_str(note + body.strip())}")
    dest = dest_root / f"{name}.toml"
    dest.write_text("\n".join(out) + "\n", encoding="utf-8")
    installed.append(str(dest))
    return name


def cleanup_previous(paths, skills_root, agents_root):
    """Remove only installer-owned gs-* entries from the configured roots."""
    skills_root, agents_root = skills_root.resolve(), agents_root.resolve()
    for raw in paths if isinstance(paths, list) else []:
        if not isinstance(raw, str):
            continue
        try:
            path = pathlib.Path(raw).expanduser()
            parent = path.parent.resolve()
        except (OSError, RuntimeError):
            continue
        owned_name = re.fullmatch(r"gs-[A-Za-z0-9][A-Za-z0-9._-]*", path.name)
        skill = parent == skills_root and owned_name
        agent = parent == agents_root and path.name.endswith(".toml") \
            and re.fullmatch(r"gs-[A-Za-z0-9][A-Za-z0-9._-]*", path.name[:-5])
        if skill:
            target = skills_root / path.name             # never operate through the manifest's untrusted spelling
            if target.is_symlink() or target.is_file():
                target.unlink(missing_ok=True)
            elif target.is_dir():
                shutil.rmtree(target)
        elif agent:
            target = agents_root / path.name
            if target.is_symlink() or target.is_file():
                target.unlink(missing_ok=True)


def main(a):
    agents_home = pathlib.Path(gstate.opt(a, "--agents-home", str(pathlib.Path.home() / ".agents"))).expanduser()
    codex_home = pathlib.Path(gstate.opt(a, "--codex-home", os.environ.get("CODEX_HOME", str(pathlib.Path.home() / ".codex")))).expanduser()
    manifest = gstate.HOME / "codex-manifest.json"
    cleanup_previous(gstate.jload(manifest, []), agents_home / "skills", codex_home / "agents")
    if gstate.flag(a, "--uninstall"):
        manifest.unlink(missing_ok=True)
        print("game-studio removed from Codex")
        return
    # optional model mapping, e.g. gs config codex_models '{"haiku":"<cheap model>","sonnet":"<mid model>"}'
    models = gstate.jload(gstate.HOME / "config.json", {}).get("codex_models", {})
    installed, skills, agents = [], [], []
    (agents_home / "skills").mkdir(parents=True, exist_ok=True)
    (codex_home / "agents").mkdir(parents=True, exist_ok=True)
    for d in sorted((TK / "skills").iterdir()):
        if (d / "SKILL.md").exists():
            skills.append(install_skill(d, agents_home / "skills", installed))
    for f in sorted((TK / "agents").glob("*.md")):
        agents.append(install_agent(f, codex_home / "agents", models, installed))
    gstate.HOME.mkdir(parents=True, exist_ok=True)
    manifest.write_text(json.dumps(installed, indent=1))
    gstate.write_pointer()
    print(f"INSTALL OK codex: {len(skills)} skills -> {agents_home / 'skills'}, {len(agents)} agents -> {codex_home / 'agents'}")
    print("Per game repo: .codex/hooks.json (SessionStart brief) is scaffolded; trust the project in Codex once.")
    if not models:
        print('Optional: map tiers to cheaper Codex models: gs config codex_models \'{"haiku":"<model>","sonnet":"<model>"}\' then re-run.')
    print("Re-run after every toolkit update.")


if __name__ == "__main__":
    main(sys.argv[1:])
