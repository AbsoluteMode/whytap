#!/bin/bash
#
# build-hal-driver.sh — Build the Whytap Microphone Core Audio HAL plug-in
# (build/WhytapMicrophone.driver) from Drivers/WhytapMicrophone/.
#
# A universal (arm64 + x86_64) loadable bundle for macOS 14.2+, built with
# clang (not a SwiftPM target) and signed with the hardened runtime. dev-run.sh
# and build-dmg.sh copy it to Contents/Resources/WhytapMicrophone.driver; the
# app installs it into /Library/Audio/Plug-Ins/HAL only when the user asks.
# This script never installs anything, never asks for administrator rights and
# never restarts coreaudiod.
# WHY: .project-docs/decisions/2026-12-01-whytap-microphone-driver.md
#
# Usage:
#   ./scripts/build-hal-driver.sh          # build and sign
#   ./scripts/build-hal-driver.sh --test   # also run the loopback harness on
#                                          # every slice this Mac can run
#
# Env (optional):
#   SIDEKEY_DEV_CODE_SIGN_IDENTITY  signing identity, as in dev-run.sh: the
#       default "Sidekey Dev" when the keychain has it, otherwise ad hoc;
#       "-" forces ad hoc. build-dmg.sh passes "-" and re-signs the copy
#       inside the app with the release identity.

set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
SOURCE_DIR="${PROJECT_DIR}/Drivers/WhytapMicrophone"
OUTPUT_BUNDLE="${PROJECT_DIR}/build/WhytapMicrophone.driver"
EXECUTABLE_NAME="WhytapMicrophone"
FACTORY_SYMBOL="_WhytapMicrophone_Create"
DEPLOYMENT_TARGET="14.2"
ARCHITECTURES=(arm64 x86_64)

RUN_TESTS=0
for argument in "$@"; do
    case "${argument}" in
        --test) RUN_TESTS=1 ;;
        *)
            echo "Unknown argument: ${argument}" >&2
            echo "Usage: $0 [--test]" >&2
            exit 2
            ;;
    esac
done

for required in "${SOURCE_DIR}/WhytapMicrophone.c" "${SOURCE_DIR}/Info.plist"; do
    if [ ! -f "${required}" ]; then
        echo "✗ Missing driver source: ${required#"${PROJECT_DIR}/"}" >&2
        exit 1
    fi
done

REQUESTED_SIGN_IDENTITY="${SIDEKEY_DEV_CODE_SIGN_IDENTITY:-Sidekey Dev}"
if [ "${REQUESTED_SIGN_IDENTITY}" = "-" ]; then
    SIGN_IDENTITY="-"
    SIGN_LABEL="adhoc"
elif security find-identity -v -p codesigning 2>/dev/null | grep -Fq "\"${REQUESTED_SIGN_IDENTITY}\""; then
    SIGN_IDENTITY="${REQUESTED_SIGN_IDENTITY}"
    SIGN_LABEL="${REQUESTED_SIGN_IDENTITY}"
else
    SIGN_IDENTITY="-"
    SIGN_LABEL="adhoc (missing ${REQUESTED_SIGN_IDENTITY})"
fi

ARCH_FLAGS=()
for architecture in "${ARCHITECTURES[@]}"; do
    ARCH_FLAGS+=(-arch "${architecture}")
done

mkdir -p "${PROJECT_DIR}/build"
STAGE_DIR="$(mktemp -d "${PROJECT_DIR}/build/hal-driver.XXXXXX")"
trap 'rm -rf "${STAGE_DIR}"' EXIT
STAGE_BUNDLE="${STAGE_DIR}/WhytapMicrophone.driver"
mkdir -p "${STAGE_BUNDLE}/Contents/MacOS"

