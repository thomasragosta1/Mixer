#!/usr/bin/env python3
"""Runs one group of app tests as a GitHub run of its own (used by .github/workflows/fauna-tests.yml).

GitHub cancels a job that has waited about 15 minutes for a Mac, and a job can only be restarted
once its whole run has ended. In a run of its own, a dropped group goes back in the queue at once,
whatever the others are doing. Ends with an error if the group fails, is stopped, or still has no
Mac at the deadline.

    run_test_group.py GROUP
"""
import json
import os
import pathlib
import subprocess
import sys
import time

REPO = os.environ["GITHUB_REPOSITORY"]
WORKFLOW = "fauna-tests.yml"
POLL = float(os.environ.get("POLL_SECONDS", 45))
# Under the six hours GitHub allows a job, so that this script can still say what happened.
DEADLINE = time.monotonic() + float(os.environ.get("DEADLINE_HOURS", 5.5)) * 3600
MAX_ERRORS = 20  # in a row: about a quarter of an hour without an answer from GitHub


class APIError(Exception):
    pass


def api(path, *args):
    r = subprocess.run(["gh", "api", "-H", "X-GitHub-Api-Version: 2026-03-10", f"repos/{REPO}/actions/{path}", *args],
                       capture_output=True, text=True)
    if r.returncode:
        raise APIError(r.stderr.strip() or f"gh ended with {r.returncode}")
    return json.loads(r.stdout) if r.stdout.strip() else {}


def say(text):
    print(time.strftime("%H:%M:%S", time.gmtime()), text, flush=True)


def start(group):
    for wait in (5, 15, 45, 120, None):
        try:
            # The commit goes along: the branch may have moved on by the time the run begins.
            return api(f"workflows/{WORKFLOW}/dispatches", "-X", "POST", "-f", f"ref={os.environ['GITHUB_REF_NAME']}",
                       "-f", f"inputs[group]={group}", "-f", f"inputs[commit]={os.environ['COMMIT']}")["workflow_run_id"]
        except APIError as e:
            if wait is None:
                sys.exit(f"Could not start {group}: {e}")
            say(f"not started yet ({e})")
            time.sleep(wait)


def was_dropped(run_id, run):
    """No Mac came free: GitHub cancels the job before any step began and ends the run as a failure.
    A run that ends as cancelled was stopped, by somebody or by a newer run, and stays stopped."""
    if run["conclusion"] != "failure":
        return False
    jobs = [j for j in api(f"runs/{run_id}/jobs?filter=latest&per_page=100")["jobs"] if j["conclusion"] != "skipped"]
    return bool(jobs) and all(j["conclusion"] == "cancelled" and not j["steps"] for j in jobs)


def main(group):
    run_id = start(group)
    if "RUN_FILE" in os.environ:  # for the workflow's "Stop the group" step
        pathlib.Path(os.environ["RUN_FILE"]).write_text(str(run_id))
    print(f"::notice title={group}::https://github.com/{REPO}/actions/runs/{run_id}", flush=True)
    attempt, errors = 1, 0
    while time.monotonic() < DEADLINE:
        time.sleep(POLL)
        try:
            run = api(f"runs/{run_id}")
            # Right after a restart GitHub can still report the attempt before.
            if run["status"] == "completed" and run["run_attempt"] >= attempt:
                if not was_dropped(run_id, run):
                    say(f"{group}: {run['conclusion']}")
                    sys.exit(run["conclusion"] != "success")
                api(f"runs/{run_id}/rerun-failed-jobs", "-X", "POST")
                attempt = run["run_attempt"] + 1
                say(f"no Mac came free, back in the queue (try {attempt})")
            errors = 0
        except APIError as e:
            errors += 1
            say(f"no answer from GitHub ({e})")
            if errors >= MAX_ERRORS:
                sys.exit(f"Gave up asking about {group}, which goes on in its own run.")
    sys.exit(f"{group}: no result by the deadline (try {attempt}).")


if __name__ == "__main__":
    main(sys.argv[1])
