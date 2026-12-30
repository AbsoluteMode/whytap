#!/bin/bash
# SwiftPM does not compile Metal. Package a SwiftUI shader when the
# optional Xcode Metal component is present. The existing rings cover
# source builds without the component and machines without a Metal device.
set -euo pipefail

output="${1:?expected the bundle Resources directory}"
source_dir="$(cd "$(dirname "$0")/../Resources" && pwd)"
cp "$source_dir/Lumi.png" "$output/Lumi.png"
if ! xcrun -sdk macosx metal -v >/dev/null 2>&1; then
    echo "Metal toolchain unavailable. Using the SwiftUI ring fallback." >&2
    exit 0
fi
air="$(mktemp -d "${TMPDIR:-/tmp}/whytap-orb.XXXXXXXX")"
trap 'rm -f "$air/VoiceOrb.air"; rmdir "$air"' EXIT
xcrun -sdk macosx metal -mmacosx-version-min=14.2 -c "$source_dir/VoiceOrb.metal" -o "$air/VoiceOrb.air"
xcrun -sdk macosx metallib "$air/VoiceOrb.air" -o "$output/VoiceOrb.metallib"
