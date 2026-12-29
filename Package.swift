// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "Whytap",
    // macOS 14.2 (Sonoma) is the deployment floor — matches
    // `LSMinimumSystemVersion` in `Resources/Info.plist.template`. 14.2
    // (not 14.0) because Meeting Notes' system-audio capture uses the
    // CoreAudio process-tap API (`AudioHardwareCreateProcessTap`,
    // introduced in macOS 14.2). The voice/agent orb is `BlobShape` (a
    // custom SwiftUI `Shape`), not the macOS 15 `MeshGradient` an earlier
    // iteration used, so the render path no longer pins us to macOS 15.
    // Any newer-SDK call is guarded by `if #available`; the Swift
    // availability checker enforces that against the deployment target.
    platforms: [.macOS("14.2")],
    products: [
        // One app library ("Sidekey", module name unchanged so the test
        // target and its hundreds of `@testable import Sidekey` files stay
        // untouched) plus a thin executable shim. NB: the built binary is
        // `.build/<config>/SidekeyApp` (SwiftPM names binaries after the
        // target); `build-dmg.sh` renames it to `Sidekey` when assembling
        // the .app so `CFBundleExecutable` stays stable.
        .executable(name: "Sidekey", targets: ["SidekeyApp"]),
        // Command-line helper for the Case secrets manager. Depends only on
        // WhytapCaseKit (never on Sidekey) so it stays small.
        .executable(name: "whytap", targets: ["WhytapCLI"])
    ],
    dependencies: [
        // Sparkle 2 — auto-update framework.
        // 2.9.x is the current stable line (latest at pin time: 2.9.1, March 2026).
        // .upToNextMinor pins minor (no major bumps without explicit review)
        // while still letting Dependabot bring in patch fixes.
        .package(url: "https://github.com/sparkle-project/Sparkle.git", .upToNextMinor(from: "2.9.1")),

        // FluidAudio — Silero VAD (Apache-2.0) running on the Apple Neural
        // Engine. Used by Stage 2's `SystemAudioVADProbe` to detect speech
        // in the explicit meeting-recording audio stream. Picked over
        // Apple's `SpeechDetector` because the latter requires macOS 26
        // (Tahoe) and Sidekey's deployment floor is macOS 14.
        // Pin: 0.14.6 (released 2026-05-17, the latest stable tag at the
        // time Stage 1a landed; verified via GitHub Releases API).
        // `.upToNextMinor` is intentionally strict — FluidAudio is still
        // pre-1.0 so we treat minor bumps as breaking and gate them on
        // an explicit review.
        .package(url: "https://github.com/FluidInference/FluidAudio.git", .upToNextMinor(from: "0.14.6"))
    ],
    targets: [
        // App library — all application code. Entry lives in
        // `SidekeyAppMain.run()`.
        // Shared protocol + masker for the app and the `whytap` CLI.
        // Must not depend on Sidekey.
        .target(
            name: "WhytapCaseKit",
            path: "Sources/WhytapCaseKit"
        ),
        .target(
            name: "Sidekey",
            dependencies: [
                "WhytapAudioTap",
                "WhytapCaseKit",
                "WhytapWriting",
                .product(name: "Sparkle", package: "Sparkle"),
                .product(name: "FluidAudio", package: "FluidAudio")
            ],
            path: "Sources/Sidekey"
        ),
        // Pure in-process inference. The optional model is never bundled.
        .target(
            name: "WhytapWriting",
            swiftSettings: [.unsafeFlags(["-Xcc", "-DACCELERATE_NEW_LAPACK"])]
        ),
        // Keep AVFAudio's tap-install exception inside Objective-C.
        .target(name: "WhytapAudioTap"),
        // The binary users install as Whytap.
        .executableTarget(
            name: "SidekeyApp",
            dependencies: ["Sidekey"],
            path: "Sources/SidekeyApp"
        ),
        // The onboarding as a standalone window with fake providers and
        // permissions, for review (scripts/onboarding-preview.sh). Never
        // packaged: build-dmg.sh builds only the Sidekey and whytap products.
        // Its fake providers, catalogs and permissions, apart from the app's
        // module so they can never reach a Whytap build; @testable for the
        // app's internal protocols (debug builds only, like the tests).
        .target(
            name: "OnboardingPreviewKit",
            dependencies: ["Sidekey"],
            path: "Sources/OnboardingPreviewKit"
        ),
        .executableTarget(
            name: "OnboardingPreview",
            dependencies: ["OnboardingPreviewKit"],
            path: "Sources/OnboardingPreview"
        ),
        .executableTarget(
            name: "WhytapCLI",
            dependencies: ["WhytapCaseKit"],
            path: "Sources/WhytapCLI"
        ),
        .testTarget(
            name: "WhytapCaseKitTests",
            dependencies: ["WhytapCaseKit"],
            path: "Tests/WhytapCaseKitTests"
        ),
        // Test-only load hook: installs the guards that keep test runs from
        // playing the system alert sound (Tests/SidekeyTests/Support/SystemSoundGuard.swift)
        // and from putting windows on screen (Tests/SidekeyTests/Support/OnScreenWindowGuard.swift).
        .target(
            name: "SidekeyTestBootstrap",
            path: "Tests/SidekeyTestBootstrap"
        ),
        .testTarget(
            name: "SidekeyTests",
            dependencies: ["Sidekey", "OnboardingPreviewKit", "SidekeyTestBootstrap"],
            path: "Tests/SidekeyTests"
        )
    ],
    // Pin the package to Swift 5 language mode. The swift-tools-version 6.0
    // manifest is what enables the `swiftLanguageModes:` parameter below;
    // without it the package would default to Swift 6 and turn the existing
    // codebase's actor-isolation patterns into hard errors. A separate task
    // can opt the package into Swift 6 mode after the actor boundaries get
    // audited.
    swiftLanguageModes: [.v5]
)
