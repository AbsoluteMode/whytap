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
    def test_on_device_llm_and_custom_server_are_distinct_options(self):
        guide = readme.README.read_text().split("## Get started", 1)[1].split("## Features", 1)[0]
        text = unescape(re.search(r'alt="(What you need\.[^"]+)"', guide)[1])
        for feature in ("Drop Fast", "Meeting Transcribe"):
            self.assertIn(f"For {feature}, use a speech model.", text)
        for feature in ("Drop Smart", "Edit", "Meeting Notes", "Agent Voice"):
            self.assertIn(f"For {feature}, use a speech model and an LLM.", text)
        self.assertIn("For Agent Text, use an LLM.", text)
        self.assertLess(text.index("BYOK"), text.index("On this Mac"))
        local = "Whytap 3.0 supports a local LLM for Drop Smart and Edit on compatible Macs."
        self.assertIn("On this Mac — Speech on Apple Silicon. Local LLM in Whytap 3.0.", text)
        self.assertIn(local, text)
        self.assertIn("Prefer your own server? Run Ollama or LM Studio.", text)
        self.assertIn("choose On this Mac to download Parakeet Ultra", text)
        self.assertIn("API keys → Custom server", text)
        self.assertIn("Drop Smart → Text and for Edit", text)
        for layout in ("wide", "phone"):
            svg = ElementTree.parse(readme.OUT / "edge" / f"models-{layout}.svg")
            visible = " ".join("".join(t.itertext()) for t in svg.findall(".//{*}text"))
            self.assertIn("On this Mac Speech on Apple Silicon v3.0", visible)
            self.assertIn(local, visible)
            self.assertIn("Prefer your own server? Run Ollama or LM Studio.", visible)
            self.assertIn("API keys → Custom server", visible)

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
        self.assertTrue(local.strip().startswith("Drop Fast uses TinyASR."))
        self.assertIn("Drop Fast uses TinyASR.", local)
        self.assertIn("Drop Smart uses TinyASR and Qwen3.5-4B · Smart (Mix05).", local)
        self.assertIn("Edit uses the active Drop speech model and Qwen3.5-4B · Edit (Edit06).", local)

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
                    self.assertIn("Smart (Mix05)", labels)
                    self.assertIn("Edit (Edit06)", labels)
