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

enum IslandUpdateHover: Equatable {
    case button(IslandHoverHitTargetID.UpdateAction)
    case gap
}

/// AppKit coordinates. The icon and spinner share a fixed footprint, even
/// when Not now is hidden. Restart retains the separate corner control.
// WHY: docs/DESIGN.md — Update actions and first mouse.
struct IslandUpdateGeometry: Equatable {
    let stage: IslandUpdateAvailablePillStage
    let edge: IslandPosition
    static let iconSize: CGFloat = 32
    static let closeSize: CGFloat = 22
    static let closeGap: CGFloat = 5
    var isIcon: Bool { stage != .readyToInstall }
    var width: CGFloat { isIcon ? Self.iconSize : 88 }
    var height: CGFloat { isIcon ? Self.iconSize : 38 }

    // The hit region is centered on the primary button. Its transparent
    // padding keeps the primary centered when the close button appears.
    var canvas: CGSize {
        isIcon ? CGSize(width: width + 2 * (Self.closeGap + Self.closeSize), height: height)
               : CGSize(width: 100, height: 43)
    }

    private func secondaryFrame(in face: CGRect) -> CGRect {
        let dx = isIcon ? (width + Self.closeSize) / 2 + Self.closeGap : 39
        // Keep the arrow flush with the light. Only the close disc goes inward.
        let centerX = isIcon && edge == .left ? face.midX + dx : face.midX - dx
        return CGRect(x: centerX - Self.closeSize / 2,
                      y: face.midY + (isIcon ? 0 : 13) - Self.closeSize / 2,
                      width: Self.closeSize, height: Self.closeSize)
    }

    func close(in face: CGRect) -> CGRect {
        stage == .downloading ? .null : secondaryFrame(in: face)
    }

    func footprint(in face: CGRect) -> CGRect {
        face.union(secondaryFrame(in: face))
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

    /// Crossing the gap keeps the close control visible, but only the
    /// circles may intercept a click. A hidden close control cannot open itself.
    func hover(at point: CGPoint, in face: CGRect, revealed: Bool) -> IslandUpdateHover? {
        if let action = action(at: point, in: face) {
            if action == .skip && !revealed { return nil }
            return .button(action)
        }
        guard stage == .available, revealed, footprint(in: face).contains(point) else { return nil }
        return .gap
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
    @State private var hovered: IslandUpdateHover?
    @FocusState private var focus: IslandHoverHitTargetID.UpdateAction?
    @Environment(\.isEnabled) private var enabled

    private var ready: Bool { geometry.stage == .readyToInstall }

    var body: some View {
        let size = geometry.canvas
        let face = CGRect(x: (size.width - geometry.width) / 2, y: 0,
                          width: geometry.width, height: geometry.height)
        let close = geometry.close(in: face)
        ZStack(alignment: .bottom) {
            if geometry.stage == .downloading {
                // Retain the render-server animation during Sparkle's main-thread work.
                IslandUpdateSpinner()
                    .frame(width: 16, height: 16)
                    .frame(width: face.width, height: face.height)
                    .confirmationSurface(radius: geometry.height / 2)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Downloading update, version \(displayVersion)")
                    .allowsHitTesting(false)
            } else {
                let primary: IslandHoverHitTargetID.UpdateAction = ready ? .install : .download
                let secondary: IslandHoverHitTargetID.UpdateAction = ready ? .later : .skip
                let reason = ready ? restartDeferralReason : nil
                IslandUpdatePillAction(title: geometry.stage.primaryLabel, geometry: geometry, isClose: false,
                    hovered: hovered == .button(primary), focused: focus == primary, hitBridge: hitBridge, target: primary,
                    action: ready ? onInstall : onDownload)
                    .focused($focus, equals: primary)
                    .accessibilityLabel(ready ? "Restart to update" : "Update")
                    .accessibilityValue("Version \(displayVersion)")
                    .accessibilityHint(reason ?? "")
                    .accessibilityActions {
                        if !ready { Button("Not now", action: onSkip) }
                    }
                    .help(reason ?? (ready ? "Restart to apply the downloaded update" : "Update Whytap to version \(displayVersion)"))
                    .disabled(reason != nil)
                    // A temporary deferral invalidates a held Restart even if
                    // the activity ends before mouse-up. Leave Later in place.
                    .id(reason != nil)

                if ready || (enabled && (hovered != nil || focus != nil)) {
                    IslandUpdatePillAction(title: ready ? "Later" : "Not now", geometry: geometry, isClose: true,
                        hovered: hovered == .button(secondary), focused: focus == secondary,
                        hitBridge: hitBridge, target: secondary, action: ready ? onLater : onSkip)
                        .focused($focus, equals: secondary)
                        .help(ready ? "Later" : "Not now")
                        .accessibilityHint(ready ? "Cancel this installation." : "Hide until the next launch.")
                        .offset(x: close.midX - face.midX, y: -close.minY)
                }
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
    let geometry: IslandUpdateGeometry
    let isClose: Bool
    let hovered: Bool
    let focused: Bool
    let hitBridge: IslandHoverHitBridge
    let target: IslandHoverHitTargetID.UpdateAction
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            if isClose {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .bold))
                    .frame(width: IslandUpdateGeometry.closeSize, height: IslandUpdateGeometry.closeSize)
                    .contentShape(Circle())
            } else if target == .download {
                Image(systemName: "arrow.down.to.line")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: IslandUpdateGeometry.iconSize, height: IslandUpdateGeometry.iconSize)
                    .contentShape(Circle())
            } else {
                Text(title).font(.system(size: 13.5, weight: .semibold))
                    .frame(width: geometry.width, height: geometry.height)
                    .contentShape(Capsule())
            }
        }
        .buttonStyle(IslandUpdatePillActionStyle(radius: (isClose ? IslandUpdateGeometry.closeSize : geometry.height) / 2,
                                                hovered: hovered, focused: focused))
        .focusEffectDisabled()
        .accessibilityLabel(title)
        .islandHoverHitTarget(bridge: hitBridge, id: .init(update: target), context: hitBridge.context, action: action)
    }
}

struct IslandUpdatePillActionStyle: ButtonStyle {
    let radius: CGFloat
    let hovered: Bool
    let focused: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.islandHoverNativePressed) private var nativePressed

    func makeBody(configuration: Configuration) -> some View {
        let pressed = enabled && (configuration.isPressed || nativePressed)
        let lit = enabled && (hovered || pressed)
        configuration.label
            .foregroundStyle(.white.opacity(enabled ? 1 : 0.46))
            .background {
                ConfirmationSurface(radius: radius,
                                    lit: lit || (enabled && focused), pressed: pressed, focused: enabled && focused)
            }
    }
}
