import SwiftUI

/// The strip projects levels inward from the light. The open command uses
/// the same samples around its centreline. Neither view owns a hit target.
struct EdgeMeetingMeter: View {
    static let width: CGFloat = 24
    @ObservedObject var meeting: AppState
    let paused: Bool
    var side: IslandPosition?

    var body: some View {
        let samples = Self.samples(meeting.meetingRecordingLevels)
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            context.translateBy(x: center.x, y: center.y)
            if let side {
                if !side.horizontal { context.rotate(by: .degrees(90)) }
                if side == .left || side == .bottom { context.scaleBy(x: 1, y: -1) }
            }
            if paused {
                if side != nil {
                    let light = CGRect(x: -15, y: -2, width: 30, height: 4)
                    context.fill(Path(roundedRect: light, cornerRadius: 2), with: .color(.orange))
                }
                for x: CGFloat in [-3.5, 0.5] {
                    let bar = CGRect(x: x, y: side == nil ? -5 : 0, width: 3, height: side == nil ? 10 : 8)
                    context.fill(Path(roundedRect: bar, cornerRadius: 1.5), with: .color(.orange))
                }
                return
            }
            for (index, value) in samples.enumerated() {
                let x = (CGFloat(index) - CGFloat(samples.count - 1) / 2) * 3
                let height = 2 + value * (side == nil ? 12 : 7)
                let bar = CGRect(x: x - 1, y: side == nil ? -height / 2 : 0, width: 2, height: height)
                context.fill(Path(roundedRect: bar, cornerRadius: 1), with: .color(Color(red: 1, green: 0.33, blue: 0.3)))
            }
        }
        .frame(width: side == nil ? Self.width : 30, height: side == nil ? 16 : 30)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// The recorder pads history with its floor. Silence remains flat.
    static func samples(_ levels: [Double]) -> [CGFloat] {
        let floor = IslandMeetingRecordingSlot.minimumVisibleLevel
        return IslandMeetingRecordingSlot.displayLevels(levels).suffix(8).map { raw in
            let level = IslandMeetingRecordingSlot.normalizedLevel(raw)
            return CGFloat(sqrt((level - floor) / (1 - floor)))
        }
    }
}
