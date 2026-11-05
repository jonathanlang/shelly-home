#!/usr/bin/env python3
"""Build the Shelly Home website.

    python3 site/build.py                     # writes site/public/
    python3 site/build.py --fragment FILE     # also writes the page without
                                              # <html>/<head>, for a preview host

site/public/ is everything a web server needs: one index.html with fonts and
icons inlined, plus downloads/ with the current app zip from dist/. Version and
download size are read from mix.exs and the zip, so they can't go stale.
"""
import base64
import pathlib
import re
import shutil
import sys

SITE = pathlib.Path(__file__).resolve().parent
ROOT = SITE.parent
ZIP = ROOT / "dist" / "Shelly-Home-macos_arm.zip"
DESCRIPTION = (
    "Shelly Home is a Mac app that finds every Shelly on your network, shows firmware "
    "and settings side by side and changes them on many devices at once. No cloud, no account."
)
FACES = [
    ("D-DIN", 400, "D-DIN.woff2"),
    ("D-DIN", 700, "D-DIN-Bold.woff2"),
    ("D-DIN Condensed", 700, "D-DINCondensed-Bold.woff2"),
]


def b64(path):
    return base64.b64encode(path.read_bytes()).decode()


def font_faces():
    return "\n".join(
        f'@font-face {{ font-family: "{family}"; font-weight: {weight}; font-style: normal; '
        f"font-display: swap; src: url(data:font/woff2;base64,{b64(SITE / 'fonts' / name)}) format(\"woff2\"); }}"
        for family, weight, name in FACES
    )


def sprite():
    favicon = (ROOT / "priv/static/images/favicon.svg").read_text()
    logo = re.search(r"<svg[^>]*>(.*)</svg>", favicon, re.S).group(1).strip()
    icons = (SITE / "icons.svg").read_text()
    return icons.replace("</svg>", f'<symbol id="logo" viewBox="0 0 64 64">{logo}</symbol></svg>')


def fragment():
    version = re.search(r'@version "([^"]+)"', (ROOT / "mix.exs").read_text()).group(1)
    size = round(ZIP.stat().st_size / 1_000_000) if ZIP.exists() else "?"
    return (
        (SITE / "page.html")
        .read_text()
        .replace("/*@font-faces*/", font_faces())
        .replace("<!--@sprite-->", sprite())
        .replace("{{VERSION}}", version)
        .replace("{{SIZE}}", str(size))
    )


def document(page):
    page = re.sub(r'<meta name="claude:[^>]*>\n?', "", page)
    head, body = page.split("</style>", 1)
    icon = b64(ROOT / "priv/static/images/favicon.svg")
    return f"""<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="description" content="{DESCRIPTION}">
<meta property="og:title" content="Shelly Home">
<meta property="og:description" content="{DESCRIPTION}">
<link rel="icon" type="image/svg+xml" href="data:image/svg+xml;base64,{icon}">
{head}</style>
</head>
<body>
{body}
</body>
</html>
"""


def main():
    page = fragment()
    public = SITE / "public"
    (public / "downloads").mkdir(parents=True, exist_ok=True)
    (public / "index.html").write_text(document(page))
    if ZIP.exists():
        shutil.copy2(ZIP, public / "downloads" / ZIP.name)
    else:
        print("note: dist/ has no zip yet, the download button will stay disabled")
    print(f"wrote {public / 'index.html'} ({(public / 'index.html').stat().st_size // 1024} KB)")
    if "--fragment" in sys.argv:
        target = pathlib.Path(sys.argv[sys.argv.index("--fragment") + 1])
        target.write_text(page)
        print(f"wrote {target}")


if __name__ == "__main__":
    main()
