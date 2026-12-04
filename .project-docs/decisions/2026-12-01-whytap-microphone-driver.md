---
id: whytap-microphone-driver-2026-12-01
type: decision
title: Whytap Microphone is Whytap's own HAL plug-in with a hidden Feed device, installed only when the user asks
summary: Call apps record from "Whytap Microphone", an input device published by an AudioServerPlugIn written for Whytap in plain C; Whytap plays its mix into a hidden output device of the same plug-in on the same clock and the driver copies it across. No BlackHole or Background Music code, no DriverKit, no daemon or IPC; the app installs the bundle into /Library/Audio/Plug-Ins/HAL with one administrator prompt and restarts coreaudiod.
status: proposed
tags: [audio, translation, calls, virtual-device, hal-plugin, coreaudio, installer, licensing, packaging]
canonical_for: [whytap-microphone, whytap-microphone-driver, hal-plugin-install]
verified_at: 2026-12-01
sources:
  - type: user-confirmed
    reference: On 2026-12-01 the task for translating the user's own speech in calls fixed the design. A virtual input "Whytap Microphone" for Zoom, Meet, Teams and Telegram; one own AudioServerPlugIn with two devices on one clock and one ring buffer; a hidden output-only Feed device opened by UID; no BlackHole (GPL-3.0) or Background Music (GPL-2.0) code; installer steps remove, ditto, xattr -cr, root:wheel, 755, killall coreaudiod; passthrough in the app. Open for the maintainer's review.
    confirmed_at: 2026-12-01
  - type: research
    reference: Research notes "macOS virtual microphone for meeting apps" (state November 2026), sections 1 (HAL plug-ins, installation failures on macOS 15 and 26), 2 (AudioDriverKit), 4 (licensing) and 6 (audio engineering).
    confirmed_at: 2026-12-01
  - type: repository
    reference: Drivers/WhytapMicrophone/WhytapMicrophone.c
    confirmed_at: 2026-12-01
  - type: repository
    reference: Drivers/WhytapMicrophone/Tests/loopback_test.c
    confirmed_at: 2026-12-01
  - type: repository
    reference: scripts/build-hal-driver.sh
    confirmed_at: 2026-12-01
  - type: repository
    reference: Sources/Sidekey/VoiceTranslation/WhytapMicrophoneDevice.swift
    confirmed_at: 2026-12-01
  - type: repository
    reference: Sources/Sidekey/VoiceTranslation/WhytapMicrophoneInstaller.swift
    confirmed_at: 2026-12-01
  - type: repository
    reference: Tests/SidekeyTests/VoiceTranslation/
    confirmed_at: 2026-12-01
related: [2026-10-20-translation-tools.md, 2026-10-21-developer-id-team-signing.md]
---

## Context

Translating the user's own speech in a call needs the call app to hear
Whytap's mix (the user's voice turned down plus the translated speech)
instead of the real microphone. macOS lets another app pick an input device
only if a driver publishes one. Apple's answer for virtual devices is still
an AudioServerPlugIn (a Core Audio HAL plug-in) in
`/Library/Audio/Plug-Ins/HAL`; AudioDriverKit is for physical hardware, and
its audio entitlement is not granted for virtual devices (WWDC21 10190;
Apple forum answers in March 2025 and January 2026). A Core Audio tap plus a
public aggregate device works in a lab, but the device disappears with the
app, adds latency and is untested with call apps.

The known open-source loopback drivers are GPL: BlackHole (GPL-3.0, with
"all rights reserved" binaries and branding) and Background Music (GPL-2.0).
Whytap is MIT.

## Decision

- **Our own plug-in in plain C.** `Drivers/WhytapMicrophone/WhytapMicrophone.c`
  is written directly against `<CoreAudio/AudioServerPlugIn.h>` for Whytap
  and carries the repository's MIT license. It contains no code from
  BlackHole, Background Music or Apple's sample drivers (their READMEs were
  read for behaviour only), so no further license text ships with it.
  libASPL (MIT, C++) was not needed for two fixed devices.
- **Loopback through a hidden Feed.** One plug-in publishes two devices that
  report one clock domain and compute zero time stamps from one anchor and
  rate:
  - "Whytap Microphone" (`com.rootwise.sidekey.microphone.input`): visible,
    input only, manufacturer "Whytap", transport type virtual, may become the
    default input if the user picks it.
  - "Whytap Microphone Feed" (`com.rootwise.sidekey.microphone.feed`):
    output only, `kAudioDevicePropertyIsHidden` = 1, never a default or
    system output (system sound must never reach the call).
  Whytap finds the Feed with `kAudioHardwarePropertyTranslateUIDToDevice`
  and plays its mix into it. The Feed's WriteMix stores frames in a 65,536
  frame ring indexed by sample time; the Microphone's ReadInput returns the
  frames stored for exactly its sample times. Each slot remembers the sample
  time it holds, so a slot from an earlier pass of the ring, an earlier
  timeline or a stopped Feed reads as silence: the Microphone never replays
  stale audio. When the Feed's last client stops, the ring is cleared. The
  first IO on either device starts the timeline; a device that joins later
  uses it.
