#!/usr/bin/env python3
"""Keep the last disclosure in README.md in sync with the illustrated sections."""
from html.parser import HTMLParser
from importlib import import_module
from pathlib import Path
import sys

from readme_panels import ROOT, ink_picture

START = "<!-- Text README -->"
END = "<!-- /Text README -->"
TITLE = "Text README for agents and search"


class Pictures(HTMLParser):
    """Read each picture once, independent of its theme and phone variants."""
    def __init__(self, source):
        super().__init__()
        self.labels = {}
        self.links = {}
        self.href = None
        self.feed(source)
        self.close()

    def handle_starttag(self, tag, attrs):
        attrs = dict(attrs)
        if tag == "a":
            self.href = attrs["href"]
        elif tag == "img":
            name = Path(attrs["src"]).stem.removesuffix("-dark").removesuffix("-wide")
            self.labels[name] = attrs["alt"]
            if self.href:
                self.links[name] = self.href

    def handle_endtag(self, tag):
        if tag == "a":
            self.href = None

    def link(self, key, title=None):
        return f"[{title or self.labels[key]}]({self.links[key]})"

    def row(self, *keys):
        return " · ".join(self.link(key) for key in keys)

    def note(self, key):
        title, body = self.labels[key].split(". ", 1)
        return f"{self.link(key, title)}. {body}"


def bullets(rows):
    return "\n".join(f"- {row}" for row in rows)


def features(pictures):
    for story in import_module("readme-tool-cards").STORIES:
        title = pictures.labels[f"story-{story.key}"]
        if story.key == "type-helper":
            title = title.replace("Type Helper", "Type Helper (beta)")
        yield f"#### {title}"
        yield f"**{story.headline}** {' '.join(story.lines)}"
        yield bullets(f"**{topic}** — {' '.join(example.splitlines())}"
                      for _, topic, example in story.cases)
        if story.settings:
            yield bullets(f"**{title}** — {' '.join(lines)}" for title, lines in story.settings)
        yield pictures.link(f"example-{story.key}", story.link)


def body(source):
    pictures = Pictures(source)
    labels = pictures.labels
    guide = import_module("readme-get-started")
    plugins = import_module("readme-plugin-cards")
    pricing = import_module("readme-free-apis")
    title, intro = labels["summit"].split(". ", 1)
    yield f"### {title}"
    yield "Whytap is a free macOS app for voice dictation, meeting notes and AI assistance across apps."
    yield intro
    yield pictures.row("website", "download", "author")
    yield pictures.row("platform", "link-brew", "link-help", "link-privacy", "link-license")
    yield labels["star"]

    yield "### Get started"
    yield pictures.note("download-dmg")
    yield f"**{labels['homebrew-label']}**"
    yield guide.BREW_INSTALL
    yield " ".join(guide.TOUR)
    yield bullets(f"**{name}** — {' '.join(lines)}" for _, name, lines in guide.TOOLS)
    yield "#### What you need"
    yield bullets(f"**{name}** — " + " and ".join(
        label for label, enabled in (("Speech", speech), ("LLM", llm)) if enabled)
        for name, speech, llm in guide.MODELS)
    yield "#### Model sources"
    yield bullets(guide.model_sources())
    yield pictures.note("help-card")
    yield pictures.link("demo-ask")

    yield "### Features"
    yield from features(pictures)
    yield "### Plugins"
    yield labels["panel-agent-control"]
    yield bullets(f"**{title}** — “{' '.join(lines)}” → {result}"
                  for _, title, lines, result in plugins.CARDS)
    yield "#### Installation"
    yield labels["setup-mcp-note"]
    yield plugins.client_directory(plain=True)

    yield "### Free to use"
    yield labels["usage"]
    yield pricing.QUOTAS
    yield bullets(f"**{way['title']}** — {way['sub']}" for way in pricing.WAYS)
    yield f"Similar paid apps cost about {pricing.PAID_YEARLY} a year. Whytap is $0."
    yield "#### " + labels["panel-credits"]
    yield "No card needed. Reviewed monthly."
    offers = [key for key in pictures.links if key.startswith("free-api-")]
    yield bullets(pictures.link(key) for key in offers if not key.startswith("free-api-plan-"))
    yield "#### " + pricing.PLANS_TITLE
    yield bullets(pictures.link(key) for key in offers if key.startswith("free-api-plan-"))
    yield "#### " + labels["panel-archive"]
    yield bullets(pictures.note(key) for key in ("archive-agent", "archive-codex"))
    yield f"##### {pricing.API_TITLE} · {pricing.display(pricing.SETUP_CHECKED)}"
    yield bullets(pricing.setup_rows())
    offline, detail = labels["free-api-offline"].split(". ", 1)
    yield f"##### {offline}"
    yield detail

    yield "### License"
    yield pictures.note("terms-current")
    yield pictures.note("terms-original")
    yield pictures.row("link-notice", "link-third-party", "link-trademarks")
    yield labels["horizon"]
    yield pictures.link("related-projects")


def with_text_readme(readme):
    source, marker, old = readme.partition(START)
    if marker and (old.count(END) != 1 or not old.rstrip().endswith(END)):
        raise ValueError("Expected the text README to be the final section")
    chip = ink_picture("text-readme", TITLE, sizes=(("(max-width: 360px)", "text-readme", 226),),
                       header=True)
    content = "\n\n".join(body(source))
    return (f"{source.rstrip()}\n\n{START}\n<details>\n<summary>{chip}</summary>\n\n"
            f"{content}\n\n</details>\n{END}\n")


if __name__ == "__main__":
    path = ROOT / "README.md"
    current = path.read_text()
    result = with_text_readme(current)
    if "--check" in sys.argv:
        if result != current:
            sys.exit("Text README is stale. Run python3 scripts/readme_text.py.")
    else:
        path.write_text(result)
