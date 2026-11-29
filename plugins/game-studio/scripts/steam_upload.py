#!/usr/bin/env python3
"""Generate Steam app/depot VDFs from state and upload via steamcmd. Usage: steam_upload [--branch beta] [--dry]"""
import os
import pathlib
import re
import subprocess
import sys

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import gstate  # noqa: E402

a = sys.argv[1:]
branch = gstate.opt(a, "--branch", "beta")
dry = gstate.flag(a, "--dry")
r = gstate.need_root()
s = gstate.load(r)
st = s.get("release", {}).get("steam", {})
app, depots = st.get("app_id"), st.get("depots", {})
if not app or not depots:
    gstate.die('set release.steam.app_id and release.steam.depots {"win":id,"mac":id,"linux":id} first')
if branch == "default":
    gstate.die("steamcmd cannot SetLive the default branch: upload to a beta branch, user promotes it in Steamworks")

base = r / "build" / "steam"
scripts = base / "scripts"
scripts.mkdir(parents=True, exist_ok=True)
lines = []
for os_name, depot in depots.items():
    content = base / os_name
    if not content.is_dir() or not any(content.iterdir()):
        gstate.die(f"empty {content}: put the {os_name} build there (mac: the unzipped, notarized .app)")
    (scripts / f"depot_{os_name}.vdf").write_text(
        f'"DepotBuild"\n{{\n\t"DepotID" "{depot}"\n\t"ContentRoot" "../{os_name}/"\n'
        '\t"FileMapping"\n\t{\n\t\t"LocalPath" "*"\n\t\t"DepotPath" "."\n\t\t"Recursive" "1"\n\t}\n'
        '\t"FileExclusion" "*.pdb"\n\t"FileExclusion" "steam_appid.txt"\n}\n')
    lines.append(f'\t\t"{depot}" "depot_{os_name}.vdf"')
desc = f"v{s['version']} b{s['build']}"
vdf = scripts / "app_build.vdf"
vdf.write_text(f'"AppBuild"\n{{\n\t"AppID" "{app}"\n\t"Desc" "{desc}"\n\t"BuildOutput" "../output/"\n'
               f'\t"ContentRoot" "../"\n\t"SetLive" "{branch}"\n\t"Depots"\n\t{{\n' + "\n".join(lines) + "\n\t}\n}\n")
user = os.environ.get("STEAM_BUILDER_USER")
cmd = ["steamcmd", "+login", user or "<STEAM_BUILDER_USER>", "+run_app_build", str(vdf), "+quit"]
if dry or not user:
    print(f"VDFs written to {scripts}\nrun: {' '.join(cmd)}" + ("" if user else "\n(set STEAM_BUILDER_USER; first login must be interactive for Steam Guard)"))
    sys.exit(0)
p = subprocess.run(cmd, capture_output=True, text=True)
out = p.stdout + p.stderr
keep = [ln for ln in out.splitlines() if re.search(r"ERROR|Error|FAILED|Successfully finished|BuildID|Steam Guard|password", ln)]
print("\n".join(dict.fromkeys(keep)) or out[-1500:])
m = re.search(r"BuildID (\d+)", out)
if p.returncode == 0 and m:
    subprocess.run([sys.executable, gstate.__file__, "set", "release.steam.last_build", f'"{m.group(1)} {desc} {branch}"'], cwd=r)
    print(f"STEAM UPLOAD OK build {m.group(1)} live on '{branch}'. User: Steamworks > SteamPipe > Builds to promote/release.")
else:
    sys.exit(1)
