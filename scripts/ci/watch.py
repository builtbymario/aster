#!/usr/bin/env python3
"""Waits for the GitHub Actions run of a commit and prints only what matters.

usage: watch.py <sha> [--job NAME] [--out DIR] [--timeout SECONDS]
Saves each job's log and any embedded screenshots (SHOT-BEGIN name ... SHOT-END) in DIR.
"""
import argparse, base64, json, os, re, subprocess, sys, time

REPO = os.environ.get("ASTER_REPO", "builtbymario/aster")

def api(path, raw=False):
    r = subprocess.run(["gh", "api", f"repos/{REPO}/{path}"], capture_output=True)
    if r.returncode: return None
    return r.stdout.decode("utf-8", "replace") if raw else json.loads(r.stdout)

p = argparse.ArgumentParser()
p.add_argument("sha"); p.add_argument("--job"); p.add_argument("--out", default="ci-out"); p.add_argument("--timeout", type=int, default=1200)
a = p.parse_args(); os.makedirs(a.out, exist_ok=True)
end = time.time() + a.timeout; done = {}; failed = False
while time.time() < end:
    runs = (api(f"actions/runs?head_sha={a.sha}&per_page=10") or {}).get("workflow_runs", [])
    jobs = [j for r in runs for j in (api(f"actions/runs/{r['id']}/jobs") or {}).get("jobs", []) if not a.job or a.job in j["name"]]
    for j in jobs:
        if j["status"] != "completed" or j["id"] in done: continue
        log = api(f"actions/jobs/{j['id']}/logs", raw=True)
        if log is None: continue
        done[j["id"]] = j["conclusion"]; failed |= j["conclusion"] != "success"
        lines = [re.sub(r"^\S+Z ", "", l) for l in log.splitlines()]
        name = re.sub(r"\W+", "-", j["name"]); shot, buf, text = None, [], []
        for l in lines:
            m = re.match(r"SHOT-BEGIN ?(\S*)$", l.strip())
            if m: shot, buf = m.group(1) or "shot", []; continue
            if l.strip() == "SHOT-END" and shot:
                try: open(os.path.join(a.out, shot + ".jpg"), "wb").write(base64.b64decode("".join(buf)))
                except Exception as e: text.append(f"bad shot {shot}: {e}")
                shot = None; continue
            (buf if shot else text).append(l)
        open(os.path.join(a.out, name + ".log"), "w").write("\n".join(text))
        errors = list(dict.fromkeys(l for l in text if re.search(r"(error:|##\[error\]|XCTAssert.*failed|✘|: fatal|Fatal error)", l)))
        print(f"== {j['name']}: {j['conclusion']} ({os.path.join(a.out, name + '.log')})"); print("\n".join(errors[:80])[:12000], flush=True)
    if jobs and len(done) == len(jobs) and all(r["status"] == "completed" for r in runs): break
    time.sleep(8)
else: print("timeout"); sys.exit(3)
sys.exit(1 if failed else 0)
