import ApplicationServices
import Foundation

/// Observed deltas only. Neither a delta nor its absence proves that a click succeeded.
struct ClickObservation {
    let window: CGWindowID?
    let focus: AXUIElement?
    let value: CFTypeRef?

    private static func read(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
        return value
    }

    init(pid: pid_t, target: AXUIElement?) {
        let app = AXUIElementCreateApplication(pid)
        func element(_ key: String) -> AXUIElement? {
            guard let ref = Self.read(app, key), CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
            return (ref as! AXUIElement)
        }
        window = element(kAXFocusedWindowAttribute).flatMap { SkyLightSPI.shared.windowID(for: $0) }
        focus = element(kAXFocusedUIElementAttribute)
        // Never return raw field values. Only inspect controls with numeric state.
        if let target, let role = Self.read(target, kAXRoleAttribute) as? String,
           ["AXCheckBox", "AXRadioButton", "AXSwitch", "AXSlider", "AXDisclosureTriangle"].contains(role) {
            value = Self.read(target, kAXValueAttribute)
        } else { value = nil }
    }

    func change(to other: Self) -> String {
        if let window, let next = other.window, window != next { return "window_changed" }
        if let value, let next = other.value, !CFEqual(value, next) { return "value_changed" }
        if let focus, let next = other.focus, !CFEqual(focus, next) { return "focus_changed" }
        return "unverified"
    }

    static func requirePixelReadiness(_ snapshot: AppSnapshot) throws {
        guard let id = snapshot.targetWindowID, let bounds = snapshot.windowBounds else {
            throw ComputerUseError.stateUnavailable("Missing pixel target. Observe again.")
        }
        // Two samples across a frame boundary. Never activate a window or retry input.
        for sample in 0...1 {
            if sample == 1 { Thread.sleep(forTimeInterval: 0.034) }
            let current = try SnapshotBuilder.resolveTargetWindow(for: snapshot.app)
            guard current.windowID == id, current.windowBounds == bounds else {
                throw ComputerUseError.stateUnavailable("Pixel target changed from \(id) \(bounds) to \(String(describing: current.windowID)) \(String(describing: current.windowBounds)). Observe again.")
            }
            guard let focused = read(current.appElement, kAXFocusedWindowAttribute),
                  CFEqual(focused, current.windowElement) else {
                throw ComputerUseError.stateUnavailable("Cannot confirm pixel target as app's focused window.")
            }
        }
    }
}

extension WindowCapture {
    /// WindowServer may still be animating a newly focused window. Replace a
    /// moving capture before handing its coordinates out. Never replay input.
    func settled(for pid: pid_t) throws -> Self {
        var capture = self
        for _ in 0..<8 {
            Thread.sleep(forTimeInterval: 0.05)
            guard let latest = Self.resolve(for: pid, exactWindowID: windowID, capture: false),
                  latest.layer == layer else { break }
            if latest.bounds == capture.bounds { return capture }
            guard let fresh = Self.resolve(for: pid, exactWindowID: windowID),
                  fresh.layer == layer else { break }
            capture = fresh
        }
        throw ComputerUseError.stateUnavailable("Window changed during capture. Observe again.")
    }
}
