#!/usr/bin/env python3
"""Writes what belongs beside a packaged app: checksums, the list of its parts, the note that installed copies look for, and the Homebrew cask.

Usage: release_files.py APP ZIP DMG [--repo OWNER/NAME] [--into DIR] [--official]

--official: the app is signed with a Developer ID and notarized. Only then there is an update.json: an installed app takes no other.
The files land beside ZIP: SHA256SUMS, NAME-VERSION.cdx.json (CycloneDX), NAME.rb, update.json.
"""
import hashlib, json, os, plistlib, sys

def digest(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""): h.update(block)
    return h.hexdigest()

def parts(app, name, version, repo):
    """What the app is made of, in the form that security scanners read. The Swift runtime and all frameworks come with macOS."""
    resources = os.path.join(app, "Contents", "Resources")
    def text(file):
        path = os.path.join(resources, file)
        return open(path, encoding="utf-8").read().strip() if os.path.exists(path) else ""
    made = lambda n, v, purl, **more: {"type": "library", "name": n, "version": v, "purl": purl, "licenses": [{"license": {"id": "MIT"}}], **more}
    pin = text("swilchain").split()                                       # "0.4.8 b2d17a9", or "local PATH COMMIT", whose path is nobody's business
    framework = pin[0] if len(pin) == 2 else "local"
    found = [made("swilchain-public", framework, "pkg:github/0123azhar/swilchain-public@" + framework, **({"properties": [{"name": "commit", "value": pin[-1]}]} if pin else {}))]
    model = os.path.join(resources, "embed", "info.json")
    if os.path.exists(model):
        about = json.load(open(model, encoding="utf-8"))
        found.append({"type": "machine-learning-model", "name": str(about.get("repo") or about.get("model") or "embedding model"), "version": str(about.get("revision") or "")})
    return {"bomFormat": "CycloneDX", "specVersion": "1.6", "version": 1,
            "metadata": {"component": {"type": "application", "bom-ref": "app", "name": name, "version": version, "purl": f"pkg:github/{repo}@v{version}",
                                       "licenses": [{"license": {"id": "MIT"}}], "properties": [{"name": "commit", "value": text("commit")}]}},
            "components": found}

def cask(name, version, sha, repo, bundle, minimum):
    names = {"14": "sonoma", "15": "sequoia", "26": "tahoe"}
    return f'''cask "{name.lower()}" do
  version "{version}"
  sha256 "{sha}"

  url "https://github.com/{repo}/releases/download/v#{{version}}/{name}-#{{version}}.dmg"
  name "{name}"
  desc "AI agents that build your app and have to prove that it works"
  homepage "https://github.com/{repo}"

  auto_updates true
  depends_on macos: ">= :{names.get(minimum.split(".")[0], "sonoma")}"

  app "{name}.app"
  binary "#{{appdir}}/{name}.app/Contents/MacOS/studio"

  uninstall launchctl: "com.gamestudio.chat",
            quit:      "{bundle}"

  # Apps, their history and settings. `brew uninstall` leaves them; `brew uninstall --zap` does not.
  zap trash: [
    "~/.game-studio",
    "~/Library/Preferences/{bundle}.plist",
    "~/Library/Saved Application State/{bundle}.savedState",
  ]
end
'''

def main(args):
    def opt(flag, default):
        if flag not in args: return default
        i = args.index(flag); value = args[i + 1]; del args[i:i + 2]; return value
    repo, into = opt("--repo", "0123azhar/azarga"), opt("--into", None)
    official = "--official" in args
    args = [a for a in args if a != "--official"]
    if len(args) != 3: sys.exit("FAIL: usage: release_files.py APP ZIP DMG [--repo OWNER/NAME] [--into DIR] [--official]")
    app, archive, image = args
    into = into or os.path.dirname(archive) or "."
    info = plistlib.load(open(os.path.join(app, "Contents", "Info.plist"), "rb"))
    name, version, minimum = info["CFBundleName"], info["CFBundleShortVersionString"], info["LSMinimumSystemVersion"]
    def write(file, content):
        with open(os.path.join(into, file), "w", encoding="utf-8") as f: f.write(content)
    bom = f"{name}-{version}.cdx.json"
    write(bom, json.dumps(parts(app, name, version, repo), indent=2) + "\n")
    write(f"{name.lower()}.rb", cask(name, version, digest(image), repo, info["CFBundleIdentifier"], minimum))
    if official:
        write("update.json", json.dumps({"version": version, "build": info["CFBundleVersion"], "minimum": minimum, "sha256": digest(archive), "size": os.path.getsize(archive),
                                         "url": f"https://github.com/{repo}/releases/download/v{version}/{os.path.basename(archive)}",
                                         "page": f"https://github.com/{repo}/releases/tag/v{version}"}, indent=2) + "\n")
    elif os.path.exists(os.path.join(into, "update.json")): os.remove(os.path.join(into, "update.json"))       # of an earlier build
    write("SHA256SUMS", "".join(f"{digest(p)}  {os.path.basename(p)}\n" for p in [image, archive, os.path.join(into, bom)]))
    print(f"OK: checksums, parts and cask of {name} {version}" + (", and the note for installed copies" if official else ""))

if __name__ == "__main__": main(sys.argv[1:])