echo "▶ Building WhytapMicrophone.driver (${ARCHITECTURES[*]}, macOS ${DEPLOYMENT_TARGET}+)..."
plutil -lint -s "${SOURCE_DIR}/Info.plist"
cp "${SOURCE_DIR}/Info.plist" "${STAGE_BUNDLE}/Contents/Info.plist"
# Only CoreFoundation: a HAL plug-in must not call the client HAL API (Apple
# QA1811), so it does not link CoreAudio.framework. Only the factory named in
# Info.plist is exported.
xcrun --sdk macosx clang \
    -bundle \
    "${ARCH_FLAGS[@]}" \
    -mmacosx-version-min="${DEPLOYMENT_TARGET}" \
    -std=gnu11 -O2 -Wall -Wextra \
    -fvisibility=hidden \
    -Wl,-exported_symbol,"${FACTORY_SYMBOL}" \
    -framework CoreFoundation \
    -o "${STAGE_BUNDLE}/Contents/MacOS/${EXECUTABLE_NAME}" \
    "${SOURCE_DIR}/WhytapMicrophone.c"

DRIVER_BINARY="${STAGE_BUNDLE}/Contents/MacOS/${EXECUTABLE_NAME}"
DRIVER_ARCHS="$(lipo -archs "${DRIVER_BINARY}")"
for architecture in "${ARCHITECTURES[@]}"; do
    case " ${DRIVER_ARCHS} " in
        *" ${architecture} "*) ;;
        *)
            echo "✗ WhytapMicrophone.driver lacks ${architecture} (has: ${DRIVER_ARCHS})" >&2
            exit 1
            ;;
    esac
done
if otool -L "${DRIVER_BINARY}" | grep -q "CoreAudio.framework"; then
    echo "✗ WhytapMicrophone.driver must not link CoreAudio.framework" >&2
    exit 1
fi
if [ "$(nm -gU "${DRIVER_BINARY}" | awk '{print $3}' | sort -u)" != "${FACTORY_SYMBOL}" ]; then
    echo "✗ WhytapMicrophone.driver must export only ${FACTORY_SYMBOL}" >&2
    nm -gU "${DRIVER_BINARY}" >&2
    exit 1
fi

echo "▶ Signing WhytapMicrophone.driver (${SIGN_LABEL})..."
codesign --force --sign "${SIGN_IDENTITY}" --options runtime --timestamp=none "${STAGE_BUNDLE}"
codesign --verify --strict --all-architectures "${STAGE_BUNDLE}"

rm -rf "${OUTPUT_BUNDLE}"
mv "${STAGE_BUNDLE}" "${OUTPUT_BUNDLE}"
echo "✓ Built: ${OUTPUT_BUNDLE#"${PROJECT_DIR}/"} (CFBundleVersion $(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "${OUTPUT_BUNDLE}/Contents/Info.plist"))"

if [ "${RUN_TESTS}" -eq 1 ]; then
    TEST_DIR="${PROJECT_DIR}/build/hal-driver-test"
    mkdir -p "${TEST_DIR}"
    TESTED=0
    for architecture in "${ARCHITECTURES[@]}"; do
        if ! /usr/bin/arch "-${architecture}" /usr/bin/true >/dev/null 2>&1; then
            echo "▶ Skipping the ${architecture} harness: this Mac cannot run ${architecture} code"
            continue
        fi
        HARNESS="${TEST_DIR}/loopback_test-${architecture}"
        echo "▶ Loopback harness (${architecture})..."
        xcrun --sdk macosx clang \
            -arch "${architecture}" \
            -mmacosx-version-min="${DEPLOYMENT_TARGET}" \
            -std=gnu11 -O1 -Wall -Wextra \
            -framework CoreFoundation \
            -o "${HARNESS}" \
            "${SOURCE_DIR}/Tests/loopback_test.c"
        /usr/bin/arch "-${architecture}" "${HARNESS}" "${OUTPUT_BUNDLE}"
        TESTED=$((TESTED + 1))
    done
    if [ "${TESTED}" -eq 0 ]; then
        echo "✗ No harness slice could run on this Mac" >&2
        exit 1
    fi
    echo "▶ lipo -info:"
    lipo -info "${OUTPUT_BUNDLE}/Contents/MacOS/${EXECUTABLE_NAME}"
    echo "▶ codesign -dv:"
    codesign -dv "${OUTPUT_BUNDLE}" 2>&1
fi
