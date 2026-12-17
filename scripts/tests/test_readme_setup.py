"""My setup must agree across the README, accessible text and all four cards."""

import importlib.util
from pathlib import Path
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

    def test_agent_text_comes_from_the_harness(self):
        agent, = [row for row in readme.SETUP_ROWS if row[0] == "Agent"]
        self.assertEqual(agent[2], "Harness model")
        self.assertIn(f"Agent: {agent[1]} + Harness model", readme.setup_alt())
