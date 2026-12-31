#!/usr/bin/env python3
"""Waits for the GitHub Actions run of a commit and prints only what matters.

usage: watch.py <sha> [--job NAME] [--out DIR] [--timeout SECONDS]
Saves each job's log and any embedded screenshots (SHOT-BEGIN name ... SHOT-END) in DIR.
Only the newest waiting commit of a branch is checked: when a later one takes its place, this follows it.
"""
import argparse, base64, json, os, re, subprocess, sys, time

REPO = os.environ.get("ASTER_REPO", "builtbymario/aster")

def api(path, raw=False):
    r = subprocess.run(["gh", "api", f"repos/{REPO}/{path}"], capture_output=True)
    if r.returncode: return None
    return r.stdout.decode("utf-8", "replace") if raw else json.loads(r.stdout)

def replacement(sha, branch):
    """The newest run of the branch that contains `sha` and was not itself replaced."""
    for r in (api(f"actions/runs?branch={branch}&event=push&per_page=20") or {}).get("workflow_runs", []):
        if r["conclusion"] == "cancelled" or r["head_sha"] == sha: continue
        if subprocess.run(["git", "merge-base", "--is-ancestor", sha, r["head_sha"]], capture_output=True).returncode == 0: return r["head_sha"]

p = argparse.ArgumentParser()
p.add_argument("sha"); p.add_argument("--job"); p.add_argument("--out", default="ci-out"); p.add_argument("--timeout", type=int, default=1200)
a = p.parse_args(); os.makedirs(a.out, exist_ok=True)
end = time.time() + a.timeout; done = {}; failed = False
while time.time() < end:
    runs = (api(f"actions/runs?head_sha={a.sha}&per_page=10") or {}).get("workflow_runs", [])
    if runs and all(r["conclusion"] == "cancelled" for r in runs) and (newer := replacement(a.sha, runs[0]["head_branch"])):
        print(f"{a.sha[:7]} was replaced by {newer[:7]}", flush=True); a.sha = newer; continue
    jobs = [j for r in runs for j in (api(f"actions/runs/{r['id']}/jobs") or {}).get("jobs", []) if not a.job or a.job in j["name"]]
    for j in jobs:
        if j["status"] != "completed" or j["id"] in done: continue
        log = api(f"actions/jobs/{j['id']}/logs", raw=True)
        if log is None:
            # A cancelled job may leave no log: there is nothing more to wait for.
            if j["conclusion"] == "cancelled": done[j["id"]] = "cancelled"; print(f"== {j['name']}: cancelled", flush=True)
            continue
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
