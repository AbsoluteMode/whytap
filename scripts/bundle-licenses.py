#!/usr/bin/env python3
"""Stage notices in a fresh Whytap bundle and verify the sealed copies offline."""
from __future__ import annotations

import argparse
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[1]
# Preserve repository paths so the same relative links work inside the app.
# Never copy an entire directory or rely on Git-ignored SwiftPM/npm caches.
FILES = (
    "LICENSE",
    "NOTICE",
    "THIRD_PARTY_LICENSES.md",
    "docs/licenses/Whytap-through-2.3.0.txt",
    "docs/licenses/ez-monitor-MIT.txt",
    "Resources/Fonts/OFL.txt",
    "Resources/Fonts/PlayfairDisplay-OFL.txt",
    "Resources/MediaRemoteAdapter/THIRD_PARTY_NOTICE.md",
    "Resources/OnboardingGlobe/LICENSE.md",
    "Resources/ThirdPartyLicenses/BlockNote-MPL-2.0.txt",
    "Resources/ThirdPartyLicenses/Editor.txt",
    "Resources/ThirdPartyLicenses/EnglishSpeller.txt",
    "Resources/ThirdPartyLicenses/RusSpell.txt",
    "Resources/ThirdPartyLicenses/Icons.txt",
    "Resources/ThirdPartyLicenses/FluidAudio.txt",
    "Resources/ThirdPartyLicenses/Sparkle.txt",
    "Resources/ThirdPartyLicenses/VBx.txt",
    "Resources/ThirdPartyLicenses/fastcluster.txt",
)


def read_text_file(root: Path, relative: str) -> bytes:
    path = root
    for part in Path(relative).parts:
        path = path / part
        if path.is_symlink():
            raise ValueError(f"unexpected symlink in license path: {path}")
    if not path.is_file():
        raise ValueError(f"missing license file: {path}")
    data = path.read_bytes()
    if not data.decode("utf-8").strip():
        raise ValueError(f"empty license file: {path}")
    return data


def bundle_licenses(action: str, app: Path | None) -> None:
    sources = {name: read_text_file(ROOT, name) for name in FILES}
    if action == "check":
        return

    contents = app / "Contents"
    resources = contents / "Resources"
    directory = resources / "Licenses"
    for path in (app, contents, resources):
        if path.is_symlink() or not path.is_dir():
            raise ValueError(f"expected a real app directory: {path}")

    if action == "install":
        if (contents / "_CodeSignature").exists():
            raise ValueError("refusing to alter a signed app")
        # A fresh directory prevents overwriting files or following old links.
        directory.mkdir()
        for name, data in sources.items():
            destination = directory / name
            destination.parent.mkdir(parents=True, exist_ok=True)
            destination.write_bytes(data)

    for name, data in sources.items():
        if read_text_file(resources, f"Licenses/{name}") != data:
            raise ValueError(f"bundled license does not match the source: {name}")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("check", "install", "verify"))
    parser.add_argument("app", type=Path, nargs="?")
    args = parser.parse_args()
    if (args.action == "check") != (args.app is None):
        parser.error("use check without an app or install/verify with an .app path")
    try:
        bundle_licenses(args.action, args.app)
    except (OSError, ValueError) as error:
        sys.exit(f"ERROR: Whytap licenses: {error}")


if __name__ == "__main__":
    main()