- **Format.** 2 channels of interleaved Float32, 48 kHz (default) and
  44.1 kHz, both devices always at one rate: a rate set on either device is
  requested from the Host for both. Zero time stamp period 16,384 frames
  (the header's minimum is 10,923), safety offset 32 frames, latency 0.
- **Nothing but samples.** No network, file, shared memory, Mach or XPC
  service, daemon or LaunchDaemon. The plug-in does not link
  CoreAudio.framework: QA1811 forbids the client HAL API inside the plug-in,
  so it cannot open the real microphone. Passthrough (the user's raw voice
  when translation is off) and all mixing happen in the app.
- **Bundle.** `WhytapMicrophone.driver`, `CFBundleIdentifier`
  `com.rootwise.sidekey.microphone`, its own factory UUID, `CFBundleVersion`
  an integer from 1 that grows with every driver change. Universal
  (arm64 + x86_64), macOS 14.2+, exporting only the factory. Built by
  `scripts/build-hal-driver.sh` with clang (not SwiftPM), signed with the
  hardened runtime; `dev-run.sh` and `build-dmg.sh` copy it to
  `Contents/Resources/WhytapMicrophone.driver`, and the release build signs
  it with the release identity before the app (notarization requires every
  Mach-O inside the app to be signed).
- **Install only on request, with one administrator prompt.**
  `WhytapMicrophoneInstaller` runs, through `NSAppleScript` "do shell script
  … with administrator privileges": remove any installed bundle, `ditto` the
  app's copy into `/Library/Audio/Plug-Ins/HAL/`, `xattr -cr`,
  `chown -R root:wheel`, `chmod -R 755`, `killall coreaudiod`. It then waits
  up to 10 s for both devices; if they do not appear it reports that a
  restart of the Mac is needed. Uninstall removes the bundle and restarts
  coreaudiod. Every path is single-quoted; the script runs only fixed
  system tools.
- **Status in the app.** `WhytapMicrophoneDevice` finds both devices by UID,
  compares the installed `CFBundleVersion` with the app's copy (older means
  "update"; newer is kept, never downgraded) and watches
  `kAudioDevicePropertyDeviceIsRunningSomewhere` on the Microphone to know
  whether a call app records from it. Files on disk without loaded devices,
  or loaded devices without files, read as "restart needed".

## Why

- An own plug-in keeps Whytap all MIT, lets the device carry Whytap's name
  and UIDs, and avoids asking users to install BlackHole (its name, its
  forced-reboot installer, its license terms for non-GPL projects).
- The hidden Feed is the simplest data path that needs no IPC: the app opens
  an ordinary output device, and the sandboxed plug-in host never has to
  reach a process in the user's session. A loopback in the driver adds about
  one IO buffer of latency.
- Installer steps come from the 2025–2026 failures. Overwriting a loaded
  plug-in in place got it killed at load on macOS 15 ("Code Signature
  Invalid", cached mtime no longer matching); removing it and copying with
  `ditto`, which keeps modification times, fixed it. A foreign extended
  attribute made macOS 26 skip a correctly signed driver without an error;
  `xattr -cr` fixed it. A HAL driver replaced without restarting coreaudiod
  left `mediaremoted` spinning for days. `launchctl kickstart` is refused
  under SIP, so `killall` restarts coreaudiod. BlackHole and Apple's sample
  ask for a reboot; when restarting coreaudiod is not enough, the app says
  so instead of retrying.
- Restarting coreaudiod pauses every app's sound for a moment, which is why
  the installer runs only when the user asks.

## Rejected

- **Bundle or fork BlackHole:** GPL-3.0 code in an MIT app, plus trademark
  limits on its name; a separate license costs money and review.
- **Ask the user to install BlackHole:** wrong device name, a forced reboot
  and a second vendor in the support path.
- **DriverKit (AudioDriverKit):** no distribution entitlement for virtual
  devices, plus a System Extension approval flow.
- **Tap plus public aggregate device, no driver:** the device vanishes when
  Whytap quits or crashes (the call loses its microphone), about 32 ms extra
  latency, untested with call apps.
- **XPC or shared memory from the app to the plug-in:** the plug-in host
  runs outside the user's session, which would need a root daemon; the Feed
  device needs nothing.
- **Mixing or passthrough in the driver:** the plug-in may not use the
  client HAL API, so it cannot read the real microphone.

## What was tested

`scripts/build-hal-driver.sh --test` builds the bundle and runs
`Drivers/WhytapMicrophone/Tests/loopback_test.c` for arm64 and, under
Rosetta, x86_64. The harness loads the bundle with dlopen and CFPlugIn,
initializes it with a fake host and checks, through the driver interface
only: one factory for the AudioServerPlugIn type, two devices with the
expected names, UIDs, manufacturer, visibility, directions, transport type,
clock domain and default-device rules; 2-channel Float32 at 48 kHz with
44.1 kHz available; a rate change requested and applied for both devices;
equal zero time stamps on both; the Feed's WriteMix read back bit for bit by
the Microphone's ReadInput at the same sample times (also across the ring's
end); silence for unwritten times, one ring later, after the Feed stops and
on a new timeline. A copy of the driver whose ring ignores the stored sample
time fails three of those checks. The Swift tests use a fake HAL and a fake
privileged runner: no test asks for a password, touches `/Library` or
restarts coreaudiod.

## Limits

- Not yet verified with coreaudiod: loading the installed plug-in on macOS
  14, 15 and 26, the devices in Audio MIDI Setup, Zoom, Meet (Chrome,
  Safari), Teams, Telegram and FaceTime picking "Whytap Microphone", the
  latency of the loopback and the installer's prompt and coreaudiod restart.
  FaceTime is the riskiest (a known BlackHole report on macOS 15).
- The app cannot tell which plug-in version coreaudiod has loaded, only
  which one is on disk: after an update whose coreaudiod restart failed,
  "installed" can describe the old driver until the Mac restarts.
- The installer runs `NSAppleScript` on the main thread, which waits while
  the password dialog is open.
- There is no user interface yet; the Feed is not fed yet.
