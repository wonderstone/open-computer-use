import ApplicationServices
import XCTest
@testable import OpenComputerUseKit

final class ElementIdentityTests: XCTestCase {
    private func button(_ title: String) -> ElementIdentity {
        ElementIdentity(role: "AXButton", subrole: nil, title: title, description: nil, identifier: nil, value: nil)
    }

    private func identity(_ role: String, _ title: String? = nil) -> ElementIdentity {
        ElementIdentity(role: role, subrole: nil, title: title, description: nil, identifier: nil, value: nil)
    }

    func testWindowAndAncestorsMustBeTheObservedHandlesAndSemantics() {
        let window = identity("AXWindow", "Same Title")
        let group = identity("AXGroup", "Project A")
        let leaf = button("Open")
        let path = ElementSemanticPath(steps: [
            .init(node: 1, identity: window, content: nil),
            .init(node: 2, identity: group, content: nil),
            .init(node: 3, identity: leaf, content: nil),
        ])
        var live = [1: window, 2: group, 3: leaf, 4: window, 5: group]
        var parents = [3: 2, 2: 1]
        func matches(window node: Int = 1) -> Bool {
            path.matches(window: node, sameNode: ==, read: { n, _ in live[n].map { ($0, nil) } }, parent: { parents[$0] })
        }

        XCTAssertTrue(matches())
        XCTAssertFalse(matches(window: 4), "an equally titled window has a different handle")
        parents[3] = 5
        XCTAssertFalse(matches(), "a replacement ancestor has a different handle")
        parents[3] = 2
        live[2] = identity("AXGroup", "Project B")
        XCTAssertFalse(matches(), "the original handle can be repurposed")
        live[2] = group
        live[3] = nil
        XCTAssertFalse(matches(), "an unreadable leaf must be stale")
    }

    func testStableReorderedRowIsAcceptedAndRecycledRowIsStale() {
        let window = identity("AXWindow")
        let list = identity("AXList")
        let row = ElementIdentity(role: "AXListItem", subrole: nil, title: nil, description: nil,
                                  identifier: "row-0", value: nil)
        XCTAssertTrue(row.isSemanticRow)
        let cedar = identity("AXStaticText", "Cedar")
        let maple = identity("AXStaticText", "Maple")
        let choose = button("Choose")
        let path = ElementSemanticPath(steps: [
            .init(node: 1, identity: window, content: nil),
            .init(node: 2, identity: list, content: nil),
            .init(node: 3, identity: row, content: [cedar, choose]),
            .init(node: 4, identity: choose, content: nil),
        ])
        let identities = [1: window, 2: list, 3: row, 4: choose]
        let parents = [4: 3, 2: 1]
        var rows = [3, 5]
        func matches(_ currentLabels: [ElementIdentity]?) -> Bool {
            path.matches(window: 1, sameNode: ==, read: { n, needsContent in
                identities[n].map { ($0, needsContent ? currentLabels : nil) }
            }, parent: { rows.contains($0) ? 2 : parents[$0] })
        }
        XCTAssertTrue(matches([cedar, choose]))
        rows.swapAt(0, 1)
        XCTAssertEqual(rows.first, 5)
        XCTAssertTrue(matches([cedar, choose]), "reordering does not change the exact handle and parent chain")
        XCTAssertFalse(matches([maple, choose]), "a recycled row can keep the same button name")
        XCTAssertFalse(matches(nil), "unreadable row content must be stale")
    }

    func testAnonymousRowWithoutSemanticContentIsStale() {
        let row = identity("AXRow")
        let path = ElementSemanticPath(steps: [.init(node: 1, identity: row, content: [])])
        XCTAssertFalse(path.matches(window: 1, sameNode: ==, read: { _, _ in (row, []) }, parent: { _ in nil }))
    }

    /// A field's value is what was typed and a checkbox's its state: filling a field or toggling a checkbox doesn't
    /// make it another control. Static text's value is its name, so changed text is another element.
    func testOnlyAValueThatNamesTheControlCounts() {
        func field(_ value: String) -> ElementIdentity {
            ElementIdentity(role: "AXTextField", subrole: nil, title: nil, description: "Email", identifier: "email", value: value)
        }
        func checkbox(_ value: String) -> ElementIdentity {
            ElementIdentity(role: "AXCheckBox", subrole: nil, title: "Remember", description: nil, identifier: nil, value: value)
        }
        func text(_ value: String) -> ElementIdentity {
            ElementIdentity(role: "AXStaticText", subrole: nil, title: nil, description: nil, identifier: nil, value: value)
        }
        XCTAssertEqual(field(""), field("first fill"))
        XCTAssertEqual(checkbox("0"), checkbox("1"))
        XCTAssertNotEqual(text("Saved"), text("Saving…"))
        XCTAssertNotEqual(button("Save"), ElementIdentity(role: "AXButton", subrole: nil, title: "Save", description: nil, identifier: "save", value: nil))
        XCTAssertNotEqual(button("Save"), ElementIdentity(role: "AXButton", subrole: nil, title: "Save", description: "Different document", identifier: nil, value: nil))
        XCTAssertNotEqual(button("Close"), ElementIdentity(role: "AXButton", subrole: "AXCloseButton", title: "Close", description: nil, identifier: nil, value: nil))
        XCTAssertEqual(ElementIdentity(role: "AXButton", subrole: nil, title: " ", description: "Close", identifier: nil, value: nil).name, "Close",
                       "the name is the title, else the description")
    }
}
