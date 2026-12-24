#!/usr/bin/env python3
"""Builds docs/privacy.html from the policy in Fauna/Views/Focus/PrivacyPolicyView.swift.

The App Store needs the privacy policy both inside the app and at a web address. The app's
text is the source; run this after changing it, then copy docs/privacy.html to privacy/index.html
in the website's repository (creaturelyapp/creaturelyapp.github.io). `--check` exits with an error if the HTML is out of date.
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


# Addresses named in the policy, which are links on the web page. The longest come first.
LINKS = {
    "foundation.wikimedia.org/wiki/Policy:Privacy_policy": "https://foundation.wikimedia.org/wiki/Policy:Privacy_policy",
    "jsdelivr.com/terms/privacy-policy": "https://www.jsdelivr.com/terms/privacy-policy",
    "creaturelyapp.github.io/privacy": "https://creaturelyapp.github.io/privacy/",
    "creaturelyapp@gmail.com": "mailto:creaturelyapp@gmail.com",
    "apple.com/legal/privacy": "https://www.apple.com/legal/privacy/",
}


def linked(paragraph: str) -> str:
    names = "|".join(re.escape(html.escape(n)) for n in LINKS)
    return re.sub(names, lambda m: f'<a href="{LINKS[m.group(0)]}">{m.group(0)}</a>', html.escape(paragraph))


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
        f"<h2>{html.escape(title)}</h2>\n" + "\n".join(f"<p>{linked(p)}</p>" for p in paragraphs)
        for title, paragraphs in parts)
    return f"""<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Creaturely privacy policy</title>
<meta name="description" content="What the Creaturely app keeps on your iPhone, and the services it downloads from.">
<link rel="icon" href="/icon.png">
<link rel="stylesheet" href="/style.css">
</head>
<body>
<main>
<p class="home"><a href="/"><img src="/icon.png" alt="" width="32" height="32"> Creaturely</a></p>
<h1>Privacy policy</h1>
<p class="muted">Last updated {html.escape(updated)}</p>
{body}
<footer><a href="/">Home</a> <a href="/support/">Support</a></footer>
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
