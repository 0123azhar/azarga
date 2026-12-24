#!/usr/bin/env python3
"""gstate (`gs`): compact per-project state for game-studio projects. Stdlib only.

State lives in <game repo>/.game/state.json (+ log.md, archive.jsonl).
A best-effort portfolio registry lives in $GAME_STUDIO_HOME (default ~/.game-studio).
Output is deliberately terse: it is read by agents, every line costs tokens.
"""
import datetime
import fcntl
import json
import os
import pathlib
import re
import subprocess
import sys
import unicodedata

TOOLKIT = pathlib.Path(__file__).resolve().parent.parent
HOME = pathlib.Path(os.environ.get("GAME_STUDIO_HOME", str(pathlib.Path.home() / ".game-studio")))
PHASES = ["concept", "design", "prototype", "production", "polish", "release-prep", "publishing", "live"]
PLATFORMS = ["steam-win", "steam-mac", "steam-linux", "ios", "ipados", "macos-appstore", "macos-direct"]
KINDS = ["game", "app", "tool"]
SEV = {"P0": 0, "P1": 1, "P2": 2, "P3": 3}

# Standard tasks seeded when a phase starts: (title, owner)
PHASE_TASKS = {
    "concept": [
        ("Pitch: docs/pitch.md (hook, core loop, audience, platforms, scope, 1-line USP)", "designer"),
        ("Market check: 5 comparable games, prices, differentiator -> docs/market.md", "marketer"),
        ("Confirm engine, platforms, price model with user; record via gs decide", "producer"),
    ],
    "design": [
        ("GDD v1 in docs/gdd.md incl. milestone list and vertical-slice definition", "designer"),
        ("Controls/UX per platform (touch, kb+mouse, gamepad) in GDD", "designer"),
        ("Art & audio direction + asset list -> docs/assets.md", "artist"),
        ("Break GDD milestones into production tasks (gs task add)", "producer"),
    ],
    "prototype": [
        ("Core loop playable with greybox art", "developer"),
        ("Smoke check passes (gs run check)", "qa"),
        ("Playtest core loop; findings -> docs/playtest.md", "qa"),
        ("Go/no-go on fun with user; record via gs decide", "producer"),
    ],
    "production": [
        ("Implement GDD features (split into tasks per milestone)", "developer"),
        ("Save/load, settings, pause, input remap", "developer"),
        ("Final art & audio pass; licenses in assets/LICENSES.md", "artist"),
        ("Platform services: Steam achievements/cloud, Game Center (if in scope)", "developer"),
        ("Automated tests for core systems", "qa"),
    ],
    "polish": [
        ("Full QA pass on every target platform; file bugs with --sev", "qa"),
        ("Performance budget: 60fps min-spec, iOS memory < 1GB", "developer"),
        ("Accessibility + localization pass", "designer"),
        ("Fix all P0/P1 bugs", "developer"),
    ],
    "release-prep": [
        ("Preflight green for all targets (gs run preflight)", "release"),
        ("Store listings: copy, tags, screenshots, trailer, icons -> store/", "marketer"),
        ("Privacy policy URL, age ratings, export compliance (user does web forms)", "release"),
        ("Signed release builds for all targets", "release"),
        ("Beta test: TestFlight + Steam beta branch", "qa"),
    ],
    "publishing": [
        ("Steam: upload build to beta, user promotes to default + presses Release", "release"),
        ("iOS/iPadOS: upload + submit for App Review (user approves submit)", "release"),
        ("macOS: App Store pkg and/or notarized DMG", "release"),
        ("Launch announcement copy + press kit", "marketer"),
    ],
    "live": [
        ("Triage reviews & crash reports weekly", "qa"),
        ("Patch/update plan", "producer"),
    ],
}

