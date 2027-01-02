---
id: readme-tool-accordion-2026-11-20
type: decision
title: README feature cards and demos
summary: Each feature in the Edge README opens a card with six practical examples and a link to the demo or setup.
status: confirmed
tags: [readme, github, demos, documentation]
canonical_for: [readme-tool-demos]
verified_at: 2026-12-29
sources:
  - type: user-confirmed
    reference: The maintainer approved the illustrated preview with pen-and-ink icons and requested the English version.
    confirmed_at: 2026-12-29
  - type: user-confirmed
    reference: The maintainer approved the Agent card and requested the same format with examples specific to each of the other fourteen features.
    confirmed_at: 2026-12-29
  - type: user-confirmed
    reference: The maintainer requested one self-contained card per feature, with the explanation inside the card. Calendar should show multiple accounts together and Type Helper should reflect the latest typing corrections.
    confirmed_at: 2026-12-29
  - type: repository
    reference: scripts/readme_examples.py
    confirmed_at: 2026-12-29
  - type: user-confirmed
    reference: The maintainer chose a compact showcase with three illustrated features and twelve smaller cards, including Translate, Notify and Plugins.
    confirmed_at: 2026-12-28
  - type: user-confirmed
    reference: On 2026-11-20 the user asked for a click that changes the picture and shows only the selected tool, rejected the per-tool page grid as unsatisfactory, chose to try the accordion, then asked for full-width cards that open to the video only, a short description inside the card, no duplicate subtitle, a gap before the video and the section name Tools.
    confirmed_at: 2026-11-20
  - type: repository
    reference: scripts/readme-tool-cards.py
    confirmed_at: 2026-11-20
  - type: repository
    reference: README.md
    confirmed_at: 2026-11-20
related: []
---

## Edge release

All 15 features use native GitHub disclosures. Agent starts open. Each
summary names the feature and its purpose. Opening it reveals a short
introduction and six illustrated examples inside one linked card. The
examples use two columns on desktop and one on phones. Both layouts
share the same English copy and adapt to light and dark themes.
The link opens the matching demo on the new Edge homepage. Plugins goes
straight to the copyable installation instructions in the README.

Edit the English text and destinations in `STORIES` in
`scripts/readme-tool-cards.py`. Each example can use a line break, which
becomes a space in the accessible description. The layout lives in
`scripts/readme_examples.py`, the icons in `scripts/readme_ink.svg` and
the four custom header drawings in `scripts/readme_ink_art.py`.
Run `python3 scripts/readme-tool-cards.py` to regenerate the wide and phone
SVGs and README markup, then run it with `--check` to verify them.

The original accordion decision follows for reference.

## Context

The README needed a gallery of the ten tool demos where a click selects one
tool and shows only its video. GitHub renders README HTML through a sanitizer:
no CSS, no JavaScript, SVG images receive no pointer events. The earlier grid
(2×5 image tiles) switched by linking every tile to its own copy of the page
under `docs/demos/`, so each click left the README and reloaded.

## Decision

Each tool is a `<details name="tool-demo">` whose `<summary>` holds a card
image. GitHub keeps the `name` attribute (prefixed `user-content-`), so the
browser keeps only one of them open. The card is an SVG generated in four
variants, wide and phone, dark and light, chosen by `<picture>` media queries;
the image sits in a `<picture>`, which stops GitHub from wrapping it in a link
to the raw file. The wide card is two lines: the title with its short steps
beside it, then a one-line description; the phone card has the title and the
steps below it. On 2026-11-21 Maxim asked for lower rows with the steps moved
up and the description on one line, so the section takes less scrolling. Opening a
card shows only the motion video, 88% wide behind two em spaces so it sits
under the card, after an empty paragraph that gives 16 px of space.
`scripts/readme-tool-cards.py` generates the cards and the section.

The rows end at the right edge of the Plugins cards and the code blocks
(Maxim, 2026-11-21: the rows were narrower than the blocks below them). A row
follows the summary's 17 px disclosure marker, so no single percentage fits
every column: each `<source>` carries the widest `width` that still leaves
about 3 px at the narrowest GitHub column of its viewport range (92% up to
400 px, then 94%, 96%, 95% while the file sidebar narrows the column, 96.5%,
97.5% from 1280 px). The img's 92% stays as the fallback for browsers that
ignore `width` on `<source>`.

## Why

It is the only GitHub-native control found that reacts to a click in place:
no page change, no reload, one open demo at a time.

## What was tested

- GitHub markdown API: `name` survives on `details`; a summary image is wrapped
  in a link unless it is inside `<picture>` or `<a name>`; an empty `<p>`
  survives.
- Live branch page in headless Chromium at 1280, 1012 and 375 px wide, dark
  and light: one details open after clicking two cards in a row, card and
  video geometry measured, no wrap of the disclosure marker on a 375 px phone
  once the card image is 92% wide and the phone variant is 300 units wide.
- 2026-11-21, live branch page in Chromium from 320 to 1600 px: GitHub keeps
  `width` on `<source>`, every row ends 3–4 px (13 px at 600) before the
  code block's edge and none wraps. WebKit and Firefox were not run; they
  fall back to 92% if they ignore it.

## Rejected

- Per-tool Markdown pages: change the URL and reload on every click.
- SVG tiles with interaction: GitHub shows SVG as an image without events.
- Two-column grid of details: details always take a full line; a table
  opens the video inside a narrow cell.
- Changing the card picture when open: GitHub has no state selector; the
  disclosure marker is the only open indicator.

2026-11-20, branch `claude/readme-demo-accordion`.
