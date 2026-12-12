import ApplicationServices
import Foundation

/// Which control a snapshot showed at an index: its role, subrole, title, description and identifier,
/// and its value only where the value is what names it (static text, a pop-up's shown choice). A field's value is
/// what was typed into it and a checkbox's is its state; they change every time the control is used, so they are
/// left out.
struct ElementIdentity: Equatable {
    let role: String?
    let subrole: String?
    let title: String?
    let description: String?
    let identifier: String?
    let value: String?
    // Identifiers can be recycled along with the backing accessibility object.
    var isSemanticRow: Bool {
        let roles = ["AXRow", "AXCell", "AXListItem"]
        return roles.contains(role ?? "") || roles.contains(subrole ?? "")
    }
    var name: String? { title ?? description }

    static let valueIsName: Set<String> = [kAXStaticTextRole as String, kAXPopUpButtonRole as String]

    init(role: String?, subrole: String?, title: String?, description: String?, identifier: String?, value: String?) {
        func text(_ string: String?) -> String? {
            string.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        }
        self.role = text(role)
        self.subrole = text(subrole)
        self.title = text(title)
        self.description = text(description)
        self.identifier = text(identifier)
        self.value = role.map(Self.valueIsName.contains) == true ? text(value) : nil
    }

    /// Read identity without walking or rebinding to a different, same-named control.
    /// Read the current role/subrole before requesting any value, preserving password protection.
    static func read(_ element: AXUIElement) -> ElementIdentity? {
        let names = [kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXIdentifierAttribute] as [String]
        var values: CFArray?
        let result = AXUIElementCopyMultipleAttributeValues(element, names as CFArray, AXCopyMultipleAttributeOptions(), &values)
        guard result == .success, let list = values as? [AnyObject], list.count == names.count else { return nil }
        var read: [String: String] = [:]
        for (name, value) in zip(names, list) {
            if CFGetTypeID(value) == AXValueGetTypeID(), AXValueGetType(value as! AXValue) == .axError {
                var error = AXError.failure
                guard AXValueGetValue(value as! AXValue, .axError, &error), error == .attributeUnsupported || error == .noValue else { return nil }
            } else if let text = value as? String { read[name] = text }
            else if !(value is NSNull) { return nil }
        }
        let role = read[kAXRoleAttribute], subrole = read[kAXSubroleAttribute]
        guard role != nil else { return nil }
        var value: String?
        if valueIsName.contains(role!), !isSecureTextField(subrole: subrole) {
            var raw: CFTypeRef?
            let error = AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &raw)
            guard error == .success || error == .attributeUnsupported || error == .noValue else { return nil }
            value = raw as? String
        }
        return ElementIdentity(role: role, subrole: subrole, title: read[kAXTitleAttribute],
                               description: read[kAXDescriptionAttribute], identifier: read[kAXIdentifierAttribute], value: value)
    }
}

/// An indexed action may use its original handles only while their live parent
/// chain still leads to the observed window with the same semantic identities.
struct ElementSemanticPath<Node> {
    struct Step {
        let node: Node
        let identity: ElementIdentity
        /// Content can identify virtual rows or titleless controls whose AX object is reused.
        let content: [ElementIdentity]?
    }

    let steps: [Step]

    func matches(
        window: Node,
        sameNode: (Node, Node) -> Bool,
        read: (Node, Bool) -> (identity: ElementIdentity, content: [ElementIdentity]?)?,
        parent: (Node) -> Node?
    ) -> Bool {
        guard let root = steps.first, sameNode(root.node, window), let leaf = steps.last else { return false }
        var current = leaf.node
        for (offset, expected) in steps.reversed().enumerated() {
            guard sameNode(expected.node, current),
                  expected.identity.role != nil, expected.content?.isEmpty != true,
                  let actual = read(current, expected.content != nil),
                  actual.identity == expected.identity, actual.content == expected.content else { return false }
            if offset + 1 == steps.count { return true }
            guard let next = parent(current) else { return false }
            current = next
        }
        return false
    }
}