HELP = """gs — game-studio state CLI
  brief [--full]                 compact project summary (default)
  task add "title" [--owner o] [--sev P0-P3]   owners: producer designer developer qa artist release marketer toolsmith
  task start|done|todo|drop ID [note] ; task block ID "reason" ; task list [--all]
  phase                          show phase ; phase next [--force] ; phase set NAME
  decide "text" ; log "text" ; block "text" ; unblock N|all
  resume [T<n>] "where I am / next step / files"   handoff note for the next session (any tool); resume clear
  learn "lesson"                 save a cross-project lesson ; learnings [term]  search them
  get KEY.PATH ; set KEY.PATH VALUE (JSON or string)
  version [major|minor|patch|build] ; stamp (write version into project.godot/export_presets.cfg)
  run SCRIPT [args]              run toolkit script or project tools/ script
  tools                          list available scripts/tools
  portfolio                      all registered projects
  config [KEY [VALUE]]           global config (~/.game-studio/config.json)
  init --name N [--slug s] [--engine godot] [--kind game|app|tool] [--platforms a,b] [--bundle id]
  root                           print toolkit path"""


def now():
    return datetime.datetime.now().strftime("%Y-%m-%d %H:%M")


def die(msg, code=1):
    print("gs: " + msg, file=sys.stderr)
    sys.exit(code)


def find_root(start=None):
    p = pathlib.Path(start or os.getcwd()).resolve()
    for d in (p, *p.parents):
        if (d / ".game" / "state.json").is_file():
            return d
    return None


def need_root():
    r = find_root()
    if not r:
        die("not inside a game-studio project (no .game/state.json)")
    return r


class Unreadable(SystemExit):
    """A file that is not valid JSON. Uncaught, it ends the script with this one line."""


def read_json(path):
    try:
        return json.loads(path.read_text())
    except ValueError as e:  # state.json is committed, so a merge can leave conflict marks in it
        raise Unreadable(f"gs: {path} is not valid JSON ({e}). Fix it by hand; nothing was changed.") from None


def write_json(path, data):
    """Replace the file in one step, so that a reader never sees half of it."""
    t = path.with_suffix(".tmp")
    t.write_text(json.dumps(data, indent=1, ensure_ascii=False))
    t.replace(path)


def load(r):
    return read_json(r / ".game" / "state.json")


def save(r, s):
    s["updated"] = now()
    write_json(r / ".game" / "state.json", s)
    registry_put(r, s)


def jload(path, default):
    try:
        return json.loads(path.read_text())
    except (OSError, ValueError):
        return default


def registry_put(r, s):
    try:
        HOME.mkdir(parents=True, exist_ok=True)
        with open(HOME / ".registry.lock", "w") as lock:  # every project writes this one file
            fcntl.flock(lock, fcntl.LOCK_EX)
            reg = jload(HOME / "registry.json", {"projects": {}})
            reg["projects"][s["slug"]] = {"path": str(r), "name": s["name"], "phase": s["phase"], "updated": s["updated"]}
            write_json(HOME / "registry.json", reg)
    except OSError:
        pass  # sandboxed / read-only home: registry is best-effort


def append_log(r, text):
    with open(r / ".game" / "log.md", "a") as f:
        f.write(f"- {now()} {text}\n")


def tail(path, n):
    try:
        return path.read_text().splitlines()[-n:]
    except OSError:
        return []


def open_tasks(s):
    order = {"doing": 0, "todo": 1, "blocked": 2}
    ts = [t for t in s["tasks"] if t["status"] != "done"]
    return sorted(ts, key=lambda t: (order.get(t["status"], 3), SEV.get(t.get("sev"), 9), int(t["id"][1:])))


def fmt_task(t, width=0):
    sev = f" {t['sev']}" if t.get("sev") else ""
    why = f" ({t['reason']})" if t["status"] == "blocked" and t.get("reason") else ""
    title = t["title"] if not width or len(t["title"]) <= width else t["title"][:width - 1] + "…"
    return f"{t['id']}[{t['status']}{sev}] {title} @{t.get('owner', '-')}{why}"


