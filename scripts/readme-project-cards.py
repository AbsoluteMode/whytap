#!/usr/bin/env python3
"""Refresh the WhyCode link at the end of README.md."""
from pathlib import Path
import sys
from xml.etree import ElementTree

from readme_panels import emit, ink_link, ink_picture, svg

README = Path(__file__).resolve().parents[1] / "README.md"
MARKER = "<!-- Related projects -->"


def project_link():
    caption = "You might also like"
    project = "WhyCode"
    logo = README.parent / "Resources/UsefulLinkIcons/github.svg"
    mark = ElementTree.parse(logo).find("{*}path").attrib["d"]
    emit("related-projects", svg(374, 46, f"""
<g fill="var(--accent)" opacity=".5">
  <path d="M0 23Q15 22 29 23Q15 24 0 23Z"/>
  <path d="M345 23Q359 22 374 23Q359 24 345 23Z"/>
</g>
<g fill="var(--title)">
  <path transform="translate(43 12) scale(.9167)" d="{mark}"/>
  <text x="75" y="30" font-size="20" textLength="170" lengthAdjust="spacingAndGlyphs"
        style="font-family:Georgia,'Times New Roman',serif">{caption}</text>
</g>
{ink_link(252, 30, project, 79, 20)}""", header=True))
    picture = ink_picture("related-projects", f"{caption} {project} on GitHub", header=True)
    return f'<a href="https://github.com/AbsoluteMode/whycode">{picture}</a>'


def main():
    current = README.read_text()
    intro, marker, footer = current.partition(MARKER)
    if not marker or not footer.startswith('\n<p align="center">'):
        raise SystemExit("Missing related projects marker in README.md")
    _, closing, remainder = footer.partition("</p>")
    if not closing:
        raise SystemExit("Missing end of related projects block")
    updated = f'{intro}{marker}\n<p align="center">\n  {project_link()}\n{closing}{remainder}'
    if "--check" in sys.argv:
        if updated != current:
            raise SystemExit("Run python3 scripts/readme-project-cards.py to refresh the WhyCode link.")
    else:
        from readme_text import with_text_readme
        README.write_text(with_text_readme(updated))


if __name__ == "__main__":
    main()
