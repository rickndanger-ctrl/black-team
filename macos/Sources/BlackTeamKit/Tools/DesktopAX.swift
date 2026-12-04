import Foundation
#if os(macOS)
import AppKit
import ApplicationServices
#endif

public struct AXMappedElement: @unchecked Sendable {
    public let id: String
    public let role: String
    public let title: String
    public let value: String
    public let enabled: Bool
    public let frame: CGRect
    #if os(macOS)
    let reference: AXUIElement?
    #endif
    public init(id: String, role: String, title: String, value: String, enabled: Bool, frame: CGRect) {
        self.id = id; self.role = role; self.title = title; self.value = value; self.enabled = enabled; self.frame = frame
        #if os(macOS)
        self.reference = nil
        #endif
    }
    #if os(macOS)
    init(id: String, role: String, title: String, value: String, enabled: Bool, frame: CGRect, reference: AXUIElement) {
        self.id = id; self.role = role; self.title = title; self.value = value; self.enabled = enabled; self.frame = frame; self.reference = reference
    }
    #endif
}

public final class DesktopAX: @unchecked Sendable {
    public static let shared = DesktopAX()
    private let lock = NSLock()
    private var snapshotID = ""
    private var appName = ""
    private var elements: [AXMappedElement] = []
    public init() {}
    public static func format(snapshotId: String, appName: String, elements: [AXMappedElement]) -> String {
        let lines = elements.map { element in
            let label = element.title.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\"", with: "\\\"")
            let value = element.value.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\"", with: "\\\"")
            return "[\(element.id)] [\(element.role)] \"\(label)\"" + (element.value.isEmpty && !["text_field", "text_area", "combo_box"].contains(element.role) ? "" : " value=\"\(value)\"") + (element.enabled ? " (enabled)" : " (disabled)")
        }
        return (["App: \(appName) | Snapshot: \(snapshotId)"] + lines).joined(separator: "\n")
    }
    public static func isCurrent(_ requested: String?, current: String) -> Bool { !current.isEmpty && (requested == nil || requested == current) }
    public static func verification(_ map: String, expected: String) -> String {
        (!expected.isEmpty && map.range(of: expected, options: .caseInsensitive) != nil ? "VERIFIED: " : "DEVIATION: ") + map
    }
    public func label(id: String, snapshotId: String?) -> String? {
        lock.lock(); defer { lock.unlock() }
        guard Self.isCurrent(snapshotId, current: snapshotID), let item = elements.first(where: { $0.id == id }) else { return nil }
        return "\(appName): \(item.id) [\(item.role)] \(item.title)"
    }
    #if os(macOS)
    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }
    private static func string(_ element: AXUIElement, _ name: String) -> String { attribute(element, name) as? String ?? "" }
    private static func frame(_ element: AXUIElement) -> CGRect {
        var point = CGPoint.zero, size = CGSize.zero
        if let v = attribute(element, kAXPositionAttribute), CFGetTypeID(v) == AXValueGetTypeID() { AXValueGetValue(v as! AXValue, .cgPoint, &point) }
        if let v = attribute(element, kAXSizeAttribute), CFGetTypeID(v) == AXValueGetTypeID() { AXValueGetValue(v as! AXValue, .cgSize, &size) }
        return CGRect(origin: point, size: size)
    }
    public func inspectUI(appName requested: String? = nil) -> String {
        guard AXIsProcessTrusted() else { return "Accessibility permission is required. Enable Black Team in System Settings > Privacy & Security > Accessibility, then try again." }
        let app: NSRunningApplication?
        if let requested, !requested.isEmpty {
            app = NSWorkspace.shared.runningApplications.first { $0.localizedName?.localizedCaseInsensitiveCompare(requested) == .orderedSame }
        } else { app = NSWorkspace.shared.frontmostApplication }
        guard let app else { return "Error: application is not running." }
        let name = app.localizedName ?? "Unknown"
        let roles: [String: String] = ["AXButton":"button", "AXTextField":"text_field", "AXTextArea":"text_area", "AXComboBox":"combo_box", "AXCheckBox":"checkbox", "AXRadioButton":"radio_button", "AXPopUpButton":"popup_button", "AXMenuItem":"menu_item", "AXLink":"link", "AXTabButton":"tab_button", "AXStaticText":"static_text"]
        var found: [AXMappedElement] = [], visited = 0
        func walk(_ node: AXUIElement, _ depth: Int) {
            guard depth <= 8, found.count < 60, visited < 3000 else { return }; visited += 1
            let raw = Self.string(node, kAXRoleAttribute)
            if let role = roles[raw] {
                let title = [Self.string(node, kAXTitleAttribute), Self.string(node, kAXDescriptionAttribute), Self.string(node, kAXHelpAttribute)].first { !$0.isEmpty } ?? ""
                let value = String(Self.string(node, kAXValueAttribute).prefix(300))
                if raw != "AXStaticText" || ((!title.isEmpty || !value.isEmpty) && max(title.count, value.count) <= 120) {
                    let enabled = (Self.attribute(node, kAXEnabledAttribute) as? Bool) ?? true
                    found.append(AXMappedElement(id: "el_\(found.count + 1)", role: role, title: String(title.prefix(160)), value: value, enabled: enabled, frame: Self.frame(node), reference: node))
                }
            }
            if let children = Self.attribute(node, kAXChildrenAttribute) as? [AXUIElement] { for child in children { walk(child, depth + 1) } }
        }
        walk(AXUIElementCreateApplication(app.processIdentifier), 0)
        let id = UUID().uuidString.lowercased()
        lock.lock(); snapshotID = id; appName = name; elements = found; lock.unlock()
        return Self.format(snapshotId: id, appName: name, elements: found)
    }
    private func target(_ id: String, _ snapshot: String?) -> (AXMappedElement, String)? {
        lock.lock(); defer { lock.unlock() }
        guard Self.isCurrent(snapshot, current: snapshotID), let element = elements.first(where: { $0.id == id }), element.enabled else { return nil }
        return (element, appName)
    }
    private func click(_ frame: CGRect) -> Bool {
        guard frame.width > 0, frame.height > 0 else { return false }
        let p = CGPoint(x: frame.midX, y: frame.midY)
        guard let down = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: p, mouseButton: .left), let up = CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: p, mouseButton: .left) else { return false }
        down.post(tap: .cghidEventTap); up.post(tap: .cghidEventTap); return true
    }
    public func clickElement(elId: String, snapshotId: String?, expect: String?) async -> String {
        guard AXIsProcessTrusted() else { return "Error: Accessibility permission is required in System Settings > Privacy & Security > Accessibility." }
        guard let (element, app) = target(elId, snapshotId), let ref = element.reference else { return "Error: stale snapshot, unknown element, or disabled element; inspect again." }
        if AXUIElementPerformAction(ref, kAXPressAction as CFString) != .success && !click(element.frame) { return "Error: could not press element." }
        try? await Task.sleep(nanoseconds: 250_000_000)
        let map = inspectUI(appName: app)
        return expect.map { Self.verification(map, expected: $0) } ?? map
    }
    public func typeElement(elId: String, text: String, submit: Bool, snapshotId: String?, expect: String?) async -> String {
        guard AXIsProcessTrusted() else { return "Error: Accessibility permission is required in System Settings > Privacy & Security > Accessibility." }
        guard let (element, app) = target(elId, snapshotId), let ref = element.reference else { return "Error: stale snapshot, unknown element, or disabled element; inspect again." }
        _ = AXUIElementSetAttributeValue(ref, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        if AXUIElementSetAttributeValue(ref, kAXValueAttribute as CFString, text as CFString) != .success {
            guard click(element.frame) else { return "Error: could not focus element." }
            _ = ComputerUse.type(text)
        }
        if submit { _ = ComputerUse.hotkey(["return"]) }
        try? await Task.sleep(nanoseconds: 250_000_000)
        return Self.verification(inspectUI(appName: app), expected: expect ?? text)
    }
    #else
    public func inspectUI(appName: String? = nil) -> String { "Error: desktop Accessibility is available only on macOS." }
    public func clickElement(elId: String, snapshotId: String?, expect: String?) async -> String { "Error: desktop Accessibility is available only on macOS." }
    public func typeElement(elId: String, text: String, submit: Bool, snapshotId: String?, expect: String?) async -> String { "Error: desktop Accessibility is available only on macOS." }
    #endif
}