def brief(r, s, full=False):
    ph = s["phase"]
    out = [f"GAME {s['name']} ({s['slug']}) v{s['version']}b{s['build']} | phase {ph} "
           f"{PHASES.index(ph) + 1}/{len(PHASES)} | {s['engine']} | {','.join(s['platforms'])}"]
    res = s.get("resume")
    if res:
        out.append(f"RESUME ({res['at']}{', ' + res['task'] if res.get('task') else ''}): {res['text']}")
    q = s.get("quality", {}).get("check")
    if q:
        out.append(f"CHECK: {q}")
    ot = open_tasks(s)
    shown = ot if full else ot[:6]
    sep = "\n  " if full else "; "
    more = f" (+{len(ot) - len(shown)} more)" if len(ot) > len(shown) else ""
    out.append(f"OPEN {len(ot)}: " + (sep.join(fmt_task(t, 0 if full else 48) for t in shown) + more
                                      if ot else "none -> check phase exit criteria"))
    if s["blockers"]:
        out.append("BLOCKERS: " + "; ".join(f"{i + 1}. {b}" for i, b in enumerate(s["blockers"])))
    rel = {k: v for k, v in s.get("release", {}).items() if v}
    if rel:
        out.append("RELEASE: " + "; ".join(f"{k} {json.dumps(v, separators=(',', ':'))}" for k, v in rel.items()))
    if s["decisions"]:
        out.append("DECIDED: " + " | ".join(d["text"] for d in s["decisions"][-(10 if full else 3):]))
    last = tail(r / ".game" / "log.md", 8 if full else 3)
    if last:
        out.append("LOG: " + " | ".join(line[2:] for line in last))
    return "\n".join(out)


def get_path(d, path):
    for k in path.split("."):
        if not isinstance(d, dict) or k not in d:
            return None
        d = d[k]
    return d


def set_path(d, path, val):
    ks = path.split(".")
    for k in ks[:-1]:
        d = d.setdefault(k, {})
    d[ks[-1]] = val


def parse_val(v):
    try:
        return json.loads(v)
    except ValueError:
        return v


def opt(args, name, default=None):
    if name in args:
        i = args.index(name)
        if i + 1 >= len(args):
            die(f"{name} needs a value")
        val = args[i + 1]
        del args[i:i + 2]
        return val
    return default


def flag(args, name):
    if name in args:
        args.remove(name)
        return True
    return False


def latin(name):
    """The name with plain letters for accented ones: 'Café Straße' -> 'Cafe Strasse'."""
    name = name.translate(str.maketrans({"ß": "ss", "æ": "ae", "Æ": "AE", "œ": "oe", "Œ": "OE", "ø": "o", "Ø": "O", "ł": "l", "Ł": "L",
                                         "đ": "d", "Đ": "D", "ð": "d", "Ð": "D", "þ": "th", "Þ": "Th", "ı": "i"}))
    return "".join(c for c in unicodedata.normalize("NFKD", name) if not unicodedata.combining(c))


def slug_of(name):
    return re.sub(r"[^a-z0-9]+", "-", latin(name).lower()).strip("-") or die(f"no letter a-z or digit in '{name}': add --slug my-game")


def version_of(v):
    """'1.2' -> '1.2.0'"""
    if not re.fullmatch(r"\d+(\.\d+){0,2}", str(v)):
        die(f"version must look like 1.2.3, not '{v}'")
    return ".".join((str(v).split(".") + ["0", "0"])[:3])


def find_task(s, tid):
    tid = tid.upper() if tid[:1] in ("t", "T") else "T" + tid
    for t in s["tasks"]:
        if t["id"] == tid:
            return t
    die(f"no task {tid}")


def kind_of(kind):
    """What the project is; everything made before there was a choice is a game."""
    return kind if kind in KINDS else "game" if not kind else die(f"--kind must be one of {','.join(KINDS)}")


