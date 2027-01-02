"""Check the text disclosure against the illustrated README and its cards."""
from html import unescape
from pathlib import Path
import re
import subprocess
import sys
import unittest
from xml.etree import ElementTree

ROOT = Path(__file__).resolve().parents[2]


class ReadmeTextTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        readme = (ROOT / "README.md").read_text()
        cls.visual, footer = readme.split("<!-- Text README -->")
        cls.chip, cls.text = footer.strip().split("</summary>", 1)
        cls.text, closing = cls.text.split("</details>")
        if closing.strip() != "<!-- /Text README -->":
            raise AssertionError("Text README must be the last disclosure")

    def test_current_and_readable_without_images(self):
        subprocess.run([sys.executable, "-B", "scripts/readme_text.py", "--check"],
                       cwd=ROOT, check=True)
        self.assertIn("<!-- Related projects -->", self.visual)
        self.assertTrue(self.chip.startswith("<details>\n<summary>"))
        self.assertIn('alt="Text README for agents and search"', self.chip)
        self.assertNotRegex(self.text, r"<[a-zA-Z/]|!\[")
        for title in re.findall(r"^## (.+)$", self.visual, re.M):
            self.assertIn(f"### {title}\n", self.text)

    def test_all_commands_configs_and_destinations(self):
        fences = re.compile(r"^```\w+\n.*?^```$", re.M | re.S)
        self.assertEqual(fences.findall(self.visual), fences.findall(self.text))
        links = {unescape(url) for url in re.findall(r'href="([^"]+)"', self.visual)}
        self.assertEqual(links, set(re.findall(r'\]\(([^)]+)\)', self.text)))

    def test_every_feature_retains_its_examples(self):
        paths = re.findall(r'<img src="([^"]+/example-[^"]+-wide.svg)"', self.visual)
        self.assertEqual(len(paths), 15)
        for path in paths:
            card = ElementTree.parse(ROOT / path)
            for case in card.findall('.//{*}g[@class="case"]'):
                label, *lines = [part.text for part in case.findall("{*}text")]
                self.assertIn(f"**{label}** — {' '.join(lines)}", self.text)
