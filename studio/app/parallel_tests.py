#!/usr/bin/env python3
"""Runs a package's XCTest classes in several processes side by side: what `swift test` cannot, since it locks the build folder.

Usage: parallel_tests.py LOG [--scratch-path DIR] [--filter TEXT] [--jobs N]    (in the package's folder; builds nothing by itself)

`swift build --build-tests` comes first. Classes are spread by how long they took the last time, the longest first; the tests of a class that would
hold up its part are spread one by one. Every part gets a home of its own below $GAME_STUDIO_HOME. LOG holds the output of all parts, one after the other. Prints the failed tests and one line at the end.
"""
import json, os, re, subprocess, sys, tempfile, time

def runner():
    """The command that runs a test bundle, and what its environment needs. Tests that a toolchain from swift.org built are linked to that toolchain's own
    libTesting: `swift test` knows where it is, xctest does not. xctest is started directly then, because xcrun drops DYLD_*, like every program of macOS."""
    told = subprocess.run(["swift", "-print-target-info"], capture_output=True, text=True).stdout
    try: testing = os.path.join(json.loads(told)["paths"]["runtimeResourcePath"], "macosx", "testing")
    except (ValueError, KeyError, TypeError): testing = ""
    if not os.path.isdir(testing): return ["xcrun", "xctest"], {}
    xctest = subprocess.run(["xcrun", "--find", "xctest"], capture_output=True, text=True).stdout.strip()
    return [xctest], {"DYLD_LIBRARY_PATH": ":".join(filter(None, [testing, os.environ.get("DYLD_LIBRARY_PATH")]))}

def main():
    args = sys.argv[1:]
    def opt(name, default=None):
        if name in args:
            i = args.index(name); value = args[i + 1]; del args[i:i + 2]; return value
        return default
    scratch, wanted = opt("--scratch-path"), opt("--filter")
    jobs = int(opt("--jobs") or max(2, (os.cpu_count() or 4) - 2))         # two cores stay free for whoever works on this Mac
    log = args[0]
    where = ["--scratch-path", scratch] if scratch else []
    listed = subprocess.run(["swift", "test", "list", "--skip-build", *where], capture_output=True, text=True)
    tests = {}                                              # class: its tests
    for line in listed.stdout.splitlines():
        m = re.fullmatch(r"(\w+\.\w+)/(\w+)(\(\))?", line.strip())
        if m and (not wanted or re.search(wanted, line)): tests.setdefault(m[1], []).append(m[2])
    if not tests: sys.exit("FAIL: no tests found: " + (listed.stderr.strip()[-300:] or "is the package built? swift build --build-tests"))
    products = subprocess.run(["swift", "build", "--show-bin-path", *where], capture_output=True, text=True).stdout.strip()
    bundles = [f for f in os.listdir(products) if f.endswith(".xctest")]
    if len(bundles) != 1: sys.exit(f"FAIL: {len(bundles)} test bundles in {products}")
    times = os.path.join(products, "test-times.json")
    try: took = json.load(open(times))
    except (OSError, ValueError): took = {}
    cost = lambda c, t: took.get(f"{c}/{t}", 0.6)
    whole = {c: sum(cost(c, t) for t in ts) for c, ts in tests.items()}
    long = sum(whole.values()) / jobs / 4
    units = [(whole[c], c) for c in tests if whole[c] <= long] + [(cost(c, t), f"{c}/{t}") for c in tests if whole[c] > long for t in tests[c]]
    parts = [[0.0, []] for _ in range(min(jobs, len(units)))]
    for seconds, unit in sorted(units, reverse=True):
        p = min(parts, key=lambda p: p[0]); p[0] += seconds; p[1].append(unit)
    pieces = tempfile.mkdtemp()                             # each run has its own: two of them can go on at the same time
    home, began, running = os.environ.get("GAME_STUDIO_HOME"), time.time(), []
    xctest, needs = runner()
    for i, (_, units) in enumerate(parts):
        env = dict(os.environ, **needs)
        if home: env["GAME_STUDIO_HOME"] = os.path.join(home, f"part{i}"); os.makedirs(env["GAME_STUDIO_HOME"], exist_ok=True)
        out = open(f"{pieces}/{i}", "w")
        running.append((subprocess.Popen([*xctest, "-XCTest", ",".join(units), os.path.join(products, bundles[0])], stdout=out, stderr=subprocess.STDOUT, env=env), out))
    codes = [p.wait() for p, _ in running]
    passed = failed = skipped = 0; bad = []; unfinished = []; refused = None
    missing = {f"{c}/{t}" for c, ts in tests.items() for t in ts}
    with open(log, "a") as all_parts:
        for i, (_, out) in enumerate(running):
            out.close(); text = open(f"{pieces}/{i}", errors="replace").read(); os.remove(f"{pieces}/{i}"); all_parts.write(text)
            done = dict((m[1] + "/" + m[2], (m[3], float(m[4]))) for m in re.finditer(r"^Test Case '-\[(\S+) (\w+)\]' (passed|failed|skipped) \(([\d.]+) seconds", text, re.M))
            took.update({t: seconds for t, (_, seconds) in done.items()})
            missing -= set(done)
            passed += sum(r == "passed" for r, _ in done.values()); skipped += sum(r == "skipped" for r, _ in done.values()); failed += sum(r == "failed" for r, _ in done.values())
            bad += re.findall(r"^(?:.*/)?(Tests/.*: error: .*)$", text, re.M)
            bad += re.findall(r"^.*?(\S+\.swift:\d+: (?:Fatal error|Assertion failed|Precondition failed).*)$", text, re.M)
            refused = refused or re.search(r"Library not loaded: .*", text) or re.search(r"The bundle .* be loaded.*", text)
            begun = re.findall(r"^Test Case '-\[(\S+) (\w+)\]' started", text, re.M)
            unfinished += [f"{c}/{t}" for c, t in begun if f"{c}/{t}" not in done]
    os.rmdir(pieces)
    json.dump(took, open(times, "w"))
    said = bad + [f"{u} did not end" for u in unfinished] + [f"{m} did not run" for m in sorted(missing - set(unfinished))]
    if refused and not (passed or failed): said = ["the tests could not be loaded: " + refused[0]]
    for b in said[:18]: print("  " + b[:300])
    ok = not any(codes) and not failed and not missing and passed
    print(f"{'OK' if ok else 'FAIL'}: {passed} tests passed" + (f", {skipped} skipped" if skipped else "") + ("" if ok else f", {failed} failed, {len(missing)} not run") + f" in {time.time() - began:.0f} s, {len(parts)} parts")
    sys.exit(0 if ok else 1)

main()