def seed(s, phase):
    if s.get("kind", "game") != "game" and PHASES.index(phase) < PHASES.index("release-prep"):
        return  # these tasks are about making a game; from release-prep on they fit any app
    for title, owner in PHASE_TASKS.get(phase, []):
        s["next_id"] += 1
        s["tasks"].append({"id": f"T{s['next_id']}", "title": title, "owner": owner, "status": "todo", "phase": phase})


# ---------------------------------------------------------------- commands

def cmd_init(a):
    name = opt(a, "--name") or die("--name required")
    slug = opt(a, "--slug") or slug_of(name)
    plats = [p for p in (opt(a, "--platforms") or "steam-win,steam-mac,ios,ipados").split(",") if p]
    bad = [p for p in plats if p not in PLATFORMS]
    if bad:
        die(f"unknown platforms {bad}; valid: {','.join(PLATFORMS)}")
    engine, bundle = opt(a, "--engine", "godot"), opt(a, "--bundle", "")
    kind = kind_of(opt(a, "--kind"))
    r = pathlib.Path(a[0] if a else ".").resolve()
    if (r / ".game" / "state.json").exists():
        die(f"already initialised: {r}")
    (r / ".game").mkdir(parents=True, exist_ok=True)
    s = {"name": name, "slug": slug, "engine": engine, "kind": kind, "platforms": plats,
         "bundle_id": bundle, "version": "0.1.0", "build": 1, "phase": "concept",
         "next_id": 0, "tasks": [], "blockers": [], "decisions": [], "release": {}, "created": now()}
    seed(s, "concept")
    save(r, s)
    append_log(r, f"project created ({','.join(plats)})")
    print(f"initialised {name} at {r}")


def cmd_task(r, s, a):
    sub = a.pop(0) if a else "list"
    if sub == "add":
        owner, sev = opt(a, "--owner", "producer"), opt(a, "--sev")
        if not a:
            die("task add needs a title")
        s["next_id"] += 1
        t = {"id": f"T{s['next_id']}", "title": " ".join(a), "owner": owner, "status": "todo", "phase": s["phase"]}
        if sev:
            t["sev"] = sev.upper()
        s["tasks"].append(t)
        save(r, s)
        print(t["id"])
    elif sub in ("start", "done", "todo", "block", "drop"):
        if not a:
            die(f"task {sub} needs an id")
        t = find_task(s, a.pop(0))
        note = " ".join(a)
        if sub == "drop":
            s["tasks"].remove(t)
            if (s.get("resume") or {}).get("task") == t["id"]:
                s.pop("resume")
            append_log(r, f"dropped {t['id']} {t['title']}" + (f" ({note})" if note else ""))
        else:
            t["status"] = {"start": "doing", "block": "blocked"}.get(sub, sub)
            if sub == "block":
                t["reason"] = note
            if sub == "done":
                t["done"] = now()
                if (s.get("resume") or {}).get("task") == t["id"]:
                    s.pop("resume")
                append_log(r, f"done {t['id']} {t['title'][:60]}" + (f" — {note}" if note else ""))
        save(r, s)
        print(f"{t['id']} {sub}")
    elif sub == "list":
        ts = s["tasks"] if flag(a, "--all") else open_tasks(s)
        print("\n".join(fmt_task(t) for t in ts) or "no open tasks")
    else:
        die(f"unknown task subcommand {sub}")


