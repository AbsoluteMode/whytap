"""Exercise shader packaging without Xcode, a GPU or an app build."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest


SCRIPT = Path(__file__).resolve().with_name("build-orb-shader.sh")
XCRUN = """#!/bin/bash
set -eu
if [ "$1" = --no-cache ]; then
    shift
elif [ "$CASE" = stale ]; then
    exit 1
fi
[ "$1" = -sdk ] && [ "$2" = macosx ] || exit 2
shift 2
case "$1" in
    metal)
        [ "$CASE" != absent ] || exit 1
        if [ "$2" = -v ]; then exit 0; fi
        [ "$CASE" != compile-error ] || exit 3
        [ "$2" = -mmacosx-version-min=14.2 ] && [ -s "$4" ] || exit 4
        echo air > "$6"
        ;;
    metallib)
        [ -s "$2" ] || exit 5
        [ "$CASE" != link-error ] || exit 6
        echo compiled > "$4"
        ;;
    metal-objdump)
        [ "$2" = -t ] && [ "$3" = -d ] || exit 7
        if [ "$CASE" = wrong ]; then
            echo '000000000000005c g     F FUNCTION_LIST voiceThreadsOld'
        else
            echo '000000000000005c g     F FUNCTION_LIST voiceThreads'
        fi
        [ "$CASE" != damaged ] || exit 8
        ;;
    *) exit 9 ;;
esac
"""


class OrbShaderTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.directory = Path(temp.name)
        tool = self.directory / "xcrun"
        tool.write_text(XCRUN)
        tool.chmod(0o755)
        self.output = self.directory / "app resources"
        self.output.mkdir()
        self.library = self.output / "VoiceOrb.metallib"

    def invoke(self, case, verify=False):
        args = ["--verify", self.library] if verify else [self.output]
        return subprocess.run(
            ["/bin/bash", SCRIPT, *args], capture_output=True, text=True,
            env=dict(os.environ, PATH=f"{self.directory}:/usr/bin:/bin",
                     CASE=case, TMPDIR=str(self.directory)))

    def test_uncached_retry_builds_and_verifies(self):
        result = self.invoke("stale")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.library.read_text(), "compiled\n")
        result = self.invoke("stale", verify=True)
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_missing_component_is_optional_until_owner_check(self):
        self.assertEqual(self.invoke("absent").returncode, 0)
        self.assertFalse(self.library.exists())
        for palette in ("agent", "google"):
            for suffix in ("", "@2x"):
                frame = Path("VoiceOrbFrames") / f"edge-text-{palette}{suffix}.png"
                self.assertEqual((self.output / frame).read_bytes(),
                                 (SCRIPT.parent.parent / "Resources" / frame).read_bytes())
        self.assertNotEqual(self.invoke("absent", verify=True).returncode, 0)

    def test_compile_and_link_errors_still_fail(self):
        for case in ("compile-error", "link-error"):
            with self.subTest(case=case):
                self.assertNotEqual(self.invoke(case).returncode, 0)
                self.assertFalse(self.library.exists())

    def test_owner_check_rejects_empty_wrong_or_damaged_library(self):
        self.library.touch()
        self.assertNotEqual(self.invoke("empty", verify=True).returncode, 0)
        self.library.write_text("compiled")
        for case in ("wrong", "damaged"):
            with self.subTest(case=case):
                self.assertNotEqual(self.invoke(case, verify=True).returncode, 0)


if __name__ == "__main__":
    unittest.main()
