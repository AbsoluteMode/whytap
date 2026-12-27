import SwiftUI

enum IslandUpdateAvailablePillStage: Equatable {
    case available, downloading, readyToInstall

    init(_ stage: PendingUpdate.Stage) {
        switch stage {
        case .available: self = .available
        case .downloading: self = .downloading
        case .readyToInstall: self = .readyToInstall
        }
    }

    var primaryLabel: String {
        switch self {
        case .available: "Update"
        case .downloading: ""
        case .readyToInstall: "Restart"
        }
    }
}

/// All rectangles are in bottom-left coordinates. The host reserves five
/// points above the face so the close button can straddle the top arc.
// WHY: docs/DESIGN.md — Update actions and first mouse.
struct IslandUpdateGeometry: Equatable {
    let stage: IslandUpdateAvailablePillStage
    let mirrored: Bool
    static let width: CGFloat = 88
    static let height: CGFloat = 38
    static let closeSize: CGFloat = 22
    static let canvas = CGSize(width: 100, height: 43)

    func close(in face: CGRect) -> CGRect {
        guard stage != .downloading else { return .null }
        return CGRect(x: face.midX + (mirrored ? -39 : 39) - Self.closeSize / 2,
                      y: face.midY + 13 - Self.closeSize / 2,
                      width: Self.closeSize, height: Self.closeSize)
    }

    /// The same visible shapes are used for window routing, rollover and
    /// captured presses. The disc owns every point where the two overlap.
    static func contains(_ point: CGPoint, in rect: CGRect) -> Bool {
        guard rect.contains(point) else { return false }
        let radius = rect.height / 2
        let dx = max(0, abs(point.x - rect.midX) - (rect.width / 2 - radius))
        return hypot(dx, point.y - rect.midY) <= radius
    }

    func action(at point: CGPoint, in face: CGRect) -> IslandHoverHitTargetID.UpdateAction? {
        guard stage != .downloading else { return nil }
        if Self.contains(point, in: close(in: face)) { return stage == .available ? .skip : .later }
        if Self.contains(point, in: face) { return stage == .available ? .download : .install }
        return nil
    }
}

struct IslandUpdateAvailablePill: View {
    let displayVersion: String
    let geometry: IslandUpdateGeometry
    let onDownload: () -> Void
    let onSkip: () -> Void
    let onInstall: () -> Void
    let onLater: () -> Void
    let restartDeferralReason: String?
    let hitBridge: IslandHoverHitBridge
    @State private var hovered: IslandHoverHitTargetID.UpdateAction?

    private var ready: Bool { geometry.stage == .readyToInstall }

    var body: some View {
        let size = IslandUpdateGeometry.canvas
        let face = CGRect(x: (size.width - IslandUpdateGeometry.width) / 2, y: 0,
                          width: IslandUpdateGeometry.width, height: IslandUpdateGeometry.height)
        let close = geometry.close(in: face)
        ZStack(alignment: .bottom) {
            if geometry.stage == .downloading {
                // Retain the render-server animation during Sparkle's main-thread work.
                IslandUpdateSpinner()
                    .frame(width: 16, height: 16)
                    .frame(width: face.width, height: face.height)
                    .background(EdgePanelSurface(capsule: true))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Downloading update, version \(displayVersion)")
                    .allowsHitTesting(false)
            } else {
                let primary: IslandHoverHitTargetID.UpdateAction = ready ? .install : .download
                let secondary: IslandHoverHitTargetID.UpdateAction = ready ? .later : .skip
                let reason = ready ? restartDeferralReason : nil
                IslandUpdatePillAction(title: geometry.stage.primaryLabel, isClose: false,
                    hovered: hovered == primary, hitBridge: hitBridge, target: primary,
                    action: ready ? onInstall : onDownload)
                    .accessibilityLabel(ready ? "Restart to update" : "Update")
                    .accessibilityValue("Version \(displayVersion)")
                    .accessibilityHint(reason ?? "")
                    .help(reason ?? (ready ? "Restart to apply the downloaded update" : "Download version \(displayVersion)"))
                    .disabled(reason != nil)
                    // A temporary deferral invalidates a held Restart even if
                    // the activity ends before mouse-up. Leave Later in place.
                    .id(reason != nil)

                IslandUpdatePillAction(title: ready ? "Later" : "Not now", isClose: true,
                    hovered: hovered == secondary, hitBridge: hitBridge, target: secondary,
                    action: ready ? onLater : onSkip)
                    .help(ready ? "Later" : "Not now")
                    .accessibilityHint(ready ? "Cancel this installation." : "Hide until the next launch.")
                    .offset(x: close.midX - face.midX, y: -close.minY)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .bottom)
        .islandHoverHitRegion(bridge: hitBridge, surface: .update)
        .onReceive(hitBridge.updateHover) { hovered = $0 }
        .accessibilityElement(children: .contain)
    }
}

private struct IslandUpdatePillAction: View {
    let title: String
    let isClose: Bool
    let hovered: Bool
    let hitBridge: IslandHoverHitBridge
    let target: IslandHoverHitTargetID.UpdateAction
    let action: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        Button(action: action) {
            if isClose {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .bold))
                    .frame(width: IslandUpdateGeometry.closeSize, height: IslandUpdateGeometry.closeSize)
                    .contentShape(Circle())
            } else {
                Text(title).font(.system(size: 13.5, weight: .semibold))
                    .frame(width: IslandUpdateGeometry.width, height: IslandUpdateGeometry.height)
                    .contentShape(Capsule())
            }
        }
        .buttonStyle(IslandUpdatePillActionStyle(isClose: isClose, hovered: hovered, focused: focused))
        .focused($focused)
        .focusEffectDisabled()
        .accessibilityLabel(title)
        .islandHoverHitTarget(bridge: hitBridge, id: .init(update: target), context: hitBridge.context, action: action)
    }
}

struct IslandUpdatePillActionStyle: ButtonStyle {
    let isClose: Bool
    let hovered: Bool
    let focused: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.islandHoverNativePressed) private var nativePressed

    func makeBody(configuration: Configuration) -> some View {
        let pressed = enabled && (configuration.isPressed || nativePressed)
        let lit = enabled && (hovered || pressed)
        let highlight = Color.white.opacity(pressed ? 0.68 : 0.96)
        configuration.label
            .foregroundStyle(lit ? Color.black.opacity(0.92) : Color.white.opacity(enabled ? 0.98 : 0.42))
            .background {
                if isClose {
                    Circle().fill(Color(white: lit ? (pressed ? 0.72 : 0.96) : 0.075))
                        .overlay(Circle().strokeBorder(focused && lit ? .black : .white.opacity(focused ? 1 : 0.32),
                                                   lineWidth: focused ? 1.7 : 0.7))
                } else {
                    EdgePanelSurface(capsule: true)
                    Capsule().fill(lit ? highlight : .white.opacity(focused ? 0.1 : 0))
                    if focused { Capsule().inset(by: 2).stroke(lit ? .black : .white, lineWidth: 1.6) }
                }
            }
    }
}