def cmd_phase(r, s, a):
    if not a:
        print(s["phase"])
        return
    sub = a.pop(0)
    force = flag(a, "--force")
    cur = PHASES.index(s["phase"])
    if sub == "next":
        if cur == len(PHASES) - 1:
            die("already live")
        target = PHASES[cur + 1]
    elif sub == "set" and a and a[0] in PHASES:
        target = a[0]
    else:
        die(f"usage: phase next|set NAME ({','.join(PHASES)})")
    left = [t for t in s["tasks"] if t["status"] != "done" and t.get("phase") == s["phase"]]
    if left and not force:
        die(f"{len(left)} open {s['phase']} task(s): " + ", ".join(t["id"] for t in left) + " (use --force or finish/drop them)")
    check = s.get("quality", {}).get("check", "")
    if cur >= PHASES.index("prototype") and not check.startswith("OK") and not force:
        die(f"quality gate: last check is '{check or 'never run'}' — run `gs run check` until CHECK OK (or --force)")
    done = [t for t in s["tasks"] if t["status"] == "done"]
    if done:
        with open(r / ".game" / "archive.jsonl", "a") as f:
            for t in done:
                f.write(json.dumps(t) + "\n")
    s["tasks"] = [t for t in s["tasks"] if t["status"] != "done"]
    s["phase"] = target
    before = len(s["tasks"])
    seed(s, target)
    save(r, s)
    append_log(r, f"phase -> {target}")
    print(f"phase {target}; seeded {len(s['tasks']) - before} tasks")


def cmd_version(r, s, a):
    part = a[0] if a else None
    if part:
        ma, mi, pa = (int(x) for x in version_of(s["version"]).split("."))
        if part == "major":
            ma, mi, pa = ma + 1, 0, 0
        elif part == "minor":
            mi, pa = mi + 1, 0
        elif part == "patch":
            pa += 1
        elif part != "build":
            die("version major|minor|patch|build")
        s["version"] = f"{ma}.{mi}.{pa}"
        s["build"] += 1
        save(r, s)
    print(f"{s['version']} build {s['build']}")


def cmd_stamp(r, s):
    """Write version/build into Godot project + export presets (Apple needs monotonic build numbers)."""
    changed = []
    pg = r / "project.godot"
    if pg.exists():
        txt = pg.read_text()
        if "config/version=" in txt:
            txt = re.sub(r'config/version="[^"]*"', f'config/version="{s["version"]}"', txt)
        else:
            txt = txt.replace("[application]\n", f'[application]\n\nconfig/version="{s["version"]}"\n', 1)
        pg.write_text(txt)
        changed.append("project.godot")
    ep = r / "export_presets.cfg"
    if ep.exists():
        txt = ep.read_text()
        txt = re.sub(r'application/short_version="[^"]*"', f'application/short_version="{s["version"]}"', txt)
        txt = re.sub(r'application/version="[^"]*"', f'application/version="{s["build"]}"', txt)
        txt = re.sub(r'application/file_version="[^"]*"', f'application/file_version="{s["version"]}.{s["build"]}"', txt)
        txt = re.sub(r'application/product_version="[^"]*"', f'application/product_version="{s["version"]}.{s["build"]}"', txt)
        ep.write_text(txt)
        changed.append("export_presets.cfg")
    for xc in sorted(r.glob("*.xcconfig")) + sorted(r.glob("Config/*.xcconfig")):  # native Xcode projects
        txt = xc.read_text()
        new = re.sub(r"(?m)^(MARKETING_VERSION\s*=\s*).*$", rf"\g<1>{s['version']}", txt)
        new = re.sub(r"(?m)^(CURRENT_PROJECT_VERSION\s*=\s*).*$", rf"\g<1>{s['build']}", new)
        if new != txt:
            xc.write_text(new)
            changed.append(str(xc.relative_to(r)))
    print(f"stamped {s['version']} b{s['build']} -> {', '.join(changed) or 'nothing'}")


def resolve_script(name, r):
    dirs = ([r / "tools"] if r else []) + [TOOLKIT / "scripts"]  # project tools override toolkit scripts
    for d in dirs:
        for cand in (name, name + ".sh", name + ".py"):
            p = d / cand
            if p.is_file():
                return p
    die(f"no script '{name}' (see gs tools)")


