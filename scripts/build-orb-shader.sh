#!/bin/bash
# SwiftPM does not compile Metal. Source builds can omit the optional
# Xcode component. Composed owner builds check the final signed resource.
set -euo pipefail

# A stale xcrun lookup can report an installed Metal component as missing.
metal_tool() {
    xcrun --no-cache -sdk macosx "$@"
}

if [ "${1:-}" = "--verify" ]; then
    library="${2:?expected VoiceOrb.metallib}"
    # Inspect both the exported name and the code. A damaged module can
    # still have an intact symbol table. Drain stdout to preserve pipefail.
    if [ ! -f "$library" ] || [ ! -s "$library" ] || \
        ! metal_tool metal-objdump -t -d "$library" \
            | grep -E '[[:space:]]F[[:space:]]+FUNCTION_LIST[[:space:]]+voiceThreads[[:space:]]*$' >/dev/null; then
        echo "ERROR: expected a valid VoiceOrb.metallib with voiceThreads in the owner build." >&2
        exit 1
    fi
    exit 0
fi

output="${1:?expected the bundle Resources directory}"
source_dir="$(cd "$(dirname "$0")/../Resources" && pwd)"
cp -R "$source_dir/VoiceOrbFrames" "$output/"
if ! xcrun -sdk macosx metal -v >/dev/null 2>&1 && ! metal_tool metal -v >/dev/null 2>&1; then
    echo "Metal toolchain unavailable. Skipping VoiceOrb.metallib." >&2
    exit 0
fi
air="$(mktemp -d "${TMPDIR:-/tmp}/whytap-orb.XXXXXXXX")"
trap 'rm -f "$air/VoiceOrb.air"; rmdir "$air"' EXIT
metal_tool metal -mmacosx-version-min=14.2 -c "$source_dir/VoiceOrb.metal" -o "$air/VoiceOrb.air"
metal_tool metallib "$air/VoiceOrb.air" -o "$output/VoiceOrb.metallib"
