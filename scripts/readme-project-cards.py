#!/usr/bin/env python3
"""Refresh the compact project links at the end of README.md."""
from pathlib import Path
import sys
from xml.etree import ElementTree

from readme_panels import emit, ink_picture, ink_row, svg

README = Path(__file__).resolve().parents[1] / "README.md"
PROJECTS = [
    ("session-recall", "Session Recall", 101),
    ("flora", "flora", 35),
    ("harness-link", "Harness Link", 97),
    ("whycode", "whycode", 64),
]
MARKER = "<!-- Related projects -->"


def project_heading():
    caption = "You might also like"
    logo = README.parent / "Resources/UsefulLinkIcons/github.svg"
    mark = ElementTree.parse(logo).find("{*}path").attrib["d"]
    emit("related-projects", svg(310, 40, f"""
<g fill="var(--accent)" opacity=".5">
  <path d="M0 20Q20 19 38 20Q20 21 0 20Z"/>
  <path d="M272 20Q290 19 310 20Q290 21 272 20Z"/>
</g>
<g fill="var(--title)">
  <path transform="translate(54 9) scale(.9167)" d="{mark}"/>
  <text x="86" y="27" font-size="20" textLength="170" lengthAdjust="spacingAndGlyphs"
        style="font-family:Georgia,'Times New Roman',serif">{caption}</text>
</g>"""))
    return ink_picture("related-projects", f"{caption} on GitHub")


def main():
    current = README.read_text()
    intro, marker, footer = current.partition(MARKER)
    if not marker or not footer.startswith('\n<p align="center">'):
        raise SystemExit("Missing related projects marker in README.md")
    _, closing, remainder = footer.partition("</p>")
    if not closing:
        raise SystemExit("Missing end of related projects list")
    links = ink_row([(slug, f"https://github.com/AbsoluteMode/{slug}", title, width)
                     for slug, title, width in PROJECTS])
    updated = f'{intro}{marker}\n<p align="center">\n  {project_heading()}<br>\n  {links}\n{closing}{remainder}'
    if "--check" in sys.argv:
        if updated != current:
            raise SystemExit("Run python3 scripts/readme-project-cards.py to refresh the project links.")
    else:
        README.write_text(updated)


if __name__ == "__main__":
    main()