def cmd_run(a):
    if not a:
        die("run SCRIPT [args]")
    p = resolve_script(a[0], find_root())
    interp = {".py": [sys.executable], ".sh": ["bash"]}.get(p.suffix, [])
    env = dict(os.environ, GS_TOOLKIT=str(TOOLKIT))
    sys.exit(subprocess.call(interp + [str(p)] + a[1:], env=env))


def first_doc_line(p):
    for line in p.read_text(errors="ignore").splitlines()[1:6]:
        line = line.strip().lstrip("#").strip().strip('"')
        if line:
            return line
    return ""


def cmd_tools():
    for p in sorted((TOOLKIT / "scripts").iterdir()):
        if p.is_file() and not p.name.startswith(("_", ".")) and p.name != "gstate.py":
            print(f"{p.stem}: {first_doc_line(p)}")
    r = find_root()
    idx = r / "tools" / "INDEX.md" if r else None
    if idx and idx.exists():
        print("-- project tools/ --")
        print("\n".join(l for l in idx.read_text().splitlines() if l.startswith("-")))


def cmd_portfolio():
    reg = jload(HOME / "registry.json", {"projects": {}})["projects"]
    if not reg:
        print("no projects registered")
        return
    for slug, p in sorted(reg.items(), key=lambda kv: kv[1].get("updated", ""), reverse=True):
        path = pathlib.Path(p["path"])
        if not (path / ".game" / "state.json").exists():
            print(f"{slug}: MISSING at {path}")
            continue
        try:
            s = load(path)
        except Unreadable as e:
            print(f"{slug}: BROKEN {e}")
            continue
        ot = open_tasks(s)
        top = fmt_task(ot[0], 40) if ot else "-"
        blk = f" | {len(s['blockers'])} blocker(s)" if s["blockers"] else ""
        print(f"{s['name']} | {s['phase']} | {len(ot)} open{blk} | next {top} | {s['updated']} | {path}")


def cmd_config(a):
    f = HOME / "config.json"
    cfg = read_json(f) if f.exists() else {}
    if not a:
        print(json.dumps(cfg, indent=1))
    elif len(a) == 1:
        print(cfg.get(a[0], ""))
    else:
        cfg[a[0]] = parse_val(" ".join(a[1:]))
        HOME.mkdir(parents=True, exist_ok=True)
        f.write_text(json.dumps(cfg, indent=1))
        print(f"{a[0]} set")


def cmd_hook():
    """SessionStart hook: inject toolkit path + project brief (cheap, ~10 lines).
    Invoked as a hook (JSON event on stdin) it answers with the hookSpecificOutput envelope that both
    Codex (required) and Claude Code (supported) accept; run by hand it prints plain text."""
    event = {}
    try:
        if not sys.stdin.isatty():
            event = json.loads(sys.stdin.read() or "{}")
    except (ValueError, OSError):
        pass
    write_pointer()
    lines = [f"[game-studio] toolkit={TOOLKIT}"]
    r = find_root(event.get("cwd"))
    if r:
        try:
            (r / ".game" / ".toolkit").write_text(str(TOOLKIT))
        except OSError:
            pass
        try:
            lines += [brief(r, load(r)), "[game-studio] State CLI: .game/gs (help: .game/gs help). Continue with the `next` skill."]
        except Unreadable as e:
            lines.append(f"[game-studio] {e}")
    text = "\n".join(lines)
    if event.get("hook_event_name") == "SessionStart":
        print(json.dumps({"hookSpecificOutput": {"hookEventName": "SessionStart", "additionalContext": text}}))
    else:
        print(text)


def write_pointer():
    """Record the toolkit location so any runtime (Claude Code, Codex) can find the scripts."""
    try:
        HOME.mkdir(parents=True, exist_ok=True)
        p = HOME / "toolkit"
        if not p.exists() or p.read_text().strip() != str(TOOLKIT):
            p.write_text(str(TOOLKIT))
    except OSError:
        pass


