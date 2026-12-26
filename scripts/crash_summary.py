#!/usr/bin/env python3
"""How many crash reports testers shared from TestFlight, and for the newest
ones the app version and the kind of crash. Nothing else: the log this prints
to may be public, and the reports hold testers' comments, their devices and
the crash text. Read the reports themselves in App Store Connect → TestFlight
→ Feedback → Crashes, or in Xcode → Window → Organizer → Crashes."""
import json, os, re, sys
import asc

NEWEST = 5


def summary(log):
    """(version, exception type) from the text of a crash log, in either of
    Apple's formats. Only text that looks exactly like one is passed on."""
    version = exception = None
    try:
        # .ips: one line of JSON about the app, then the report as JSON.
        head, _, rest = log.partition("\n")
        about, report = json.loads(head), json.loads(rest)
        version = f"{about.get('app_version')} ({about.get('build_version')})"
        crash = report.get("exception") or {}
        exception = f"{crash.get('type')} ({crash.get('signal')})"
    except (ValueError, AttributeError):
        for line in log.splitlines():
            name, _, value = line.partition(":")
            if name.strip() == "Version" and version is None:
                version = value.strip()
            if name.strip() == "Exception Type" and exception is None:
                exception = value.strip()
    if not re.fullmatch(r"[0-9.]{1,20} \([0-9.]{1,20}\)", version or ""):
        version = None
    kind = re.match(r"EXC_[A-Z_]{1,40}( \(SIG[A-Z]{1,10}\))?", exception or "")
    return version, kind.group(0) if kind else None


def main():
    bundle = re.sub(r"\s", "", os.environ["BUNDLE_ID"])
    apps = asc.call("GET", "/v1/apps", **{"filter[bundleId]": bundle, "fields[apps]": "bundleId"})
    if not apps or not apps["data"]:
        print("::error::No App Store Connect app uses the BUNDLE_ID secret.")
        return 1
    # Only the build is asked for, so testers' details never leave Apple.
    found = asc.call("GET", f"/v1/apps/{apps['data'][0]['id']}/betaFeedbackCrashSubmissions", **{
        "sort": "-createdDate", "limit": NEWEST, "include": "build",
        "fields[betaFeedbackCrashSubmissions]": "build", "fields[builds]": "version",
    })
    if found is None:
        return 1
    crashes = found["data"]
    total = found.get("meta", {}).get("paging", {}).get("total", len(crashes))
    if not crashes:
        print("No crash reports shared from TestFlight yet.")
        return 0
    builds = {b["id"]: str(b["attributes"].get("version")) for b in found.get("included", []) if b["type"] == "builds"}
    print(f"Crash reports shared from TestFlight: {total}. The newest {len(crashes)}:")
    for number, crash in enumerate(crashes, 1):
        log = asc.call("GET", f"/v1/betaFeedbackCrashSubmissions/{crash['id']}/crashLog")
        text = ((log or {}).get("data") or {}).get("attributes", {}).get("logText") or ""
        version, kind = summary(text)
        build = ((crash.get("relationships", {}).get("build") or {}).get("data") or {}).get("id")
        app = f"version {version}" if version else f"build {builds.get(build, 'unknown')}"
        print(f"{number}. {app}: {kind or ('kind not recognized' if text else 'no crash log attached')}")
    print("Read them in App Store Connect → TestFlight → Feedback → Crashes, or Xcode → Window → Organizer → Crashes.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
