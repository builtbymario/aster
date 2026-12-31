#!/usr/bin/env python3
"""Waits for the GitHub Actions run of a commit and prints only what matters.

usage: watch.py <sha> [--job NAME] [--out DIR] [--timeout SECONDS]
Saves each job's log and any embedded screenshots (SHOT-BEGIN name ... SHOT-END) in DIR.
Each job has its own queue and only its newest waiting commit is checked: when a later one takes its
place, this follows it.
"""
import argparse, base64, json, os, re, subprocess, sys, time

REPO = os.environ.get("ASTER_REPO", "builtbymario/aster")

def api(path, raw=False):
    r = subprocess.run(["gh", "api", f"repos/{REPO}/{path}"], capture_output=True)
    if r.returncode: return None
    return r.stdout.decode("utf-8", "replace") if raw else json.loads(r.stdout)

def jobs(sha):
    """The branch of a commit and its jobs by name."""
    runs = (api(f"actions/runs?head_sha={sha}&event=push&per_page=5") or {}).get("workflow_runs", [])
    return (runs[0]["head_branch"] if runs else None), {j["name"]: j for r in runs for j in (api(f"actions/runs/{r['id']}/jobs") or {}).get("jobs", [])}

def replacement(sha, branch, name):
    """The newest commit of the branch that contains `sha` and whose job was not itself replaced."""
    for r in (api(f"actions/runs?branch={branch}&event=push&per_page=15") or {}).get("workflow_runs", []):
        newer = r["head_sha"]
        if newer == sha: return None
        if subprocess.run(["git", "merge-base", "--is-ancestor", sha, newer], capture_output=True).returncode: continue
        job = jobs(newer)[1].get(name)
        if not job or job["conclusion"] != "cancelled": return newer

p = argparse.ArgumentParser()
p.add_argument("sha"); p.add_argument("--job"); p.add_argument("--out", default="ci-out"); p.add_argument("--timeout", type=int, default=1200)
a = p.parse_args(); a.sha = subprocess.run(["git", "rev-parse", a.sha], capture_output=True, text=True, check=True).stdout.strip(); os.makedirs(a.out, exist_ok=True)
end = time.time() + a.timeout; targets = {}; done = set(); failed = False
while time.time() < end:
    seen = {sha: jobs(sha) for sha in {a.sha, *(t for n, t in targets.items() if n not in done)}}
    for name in seen[a.sha][1]:
        if not a.job or a.job in name: targets.setdefault(name, a.sha)
    for name, sha in targets.items():
        branch, found = seen.get(sha, (None, {})); j = found.get(name)
        if name in done or not j or j["status"] != "completed": continue
        if j["conclusion"] == "cancelled" and (newer := replacement(sha, branch, name)):
            print(f"{name}: {sha[:7]} was replaced by {newer[:7]}", flush=True); targets[name] = newer; continue
        log = api(f"actions/jobs/{j['id']}/logs", raw=True)
        # A cancelled job may leave no log.
        if log is None and j["conclusion"] != "cancelled": continue
        log = log or ""; done.add(name); failed |= j["conclusion"] != "success"
        lines = [re.sub(r"^\S+Z ", "", l) for l in log.splitlines()]
        shot, buf, text = None, [], []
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
        print(f"== {name} at {sha[:7]}: {j['conclusion']} ({os.path.join(a.out, name + '.log')})"); print("\n".join(errors[:80])[:12000], flush=True)
    if targets and len(done) == len(targets): break
    time.sleep(12)
else: print("timeout"); sys.exit(3)
sys.exit(1 if failed else 0)
