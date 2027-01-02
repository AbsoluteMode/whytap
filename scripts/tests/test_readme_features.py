"""Keep the illustrated examples readable with or without GitHub's images."""
from html import unescape
from pathlib import Path
import re
import unittest
from xml.etree import ElementTree


ROOT = Path(__file__).resolve().parents[2]


class ReadmeFeaturesTests(unittest.TestCase):
    def test_both_layouts_match_the_english_descriptions(self):
        readme = (ROOT / "README.md").read_text()
        section = readme.split("## Features\n", 1)[1].split("\n## ", 1)[0]
        cards = re.findall(r'<img src="([^"]+/example-[^"]+)-wide.svg" width="100%" alt="([^"]+)">', section)
        self.assertEqual(len(cards), 15)
        for path, alt in cards:
            for layout in ("wide", "phone"):
                with self.subTest(card=path, layout=layout):
                    file = f"{path}-{layout}.svg"
                    self.assertIn(file, section)
                    svg = ElementTree.parse(ROOT / file).getroot()
                    cases = svg.findall('.//{*}g[@class="case"]')
                    self.assertEqual(len(cases), 6)
                    for case in cases:
                        self.assertIsNotNone(case.find('{*}svg[@class="mark"]'))
                        label, *example = [part.text for part in case.findall("{*}text")]
                        self.assertIn(label, unescape(alt))
                        self.assertIn(" ".join(example), unescape(alt))
                    link = svg.find('.//{*}text[@class="action"]').text
                    self.assertEqual(f"{svg.find('{*}desc').text} {link}", unescape(alt))
                    if path.endswith("/example-agent"):
                        visible = " ".join(node.text for node in svg.findall(".//{*}text"))
                        for phrase in ("Settings → Overview → Ask Whytap", "Settings → Integrations → Connectors",
                                       "Turn on Ask Whytap.", "Ask before sending", "Read and send", "Bypass mode", "Read only",
                                       "Click × to stop the remaining steps."):
                            self.assertIn(phrase, visible)
                            self.assertIn(phrase, unescape(alt))
