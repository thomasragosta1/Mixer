#!/usr/bin/env python3
"""Builds docs/privacy.html from the policy in Fauna/Views/Focus/PrivacyPolicyView.swift.

The App Store needs the privacy policy both inside the app and at a web address. The app's
text is the source; run this after changing it and publish docs/privacy.html at the address
given to App Store Connect. `--check` exits with an error if the HTML is out of date.
"""
import html
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
SWIFT = ROOT / "Fauna/Views/Focus/PrivacyPolicyView.swift"
OUT = ROOT / "docs/privacy.html"

STRING = r'"((?:[^"\\]|\\.)*)"'


def unescape(s: str) -> str:
    return s.encode().decode("unicode_escape").encode("latin-1").decode("utf-8")


def build() -> str:
    src = SWIFT.read_text()
    updated = re.search(r"lastUpdated = " + STRING, src).group(1)
    parts = []
    for m in re.finditer(r"Part\(title: " + STRING + r", paragraphs: \[(.*?)\]\)", src, re.S):
        paragraphs = [unescape(p) for p in re.findall(STRING, m.group(2))]
        parts.append((unescape(m.group(1)), paragraphs))
    if not parts:
        sys.exit("No policy sections found in " + str(SWIFT))
    body = "\n".join(
        f"<h2>{html.escape(title)}</h2>\n" + "\n".join(f"<p>{html.escape(p)}</p>" for p in paragraphs)
        for title, paragraphs in parts)
    return f"""<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Creaturely privacy policy</title>
<style>
:root {{ color-scheme: light dark; --ink: #1c1c1e; --muted: #6c6c70; --bg: #ffffff; }}
@media (prefers-color-scheme: dark) {{ :root {{ --ink: #f2f2f7; --muted: #aeaeb2; --bg: #000000; }} }}
body {{ margin: 0; background: var(--bg); color: var(--ink);
       font: 17px/1.55 -apple-system, BlinkMacSystemFont, "Helvetica Neue", Arial, sans-serif; }}
main {{ max-width: 640px; margin: 0 auto; padding: 48px 16px 64px; }}
h1 {{ font-size: 32px; line-height: 1.2; margin: 0 0 4px; }}
h2 {{ font-size: 20px; margin: 32px 0 8px; }}
p {{ margin: 0 0 12px; }}
.updated {{ color: var(--muted); font-size: 15px; margin-bottom: 24px; }}
</style>
</head>
<body>
<main>
<h1>Creaturely privacy policy</h1>
<p class="updated">Last updated {html.escape(updated)}</p>
{body}
</main>
</body>
</html>
"""


if __name__ == "__main__":
    text = build()
    if "--check" in sys.argv:
        if not OUT.exists() or OUT.read_text() != text:
            sys.exit("docs/privacy.html is out of date: run python3 scripts/privacy_html.py")
        print("Privacy policy HTML is up to date")
    else:
        OUT.write_text(text)
        print(f"Wrote {OUT.relative_to(ROOT)}")
