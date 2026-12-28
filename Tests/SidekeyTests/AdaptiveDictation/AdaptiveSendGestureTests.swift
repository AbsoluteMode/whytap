import AppKit
import ApplicationServices
import XCTest
@testable import Sidekey

final class AdaptiveSendGestureTests: XCTestCase {
    func testReturnAndKeypadEnterAllowCommandButExcludeLineBreaksAndRepeats() {
        for code: UInt16 in [36, 76] {
            XCTAssertTrue(AdaptiveSendGesture.isEnter(code, modifiers: [], repeating: false))
            XCTAssertTrue(AdaptiveSendGesture.isEnter(code, modifiers: [.command, .numericPad], repeating: false))
            XCTAssertFalse(AdaptiveSendGesture.isEnter(code, modifiers: [.shift], repeating: false))
            XCTAssertFalse(AdaptiveSendGesture.isEnter(code, modifiers: [.command, .option], repeating: false))
            XCTAssertFalse(AdaptiveSendGesture.isEnter(code, modifiers: [], repeating: true))
        }
        XCTAssertFalse(AdaptiveSendGesture.isEnter(51, modifiers: [], repeating: false))
    }

    func testRecognizesOnlyKnownSendActionsWithOptionalShortcutHints() {
        for label in ["Send", " Send message (Enter) ", "Send prompt", "Submit", "SUBMIT PROMPT",
                      "Отправить", "отправить сообщение (⌘↩)", "Отправить запрос"] {
            XCTAssertTrue(AdaptiveSendGesture.isSendLabel(label), label)
        }
        for label in ["", "Delete", "Send later", "Send file", "Resend", "Отправить позже", "Отправить фото"] {
            XCTAssertFalse(AdaptiveSendGesture.isSendLabel(label), label)
        }
    }

    func testClickOnIconMatchesNearestButtonOnlyInsideWatchedProcess() {
        let icon = [kAXRoleAttribute: kAXImageRole]
        let other = [kAXRoleAttribute: kAXButtonRole, kAXTitleAttribute: "Delete"]
        func matches(_ path: [[String: String]], foreignNode: Int? = nil) -> Bool {
            AdaptiveSendGesture.matchesButton(0, pid: 42, owner: { $0 == foreignNode ? 99 : 42 }, string: { i, key in
                XCTAssertNotEqual(i, foreignNode)
                if key != kAXRoleAttribute { XCTAssertEqual(path[i][kAXRoleAttribute], kAXButtonRole) }
                return path[i][key]
            }, parent: { $0 + 1 < path.count ? $0 + 1 : nil })
        }
        for key in [kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute] {
            let send = [kAXRoleAttribute: kAXButtonRole, key: "Send"]
            XCTAssertTrue(matches([send]))
            XCTAssertTrue(matches([icon, icon, icon, send]))
            XCTAssertFalse(matches([icon, icon, icon, icon, send]))
            XCTAssertFalse(matches([icon, other, send]))
            XCTAssertFalse(matches([icon, send], foreignNode: 1))
            XCTAssertFalse(matches([[kAXRoleAttribute: kAXTextFieldRole, key: "Send"]]))
        }
    }
}
