#!/usr/bin/env python3
"""The speed of a pull request's checks, as Markdown for the Actions job
summary (ADR 0037). Reads what GitHub's API says about this run's jobs and
about every workflow run on the same commit, plus what the ISO E2E jobs
measured themselves; prints the tables. Writes nothing anywhere else: no
comment, no file.

  speed-summary.py --jobs JOBS.json --runs RUNS.json [--run-id ID]
                   [--timings TIMINGS.tsv] [--iso-bytes N]
                   [--compression NAME] [--installed-seconds N]
                   [--login-shell-ms N] [--now ISO8601]

JOBS.json   GET /repos/O/R/actions/runs/ID/jobs (this run)
RUNS.json   GET /repos/O/R/actions/runs?head_sha=SHA (every workflow run)
TIMINGS.tsv tests/e2e/iso-x86_64.sh's VM seconds: NAME, SECONDS, ended|timeout
N (login)   milliseconds from the login to the shell's layers on boot 1
            (tests/e2e/iso-guest.sh, E2E-TIME login-to-shell-layers)
"""

import argparse
import datetime as dt
import json
import sys


def when(s):
    if not s:
        return None
    return dt.datetime.fromisoformat(s.replace("Z", "+00:00"))


def mmss(seconds):
    seconds = int(round(seconds))
    return f"{seconds // 60}:{seconds % 60:02d}"


def table(head, rows):
    out = ["| " + " | ".join(head) + " |", "|" + "---|" * len(head)]
    out += ["| " + " | ".join(str(c) for c in r) + " |" for r in rows]
    return out


def jobs_part(jobs, now):
    started = [when(j.get("started_at")) for j in jobs if j.get("started_at")]
    if not started:
        return ["No job has started yet."], None
    t0 = min(started)
    rows, ends = [], []
    for j in sorted(jobs, key=lambda j: (j.get("started_at") or "", j.get("name", ""))):
        s, c = when(j.get("started_at")), when(j.get("completed_at"))
        if s is None:
            rows.append([j["name"], "", "", j.get("conclusion") or j.get("status", "")])
            continue
        if j.get("status") == "completed" and c is not None:
            wall, result = (c - s).total_seconds(), j.get("conclusion") or ""
            ends.append(c)
        else:
            wall, result = (now - s).total_seconds(), "running"
        rows.append([j["name"], mmss(wall), "+" + mmss((s - t0).total_seconds()), result])
    out = ["### Jobs of this run", ""] + table(["Job", "Wall (m:ss)", "Started at", "Result"], rows)
    end = max(ends) if ends else now
    out += ["", f"This run so far: **{mmss((end - t0).total_seconds())}** from its first job's start."]
    return out, t0


def runs_part(runs, run_id, now):
    rows, starts, ends, running = [], [], [], False
    for r in sorted(runs, key=lambda r: r.get("name", "")):
        s = when(r.get("run_started_at") or r.get("created_at"))
        if s is None:
            continue
        starts.append(s)
        done = r.get("status") == "completed"
        e = when(r.get("updated_at")) if done else now
        if str(r.get("id")) == str(run_id):
            done, e = False, now
        running |= not done
        ends.append(e)
        rows.append([r.get("name", ""), mmss((e - s).total_seconds()),
                     (r.get("conclusion") or "") if done else "running (this summary)" if str(r.get("id")) == str(run_id) else "running"])
    if not rows:
        return []
    whole = (max(ends) - min(starts)).total_seconds()
    out = ["### Every workflow on this commit", ""] + table(["Workflow", "Wall (m:ss)", "Result"], rows)
    out += ["", f"Whole pull request: **{mmss(whole)}**" + (" so far (still running)" if running else "") + "."]
    return out


def timings_part(path, installed, login_ms=""):
    rows, chains = [], {"canary": 0, "kernel": 0}
    with open(path) as f:
        for line in f:
            parts = line.rstrip("\n").split("\t")
            if len(parts) != 3 or not parts[1].isdigit():
                continue
            name, secs, end = parts[0], int(parts[1]), parts[2]
            rows.append([name, secs, end])
            if name.startswith("kernel-boot"):
                chains["kernel"] += secs
            elif name.startswith("boot"):
                chains["canary"] += secs
    if not rows:
        return []
    out = ["### Install and boots (VM seconds, tests/e2e/iso-x86_64.sh)", ""]
    out += table(["VM", "Seconds", "Ended"], rows)
    out += ["", f"Canary chain {chains['canary']} s, kernel chain {chains['kernel']} s, side by side."]
    if installed:
        out.append(f"The installer itself: {installed} s (its own count, after the cut-off install).")
    if str(login_ms).isdigit():
        out.append(f"Login to the shell's layers on boot 1: {int(login_ms)} ms "
                   "(logind's session of the user to the island and the rail in hyprctl layers).")
    return out


def main(argv=None):
    p = argparse.ArgumentParser()
    p.add_argument("--jobs", required=True)
    p.add_argument("--runs", required=True)
    p.add_argument("--run-id", default="")
    p.add_argument("--timings")
    p.add_argument("--iso-bytes", type=int)
    p.add_argument("--compression", default="")
    p.add_argument("--installed-seconds", default="")
    p.add_argument("--login-shell-ms", default="")
    p.add_argument("--now")
    a = p.parse_args(argv)
    now = when(a.now) if a.now else dt.datetime.now(dt.timezone.utc)
    jobs = json.load(open(a.jobs)).get("jobs", [])
    runs = json.load(open(a.runs)).get("workflow_runs", [])

    out = ["## Speed of the checks", ""]
    part, _ = jobs_part(jobs, now)
    out += part + [""]
    if a.iso_bytes:
        out += [f"ISO under test: **{a.iso_bytes / 2**20:.0f} MiB** ({a.iso_bytes} bytes), "
                f"{a.compression or 'unknown'} compression (ADR 0037).", ""]
    if a.timings:
        try:
            part = timings_part(a.timings, a.installed_seconds, a.login_shell_ms)
        except OSError:
            part = ["The install job left no timings."]
        out += part + [""]
    out += runs_part(runs, a.run_id, now)
    print("\n".join(out).rstrip() + "\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
