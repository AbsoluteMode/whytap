"""My setup must agree across the README, accessible text and all four cards."""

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
        self.assertIn(readme.responsive("setup", readme.setup_alt(), "100%"), text)
        for layout in ("wide", "phone"):
            for theme in ("light", "dark"):
                with self.subTest(layout=layout, theme=theme):
                    image = readme.OUT / f"free-api-setup-{layout}-{theme}.svg"
                    self.assertIn(image.relative_to(ROOT).as_posix(), text)
                    self.assertEqual(image.read_text(), readme.setup_svg(theme, layout))
                    ElementTree.parse(image)

    def test_agent_and_codex_have_separate_setup_links(self):
        text = readme.README.read_text()
        setup = text.split('alt="My setup · ', 1)[1].split("</details>", 1)[0]
        links = dict(re.findall(r'<a href="([^"]+)"><picture>.*?<img [^>]+alt="([^"]+)"', setup))
        self.assertIn("supports tools", links["docs/agent.md#connect"])
        self.assertIn("Codex", links["#plugins"])

    def test_personal_routes_and_priority_per_feature(self):
        alt = readme.setup_alt()
        self.assertEqual(alt.count("Priority"), 2)
        self.assertIn("For Agent, I use ElevenLabs Scribe v3 Live and OpenAI GPT-6.2 Sol (Priority).", alt)
        self.assertIn("For meetings, I use ElevenLabs Scribe v3 and OpenAI GPT-6.2 Sol.", alt)
        self.assertIn("For translation, I use OpenAI GPT-6.1 Terra (Priority).", alt)
        self.assertIn("For Google voice search, I use ElevenLabs Scribe v3 Live.", alt)
        self.assertIn("Subtitles use OpenAI gpt-realtime-translate", alt)
        self.assertNotIn("Codex", alt)
        providers, local = alt.split("Local models for Drop and Edit.")
        self.assertNotIn("TinyASR", providers)
        self.assertNotIn("Qwen", providers)
        self.assertEqual(local.strip(), "Drop Fast uses TinyASR. Drop Smart uses TinyASR and Qwen3.5-4B. "
                        "Edit uses the active Drop speech model and Qwen3.5-4B.")

        for layout in ("wide", "phone"):
            for theme in ("light", "dark"):
                with self.subTest(layout=layout, theme=theme):
                    svg = ElementTree.fromstring(readme.setup_svg(theme, layout))
                    labels = " ".join(t.text for t in svg.findall("{*}text"))
                    self.assertEqual(labels.count("Priority"), 2)
                    self.assertIn("Agent Scribe v3 Live GPT-6.2 Sol Priority", labels)
                    self.assertIn("Meetings Scribe v3 GPT-6.2 Sol Voice search", labels)
                    self.assertIn("Translation — GPT-6.1 Terra Priority", labels)
                    self.assertIn("Local models for Drop and Edit Feature Speech Language model Drop Fast TinyASR", labels)
                    self.assertIn("Drop Smart TinyASR Qwen3.5-4B Edit Via Drop Qwen3.5-4B", labels)
                    rows = [int(t.get("y")) for t in svg.findall("{*}text")
                            if t.text in ("Drop Fast", "Drop Smart", "Edit")]
                    self.assertEqual(rows[1]-rows[0], rows[2]-rows[1])
                    self.assertEqual([int(t.get("y")) for t in svg.findall("{*}text") if t.text == "Qwen3.5-4B"],
                                     rows[1:])
