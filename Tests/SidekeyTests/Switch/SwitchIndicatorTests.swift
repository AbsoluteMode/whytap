import SwiftUI
import XCTest
@testable import Sidekey

@MainActor
final class SwitchIndicatorTests: XCTestCase {
    func testEveryActionFitsBothCompactSurfaces() throws {
        let actions: [TypeHelperOptions] = [
            .layout, .typos, .punctuation, [.layout, .typos],
            [.layout, .punctuation], [.typos, .punctuation], .all
        ]
        var statuses = actions.map {
            LayoutSwitchIslandStatus(label: $0.contains(.layout) ? "RU" : nil, undoable: true,
                                     token: 1, action: .correction($0))
        }
        statuses += [.init(label: nil, undoable: true, token: 2, action: .undoEarlier),
                     .init(label: "EN", undoable: false, token: 3, action: .undo),
                     .init(label: nil, undoable: false, token: 4, action: .undo)]
        for icon in ["delete.left", "checkmark", "arrow.uturn.backward"] {
            XCTAssertNotNil(NSImage(systemSymbolName: icon, accessibilityDescription: nil))
        }
        for width in [IslandFrameLayout.rightSideWidth, 46] {
            for status in statuses {
                for undoable in status.undoable ? [true, false] : [false] {
                    var sample = status
                    sample.undoable = undoable
                    let image = ImageRenderer(content: IslandLayoutSwitchStatusView(status: sample))
                    image.proposedSize = ProposedViewSize(width: width, height: 32)
                    image.scale = 2
                    let size = try XCTUnwrap(image.nsImage).size
                    XCTAssertGreaterThan(size.width, 6, "\(sample)")
                    XCTAssertLessThanOrEqual(size.width, width, "\(sample)")
                    XCTAssertLessThanOrEqual(size.height, 29, "\(sample)")
                }
            }
        }
        guard let path = ProcessInfo.processInfo.environment["SWITCH_RENDER_DIR"] else { return }
        let strip = VStack(spacing: 8) {
            ForEach(statuses.indices, id: \.self) { index in
                HStack(spacing: 12) {
                    ForEach([70, 46], id: \.self) { width in
                        IslandLayoutSwitchStatusView(status: statuses[index])
                            .frame(width: CGFloat(width), height: 32)
                            .padding(.horizontal, 6)
                            .background(.black, in: RoundedRectangle(cornerRadius: 12))
                    }
                }
            }
        }.padding(12).background(.gray.opacity(0.15))
        let rendering = ImageRenderer(content: strip)
        rendering.scale = 3
        let rep = NSBitmapImageRep(cgImage: try XCTUnwrap(rendering.cgImage))
        try XCTUnwrap(rep.representation(using: .png, properties: [:]))
            .write(to: URL(fileURLWithPath: path).appendingPathComponent("type-helper-indicators.png"))
    }
}
