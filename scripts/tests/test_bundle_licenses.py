"""Offline checks for the notices delivered in a signed Whytap bundle."""
import hashlib
import json
from pathlib import Path
import re
import runpy
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
TOOL = ROOT / "scripts/bundle-licenses.py"
FILES = runpy.run_path(str(TOOL))["FILES"]


class BundleLicenseTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix="Whytap licenses ")
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.app = self.root / "Test Whytap.app"
        self.bundle = self.app / "Contents/Resources/Licenses"
        self.bundle.parent.mkdir(parents=True)

    def invoke(self, action, *, success=True, tool=TOOL):
        command = [sys.executable, str(tool), action]
        if action != "check":
            command.append(str(self.app))
        result = subprocess.run(command, capture_output=True, text=True)
        self.assertEqual(result.returncode == 0, success, result.stderr)
        return result.stderr

    def test_installs_exact_texts_and_resolves_links_offline(self):
        self.invoke("install")
        self.invoke("verify")
        for name in FILES:
            self.assertEqual((self.bundle / name).read_bytes(), (ROOT / name).read_bytes())
        notices = (self.bundle / "THIRD_PARTY_LICENSES.md").read_text()
        local_links = {link for link in re.findall(r"\]\(([^)]+)\)", notices)
                       if not link.startswith("https://")}
        self.assertEqual(local_links, set(FILES) - {"THIRD_PARTY_LICENSES.md"})
        self.assertIn("docs/licenses/Whytap-through-2.3.0.txt", (self.bundle / "NOTICE").read_text())
        for name, digest in {
            "LICENSE": "cfc7749b96f63bd31c3c42b5c471bf756814053e847c10f3eb003417bc523d30",
            "docs/licenses/Whytap-through-2.3.0.txt": "6ca1681aacb083e062e16429f2581175bf28515e44f476287a5523cff70d2367",
        }.items():
            self.assertEqual(hashlib.sha256((self.bundle / name).read_bytes()).hexdigest(), digest)

    def test_plugin_license_copies_manifest_and_notices(self):
        plugin = ROOT / "plugins/whytap"
        for copy, source in (("LICENSE", "LICENSE"),
                             ("LICENSE-MIT", "docs/licenses/Whytap-through-2.3.0.txt")):
            with self.subTest(copy=copy):
                self.assertFalse((plugin / copy).is_symlink())
                self.assertEqual((plugin / copy).read_bytes(), (ROOT / source).read_bytes())
        self.assertEqual(json.loads((plugin / "plugin.json").read_text())["license"], "Apache-2.0")
        notice = (plugin / "NOTICE").read_text()
        self.assertIn("(LICENSE)", notice)
        self.assertIn("(LICENSE-MIT)", notice)
        self.assertRegex(notice, r"https://github\.com/AbsoluteMode/whytap/blob/v[0-9]+\.[0-9]+\.[0-9]+/THIRD_PARTY_LICENSES\.md")
        root_notice = (ROOT / "NOTICE").read_text()
        self.assertIn("(LICENSE)", root_notice)
        self.assertIn("THIRD_PARTY_LICENSES.md", root_notice)

    def test_source_checks_reject_missing_empty_and_linked_notices(self):
        tool = self.root / "scripts" / TOOL.name
        tool.parent.mkdir()
        shutil.copyfile(TOOL, tool)
        for name in FILES:
            destination = self.root / name
            destination.parent.mkdir(exist_ok=True, parents=True)
            shutil.copyfile(ROOT / name, destination)
        self.invoke("check", tool=tool)
        for name in FILES:
            with self.subTest(name=name):
                (self.root / name).unlink()
                self.assertIn(name, self.invoke("check", success=False, tool=tool))
                shutil.copyfile(ROOT / name, self.root / name)
        target = self.root / "NOTICE"
        target.write_text("   ")
        self.assertIn("empty", self.invoke("install", success=False, tool=tool))
        self.assertFalse(self.bundle.exists())
        target.unlink()
        target.symlink_to(ROOT / "NOTICE")
        self.assertIn("symlink", self.invoke("check", success=False, tool=tool))

    def test_verifier_rejects_tampering_and_never_repairs_signed_files(self):
        self.invoke("install")
        target = self.bundle / "Resources/ThirdPartyLicenses/Sparkle.txt"
        target.write_text("truncated")
        self.assertIn("Sparkle.txt", self.invoke("verify", success=False))
        self.assertEqual(target.read_text(), "truncated")
        target.unlink()
        self.assertIn("missing", self.invoke("verify", success=False))
        target.symlink_to(ROOT / target.relative_to(self.bundle))
        self.assertIn("symlink", self.invoke("verify", success=False))
        (self.app / "Contents/_CodeSignature").mkdir()
        self.assertIn("signed app", self.invoke("install", success=False))

    def test_packaging_order_and_release_inputs(self):
        for script in ("build-dmg.sh", "dev-run.sh"):
            source = (ROOT / "scripts" / script).read_text()
            stage = source.index('bundle-licenses.py" install "${APP_BUNDLE}"')
            sign = source.index('    "${APP_BUNDLE}"\n', stage)
            self.assertIn("codesign ", source[stage:sign])
            verify = source.index('bundle-licenses.py" verify "${APP_BUNDLE}"')
            self.assertIn("codesign --verify --deep --strict", source[sign:verify])
        release = (ROOT / "scripts/build-dmg.sh").read_text()
        self.assertLess(release.index('bundle-licenses.py" check'), release.index('if [ "${PREFLIGHT_ONLY}"'))
        mounted = release.index('bundle-licenses.py" verify "${DMG_MOUNT_POINT}/${APP_BUNDLE_NAME}.app"')
        self.assertLess(release.index("hdiutil attach -nobrowse -readonly"), mounted)
        self.assertLess(mounted, release.index('release-provenance.py" seal'))
        inputs = runpy.run_path(str(ROOT / "scripts/release-provenance.py"))["BUILD_INPUTS"]
        for name in FILES:
            self.assertTrue(any(name == path or name.startswith(path + "/") for path in inputs), name)

    def test_notices_cover_pinned_versions_and_editor_sources(self):
        notices = (ROOT / "THIRD_PARTY_LICENSES.md").read_text()
        for pin in json.loads((ROOT / "Package.resolved").read_text())["pins"]:
            self.assertIn(pin["state"]["revision"], notices)
            self.assertIn(pin["state"]["version"], notices)
        lock = json.loads((ROOT / "scripts/blocknote-src/package-lock.json").read_text())["packages"]
        for name in ("core", "react", "mantine"):
            source = lock[f"node_modules/@blocknote/{name}"]["resolved"]
            self.assertIn(source, notices)
        editor = (ROOT / "Resources/ThirdPartyLicenses/Editor.txt").read_text()
        for name in ("react", "react-dom", "react-icons", "@mantine/core", "@tiptap/core",
                     "prosemirror-view", "yjs", "vite", "rolldown"):
            version = lock[f"node_modules/{name}"]["version"]
            self.assertIn(f"{name} {version}", editor)
        # Reaudit the included modules if the committed JavaScript changes.
        scripts = list((ROOT / "Resources/blocknote/assets").glob("*.js"))
        self.assertEqual(len(scripts), 1)
        self.assertEqual(hashlib.sha256(scripts[0].read_bytes()).hexdigest(),
                         "c5c9b50e1f2a48304de044b34963aee9e32c352f4ba7e0e0b3dcda615f796039")


if __name__ == "__main__":
    unittest.main()