def cmd_learn(a):
    if not a:
        die('learn "lesson"')
    r = find_root()
    tag = load(r)["slug"] if r else "general"
    HOME.mkdir(parents=True, exist_ok=True)
    with open(HOME / "learnings.md", "a") as f:
        f.write(f"- {now()[:10]} [{tag}] {' '.join(a)}\n")
    print("learned")


def cmd_learnings(a):
    lines = tail(HOME / "learnings.md", 10_000)
    terms = [t.lower() for t in a]
    hits = [ln for ln in lines if all(t in ln.lower() for t in terms)]
    print("\n".join(hits[-30:]) or "no learnings" + (f" matching {' '.join(a)}" if a else ""))


def main(a):
    cmd = a.pop(0) if a else "brief"
    simple = {"help": lambda: print(HELP), "-h": lambda: print(HELP), "--help": lambda: print(HELP),
              "hook": cmd_hook, "portfolio": cmd_portfolio, "tools": cmd_tools, "root": lambda: print(TOOLKIT)}
    if cmd in simple:
        return simple[cmd]()
    if cmd == "init":
        return cmd_init(a)
    if cmd == "run":
        return cmd_run(a)
    if cmd == "config":
        return cmd_config(a)
    if cmd == "learn":
        return cmd_learn(a)
    if cmd == "learnings":
        return cmd_learnings(a)
    r = need_root()
    lock = open(r / ".game" / ".lock", "w")  # serialise parallel agents / tools writing state
    fcntl.flock(lock, fcntl.LOCK_EX)
    s = load(r)
    if cmd == "brief":
        print(brief(r, s, flag(a, "--full")))
    elif cmd == "task":
        cmd_task(r, s, a)
    elif cmd == "phase":
        cmd_phase(r, s, a)
    elif cmd == "decide":
        s["decisions"].append({"date": now()[:10], "text": " ".join(a)})
        save(r, s)
        append_log(r, "decided: " + " ".join(a))
        print("recorded")
    elif cmd == "log":
        append_log(r, " ".join(a))
        save(r, s)
        print("logged")
    elif cmd == "block":
        s["blockers"].append(" ".join(a))
        save(r, s)
        print(f"blocker {len(s['blockers'])}")
    elif cmd == "unblock":
        s["blockers"] = [] if a == ["all"] else [b for i, b in enumerate(s["blockers"]) if str(i + 1) not in a]
        save(r, s)
        print(f"{len(s['blockers'])} blocker(s) left")
    elif cmd == "get":
        v = get_path(s, a[0]) if a else s
        print(v if isinstance(v, str) else json.dumps(v, indent=1) if v is not None else "")
    elif cmd == "set":
        if len(a) < 2:
            die("set KEY.PATH VALUE")
        text = " ".join(a[1:])
        val = version_of(text.strip('"')) if a[0] == "version" else parse_val(text)  # version 1.10 is not the number 1.1
        if a[0] == "phase" and val not in PHASES:
            die(f"phase must be one of {','.join(PHASES)}")
        set_path(s, a[0], val)
        save(r, s)
        print(f"{a[0]} set")
    elif cmd == "resume":
        if a == ["clear"]:
            s.pop("resume", None)
        else:
            task = a.pop(0).upper() if a and re.fullmatch(r"[Tt]\d+", a[0]) else None
            if not a:
                die('resume [T<n>] "where I am / next step / files"')
            s["resume"] = {"text": " ".join(a), "at": now(), **({"task": task} if task else {})}
        save(r, s)
        print("resume note " + ("cleared" if "resume" not in s else "saved"))
    elif cmd == "version":
        cmd_version(r, s, a)
    elif cmd == "stamp":
        cmd_stamp(r, s)
    else:
        die(f"unknown command {cmd}; try gs help")


if __name__ == "__main__":
    main(sys.argv[1:])
