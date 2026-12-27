import AppKit
import ApplicationServices
import XCTest
@testable import Sidekey

final class TranslationSelectionTests: XCTestCase {
    func testReadsSelectedTextFromEditableAndReadOnlyElementsWithoutReadingTheirValue() {
        for role in [kAXTextAreaRole, kAXStaticTextRole, "AXWebArea"] {
            let result = TranslationSelection.selectedText(attribute: { name in
                switch name {
                case kAXRoleAttribute: return role as CFString
                case kAXSelectedTextAttribute: return " First\n第二 " as CFString
                case kAXSubroleAttribute, NSAccessibility.Attribute.containsProtectedContent.rawValue: return nil
                default: XCTFail("Unexpected attribute: \(name)"); return nil
                }
            }, stringForRange: { _ in XCTFail("No need to read a range"); return nil })
            XCTAssertEqual(result, " First\n第二 ")
        }
    }

    func testProtectedFieldNeverGetsASelectionQuery() {
        for protected in [kAXRoleAttribute, kAXSubroleAttribute, NSAccessibility.Attribute.containsProtectedContent.rawValue] {
            let result = TranslationSelection.selectedText(attribute: { name in
                if name == protected {
                    if name == NSAccessibility.Attribute.containsProtectedContent.rawValue { return NSNumber(value: true) }
                    return kAXSecureTextFieldSubrole as CFString
                }
                if name == kAXRoleAttribute { return kAXTextFieldRole as CFString }
                if name == kAXSubroleAttribute { return nil }
                XCTFail("Unexpected attribute: \(name)")
                return nil
            }, stringForRange: { _ in XCTFail("Protected content"); return nil })
            XCTAssertNil(result)
        }
    }

    func testReadsOnlyANonemptySelectedRangeIfDirectTextIsUnavailable() throws {
        for length in [0, 5] {
            var span = CFRange(location: 3, length: length)
            let range = try XCTUnwrap(AXValueCreate(.cfRange, &span))
            let result = TranslationSelection.selectedText(attribute: { name in
                if name == kAXRoleAttribute { return kAXStaticTextRole as CFString }
                if name == kAXSelectedTextRangeAttribute { return range }
                XCTAssertNotEqual(name, kAXValueAttribute)
                return nil
            }, stringForRange: { selected in
                XCTAssertEqual(length, 5)
                XCTAssertTrue(CFEqual(selected, range))
                return "hello"
            })
            XCTAssertEqual(result, length == 0 ? nil : "hello")
        }
    }
}
