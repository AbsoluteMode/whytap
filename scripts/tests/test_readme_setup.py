"""My setup must agree across the README, accessible text and all four cards."""

import importlib.util
from pathlib import Path
import re
import unittest
from xml.etree import ElementTree

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("readme", ROOT / "scripts/readme-free-apis.py")
readme = importlib.util.module_from_spec(spec)
spec.loader.exec_module(readme)


class ReadmeSetupTests(unittest.TestCase):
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

    def test_archive_separates_current_agent_and_codex_from_historical_setup(self):
        text = readme.README.read_text()
        archive = text.split('alt="Setup archive · ', 1)[1].split("</details>", 1)[0]
        links = dict(re.findall(r'<a href="([^"]+)"><picture>.*?<img [^>]+alt="([^"]+)"', archive))
        self.assertIn("chosen model", links["docs/agent.md#connect"])
        self.assertIn("Codex", links["#plugins"])

    def test_archive_preserves_the_previous_harness(self):
        agent, = [row for row in readme.SETUP_ROWS if row[0] == "Agent"]
        self.assertEqual(agent[2], "Codex")
        self.assertIn(f"Agent: {agent[1]} + Codex", readme.setup_alt())
