import SwiftUI

/// The strip projects levels inward from the light without a hit target.
struct EdgeMeetingMeter: View {
    @ObservedObject var meeting: AppState
    let paused: Bool
    let side: IslandPosition

    var body: some View {
        let vertical = !side.horizontal
        let samples = Self.samples(meeting.meetingRecordingLevels, count: vertical ? 10 : 8)
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            context.translateBy(x: center.x, y: center.y)
            if vertical { context.rotate(by: .degrees(90)) }
            if side == .left || side == .bottom { context.scaleBy(x: 1, y: -1) }
            if paused {
                let light = CGRect(x: -15, y: -2, width: 30, height: 4)
                context.fill(Path(roundedRect: light, cornerRadius: 2), with: .color(.orange))
                for x: CGFloat in [-3.5, 0.5] {
                    let bar = CGRect(x: x, y: 0, width: 3, height: 8)
                    context.fill(Path(roundedRect: bar, cornerRadius: 1.5), with: .color(.orange))
                }
                return
            }
            for (index, value) in samples.enumerated() {
                let x = Self.barCenter(index, count: samples.count, vertical: vertical)
                let height = 2 + value * 7
                let bar = CGRect(x: x - 1, y: 0, width: 2, height: height)
                context.fill(Path(roundedRect: bar, cornerRadius: 1), with: .color(Color(red: 1, green: 0.33, blue: 0.3)))
            }
        }
        .frame(width: 30, height: 30)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// Preserve the original eight positions. On side edges only, place
    /// the two extra 2 pt strokes flush with the ends of the 30 pt light.
    static func barCenter(_ index: Int, count: Int, vertical: Bool) -> CGFloat {
        let end = EdgeFanLayout.lightLength / 2 - 1
        if vertical && index == 0 { return -end }
        if vertical && index == count - 1 { return end }
        return (CGFloat(index) - CGFloat(count - 1) / 2) * 3
    }

    /// The recorder pads history with its floor. Silence remains flat.
    static func samples(_ levels: [Double], count: Int = 8) -> [CGFloat] {
        let floor = IslandMeetingRecordingSlot.minimumVisibleLevel
        return IslandMeetingRecordingSlot.displayLevels(levels).suffix(count).map { raw in
            let level = IslandMeetingRecordingSlot.normalizedLevel(raw)
            return CGFloat(sqrt((level - floor) / (1 - floor)))
        }
    }
}
