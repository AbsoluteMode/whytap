"""Check the README’s model guide, free API recommendations and quota links."""

import importlib.util
from html import unescape
from pathlib import Path
import re
import unittest
from xml.etree import ElementTree

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("readme", ROOT / "scripts/readme-free-apis.py")
readme = importlib.util.module_from_spec(spec)
spec.loader.exec_module(readme)


class ReadmeSetupTests(unittest.TestCase):
    def test_local_llm_scope_and_model_sources(self):
        guide = readme.README.read_text().split("## Get started", 1)[1].split("## Features", 1)[0]
        text = unescape(re.search(r'alt="(What you need\.[^"]+)"', guide)[1])
        for feature in ("Drop Fast", "Meeting Transcribe"):
            self.assertIn(f"For {feature}, use a speech model.", text)
        for feature in ("Drop Smart", "Edit", "Meeting Notes", "Agent Voice"):
            self.assertIn(f"For {feature}, use a speech model and an LLM.", text)
        self.assertIn("For Agent Text, use an LLM.", text)
        self.assertLess(text.index("BYOK"), text.index("On this Mac"))
        self.assertIn("On this Mac — Speech on Apple Silicon. The local LLM supports Edit and Smart only.", text)
        self.assertTrue(text.endswith("Self-hosted — Speech and LLM. OpenAI-compatible server."))
        for layout in ("wide", "phone"):
            svg = ElementTree.parse(readme.OUT / "edge" / f"models-{layout}.svg")
            labels = svg.findall(".//{*}text")
            visible = " ".join("".join(t.itertext()) for t in labels)
            self.assertIn("On this Mac Speech on Apple Silicon Edit · Smart", visible)
            self.assertTrue(visible.endswith("Self-hosted OpenAI-compatible server"))
            self.assertNotIn("v3.0", visible)

            caption, = [t for t in labels if t.text == "Edit · Smart"]
            self.assertEqual(caption.get("text-anchor"), "start")
            nodes = list(svg.getroot())
            label, detail, speech, llm = nodes[nodes.index(caption)-4:nodes.index(caption)]
            self.assertEqual(label.text, "On this Mac")
            if layout == "phone":
                self.assertGreater(int(detail.get("y")), int(label.get("y")))
            else:
                self.assertEqual(detail.get("y"), label.get("y"))
            mark_y = int(label.get("y")) - 5
            for name, mark in (("Speech", speech), ("LLM", llm)):
                column = [t for t in labels if t.text == name][-1].get("x")
                self.assertIsNotNone(mark.find('{*}path[@class="ink violet"]'))
                self.assertEqual(mark.get("transform"), f"translate({column} {mark_y})")
            llm_x = int([t for t in labels if t.text == "LLM"][-1].get("x"))
            self.assertGreaterEqual(int(caption.get("x")) - llm_x, 14)
            self.assertLessEqual(abs(int(caption.get("y")) - int(label.get("y"))), 1)
            self.assertLess(int(svg.getroot().get("height")) - int(labels[-1].get("y")), 30)

            for theme in ("light", "dark"):
                summary = readme.OUT / f"free-api-summary-{layout}-{theme}.svg"
                self.assertIn("Speech · Drop Smart and Edit in 3.0", summary.read_text())

    def test_setup_images_and_accessible_text_are_current(self):
        text = readme.README.read_text()
        for kind, alt in (("setup", readme.setup_alt()), ("offline", readme.offline_alt())):
            self.assertIn(readme.responsive(kind, alt, "100%"), text)
            for layout in ("wide", "phone"):
                for theme in ("light", "dark"):
                    with self.subTest(kind=kind, layout=layout, theme=theme):
                        image = readme.OUT / f"free-api-{kind}-{layout}-{theme}.svg"
                        self.assertIn(image.relative_to(ROOT).as_posix(), text)
                        self.assertEqual(image.read_text(), readme.setup_svg(theme, layout, offline=kind == "offline"))
                        ElementTree.parse(image)

    def test_agent_and_codex_have_separate_setup_links(self):
        text = readme.README.read_text()
        setup = text.split('alt="free2use setup · ', 1)[1].split("</details>", 1)[0]
        links = dict(re.findall(r'<a href="([^"]+)"><picture>.*?<img [^>]+alt="([^"]+)"', setup))
        self.assertIn("supports tools", links["docs/agent.md#connect"])
        self.assertIn("Codex", links["#plugins"])

    def test_free_and_offline_routes(self):
        text = readme.README.read_text().split("## Free to use", 1)[1].split("\n## ", 1)[0]
        self.assertNotIn("My setup", text)
        self.assertIn("free2use setup · No billing required", text)
        self.assertLess(text.index("free-api-setup-"), text.index("Free quotas apply"))
        self.assertLess(text.index("Free quotas apply"), text.index("free-api-offline-"))
        self.assertIn("one-time offer", text)
        self.assertIn("Helium’s project quota", text)
        alt = readme.setup_alt()
        self.assertTrue(alt.startswith("Best free APIs for daily use."))
        self.assertNotIn("Offline setup", alt)
        self.assertNotIn("Priority", alt)
        self.assertNotIn("Voice search", alt)
        for feature in ("Drop Fast", "Drop Smart", "Edit", "Agent"):
            self.assertIn(f"{feature} — ElevenLabs Scribe v3 Live", alt)
        self.assertEqual(alt.count("Gemini 3.5 Flash-Lite"), 2)
        self.assertIn("Meetings — Deepgram Nova-3 and Gemini Helium", alt)
        self.assertIn("Agent — ElevenLabs Scribe v3 Live and Gemini Helium", alt)
        self.assertIn("Web search — Tavily", alt)
        local = readme.offline_alt()
        self.assertTrue(local.startswith("Offline setup on Apple Silicon."))
        self.assertIn("TinyASR or Cohere Transcribe 2 Nano based on the input language", local)
        self.assertIn("One Qwen3.5-4B model", local)
        for layout in ("wide", "phone"):
            for theme in ("light", "dark"):
                with self.subTest(layout=layout, theme=theme):
                    svg = ElementTree.fromstring(readme.setup_svg(theme, layout))
                    online = " ".join(t.text for t in svg.findall("{*}text"))
                    local_svg = ElementTree.fromstring(readme.setup_svg(theme, layout, offline=True))
                    offline = " ".join(t.text for t in local_svg.findall("{*}text"))
                    self.assertTrue(online.startswith("Best free APIs for daily use "))
                    self.assertTrue(offline.startswith("Offline setup Apple Silicon "))
                    self.assertNotIn("Qwen", online)
                    self.assertNotIn("Gemini", offline)
                    self.assertNotIn("Voice search", online)
                    for feature in ("Drop Smart", "Edit"):
                        self.assertIn(f"{feature} Scribe v3 Live Gemini 3.5 Flash-Lite", online)
                    self.assertIn("Meetings Deepgram Nova-3 Gemini Helium", online)
                    self.assertIn("Agent Scribe v3 Live Gemini Helium Tavily web search", online)
                    self.assertIn("TinyASR or Cohere Transcribe 2 Nano based on your input language.", offline)
                    self.assertIn("Drop Fast By language — Drop Smart By language Qwen3.5-4B Smart adapter", offline)
                    rows = [t.get("y") for t in local_svg.findall("{*}text") if t.text in ("Drop Fast", "Drop Smart")]
                    cells = [t.get("y") for t in local_svg.findall("{*}text") if t.text == "By language"]
                    self.assertEqual(cells, rows)
                    self.assertIn("Edit Via Drop Qwen3.5-4B Edit adapter", offline)

    def test_gemini_links_to_project_limits_beside_fixed_offers(self):
        credits = readme.README.read_text().split('alt="Free quotas · ', 1)[1].split("</details>", 1)[0]
        url = "https://aistudio.google.com/rate-limit"
        self.assertEqual(credits.count(f'<a href="{url}">'), 1)
        self.assertIn("Google Gemini: Free tier limits vary by model", credits)
        for suffix in ("", "-wide"):
            for theme in ("light", "dark"):
                image = readme.OUT / f"free-api-google-gemini{suffix}-{theme}.svg"
                self.assertIn(image.name, credits)
                labels = [t.text for t in ElementTree.parse(image).findall("{*}text")]
                self.assertEqual(labels, ["Google Gemini", "Free tier", "limits vary by model", "Language models"])
