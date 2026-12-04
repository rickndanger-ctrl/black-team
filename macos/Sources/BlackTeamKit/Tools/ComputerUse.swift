import Foundation
#if os(macOS)
import CoreGraphics
import ApplicationServices
import AppKit
#endif

/// One in-harness browser instruction: open a URL, read the page, click, type, or run script. BlackTeamKit knows
/// nothing of WebKit; BlackTeamUI registers a handler on `BrowserBridge.shared` that drives its own WKWebView.
public struct BrowserCommand: Equatable, Sendable {
    public var action: String
    public var url: String?
    public var selector: String?
    public var text: String?
    public var script: String?
    /// Which tab this command targets; nil means the default active tab ("tab-1").
    public var tabId: String?
    /// The `data-bt-ref` index of an element from the most recent indexed snapshot, for `click_ref` / `fill_ref`.
    public var ref: Int?
    /// The snapshot a `ref` was read from; when given, a stale snapshot is rejected instead of silently clicking the wrong element.
    public var snapshotId: String?
    /// The search text for the `search` action.
    public var query: String?
    /// Up to four URLs to open concurrently for `open_many`.
    public var urls: [String]?
    /// Whether `fill_ref` should submit the form / send Enter after setting the value.
    public var submit: Bool?

    public init(action: String, url: String? = nil, selector: String? = nil, text: String? = nil, script: String? = nil,
                tabId: String? = nil, ref: Int? = nil, snapshotId: String? = nil, query: String? = nil, urls: [String]? = nil, submit: Bool? = nil) {
        self.action = action
        self.url = url
        self.selector = selector
        self.text = text
        self.script = script
        self.tabId = tabId
        self.ref = ref
        self.snapshotId = snapshotId
        self.query = query
        self.urls = urls
        self.submit = submit
    }
}

/// The one process-wide seam between BlackTeamKit (which has no WebKit) and BlackTeamUI's WKWebView. The UI layer
/// sets `handler` once a browser view exists; BlackTeamKit only ever calls `run`.
public final class BrowserBridge: @unchecked Sendable {
    public static let shared = BrowserBridge()
    private init() {}

    private let lock = NSLock()
    private var _handler: (@Sendable (BrowserCommand) async throws -> String)?
    public var handler: (@Sendable (BrowserCommand) async throws -> String)? {
        get { lock.lock(); defer { lock.unlock() }; return _handler }
        set { lock.lock(); defer { lock.unlock() }; _handler = newValue }
    }

    public func run(_ command: BrowserCommand) async throws -> String {
        guard let handler = handler else {
            return "The in-harness browser UI is not currently open. Ask the user to open the Right Inspector Sidebar's Browser tab, or note that this environment is headless."
        }
        return try await handler(command)
    }
}

/// Native desktop control: list windows, open apps, take a screenshot, and drive the mouse/keyboard. The input
/// methods require Accessibility permission and refuse politely without it rather than posting nothing.
public enum ComputerUse {
    #if os(macOS)
    private static let eventSource = CGEventSource(stateID: .hidSystemState)

    public static func listWindows() -> String {
        guard let list = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: AnyObject]] else {
            return "No window information available."
        }
        var lines: [String] = []
        for entry in list {
            guard let owner = entry[kCGWindowOwnerName as String] as? String else { continue }
            let title = entry[kCGWindowName as String] as? String ?? ""
            guard let bounds = entry[kCGWindowBounds as String] as? [String: CGFloat] else { continue }
            let x = bounds["X"] ?? 0, y = bounds["Y"] ?? 0, w = bounds["Width"] ?? 0, h = bounds["Height"] ?? 0
            if w < 10 || h < 10 { continue }
            lines.append("\(owner)\(title.isEmpty ? "" : " \u{2014} \(title)") @ (\(Int(x)),\(Int(y))) \(Int(w))x\(Int(h))")
        }
        return lines.isEmpty ? "No on-screen windows found." : lines.joined(separator: "\n")
    }

    public static func openApp(_ name: String) async -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "Give an app name." }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = ["-a", trimmed]
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0 ? "Opened \(trimmed)." : "Could not open \(trimmed) (exit \(process.terminationStatus))."
        } catch { return "Could not open \(trimmed): \(error.localizedDescription)" }
    }

    public static func screenshot() -> String {
        let path = NSTemporaryDirectory() + "black-team-screenshot-\(UUID().uuidString.prefix(8)).png"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = ["-x", path]
        do {
            try process.run()
            process.waitUntilExit()
        } catch { return "Screenshot failed: \(error.localizedDescription)" }
        guard process.terminationStatus == 0, let image = NSImage(contentsOfFile: path) else {
            return "Screenshot failed (exit \(process.terminationStatus))."
        }
        let size = image.size
        return "Saved screenshot to \(path) (\(Int(size.width))x\(Int(size.height)))."
    }

    private static func trustedOrMessage() -> String? {
        guard AXIsProcessTrusted() else {
            return "Accessibility permission is required for this action. Grant it in System Settings > Privacy & Security > Accessibility, then try again."
        }
        return nil
    }

    private static func mouseEvent(_ type: CGEventType, at point: CGPoint, button: CGMouseButton, clickCount: Int64 = 1) {
        guard let event = CGEvent(mouseEventSource: eventSource, mouseType: type, mouseCursorPosition: point, mouseButton: button) else { return }
        event.setIntegerValueField(.mouseEventClickState, value: clickCount)
        event.post(tap: .cghidEventTap)
    }

    public static func click(x: Double, y: Double) -> String {
        if let message = trustedOrMessage() { return message }
        let point = CGPoint(x: x, y: y)
        mouseEvent(.leftMouseDown, at: point, button: .left)
        mouseEvent(.leftMouseUp, at: point, button: .left)
        return "Clicked at (\(Int(x)), \(Int(y)))."
    }

    public static func doubleClick(x: Double, y: Double) -> String {
        if let message = trustedOrMessage() { return message }
        let point = CGPoint(x: x, y: y)
        mouseEvent(.leftMouseDown, at: point, button: .left, clickCount: 1)
        mouseEvent(.leftMouseUp, at: point, button: .left, clickCount: 1)
        mouseEvent(.leftMouseDown, at: point, button: .left, clickCount: 2)
        mouseEvent(.leftMouseUp, at: point, button: .left, clickCount: 2)
        return "Double-clicked at (\(Int(x)), \(Int(y)))."
    }

    public static func rightClick(x: Double, y: Double) -> String {
        if let message = trustedOrMessage() { return message }
        let point = CGPoint(x: x, y: y)
        mouseEvent(.rightMouseDown, at: point, button: .right)
        mouseEvent(.rightMouseUp, at: point, button: .right)
        return "Right-clicked at (\(Int(x)), \(Int(y)))."
    }

    public static func scroll(deltaX: Double, deltaY: Double) -> String {
        if let message = trustedOrMessage() { return message }
        guard let event = CGEvent(scrollWheelEvent2Source: eventSource, units: .pixel, wheelCount: 2, wheel1: Int32(deltaY), wheel2: Int32(deltaX), wheel3: 0) else {
            return "Could not create a scroll event."
        }
        event.post(tap: .cghidEventTap)
        return "Scrolled (\(Int(deltaX)), \(Int(deltaY)))."
    }

    public static func type(_ text: String) -> String {
        if let message = trustedOrMessage() { return message }
        for scalar in text.unicodeScalars {
            let units = Array(String(scalar).utf16)
            guard let down = CGEvent(keyboardEventSource: eventSource, virtualKey: 0, keyDown: true),
                  let up = CGEvent(keyboardEventSource: eventSource, virtualKey: 0, keyDown: false) else { continue }
            down.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
            up.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
        }
        return "Typed \(text.count) characters."
    }

    // Standard macOS virtual keycodes (ANSI layout) for the keys a hotkey is likely to name.
    private static let keycodes: [String: CGKeyCode] = [
        "a": 0x00, "s": 0x01, "d": 0x02, "f": 0x03, "h": 0x04, "g": 0x05, "z": 0x06, "x": 0x07, "c": 0x08, "v": 0x09,
        "b": 0x0B, "q": 0x0C, "w": 0x0D, "e": 0x0E, "r": 0x0F, "y": 0x10, "t": 0x11,
        "1": 0x12, "2": 0x13, "3": 0x14, "4": 0x15, "6": 0x16, "5": 0x17, "equal": 0x18, "9": 0x19, "7": 0x1A, "minus": 0x1B,
        "8": 0x1C, "0": 0x1D, "rightbracket": 0x1E, "o": 0x1F, "u": 0x20, "leftbracket": 0x21, "i": 0x22, "p": 0x23,
        "return": 0x24, "enter": 0x24, "l": 0x25, "j": 0x26, "quote": 0x27, "k": 0x28, "semicolon": 0x29, "backslash": 0x2A,
        "comma": 0x2B, "slash": 0x2C, "n": 0x2D, "m": 0x2E, "period": 0x2F, "tab": 0x30, "space": 0x31, "grave": 0x32,
        "delete": 0x33, "escape": 0x35, "left": 0x7B, "right": 0x7C, "down": 0x7D, "up": 0x7E,
    ]

    public static func hotkey(_ keys: [String]) -> String {
        if let message = trustedOrMessage() { return message }
        var flags: CGEventFlags = []
        var letters: [String] = []
        for raw in keys {
            switch raw.lowercased() {
            case "cmd", "command": flags.insert(.maskCommand)
            case "shift": flags.insert(.maskShift)
            case "opt", "option", "alt": flags.insert(.maskAlternate)
            case "ctrl", "control": flags.insert(.maskControl)
            case let key: letters.append(key)
            }
        }
        guard let first = letters.first, let code = keycodes[first] else {
            return "Unknown key in hotkey: \(keys.joined(separator: "+"))."
        }
        guard let down = CGEvent(keyboardEventSource: eventSource, virtualKey: code, keyDown: true),
              let up = CGEvent(keyboardEventSource: eventSource, virtualKey: code, keyDown: false) else {
            return "Could not create a key event."
        }
        down.flags = flags
        up.flags = flags
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
        return "Sent \(keys.joined(separator: "+"))."
    }
    #else
    public static func listWindows() -> String { "Desktop control is not available on this platform." }
    public static func openApp(_ name: String) async -> String { "Desktop control is not available on this platform." }
    public static func screenshot() -> String { "Desktop control is not available on this platform." }
    public static func click(x: Double, y: Double) -> String { "Desktop control is not available on this platform." }
    public static func doubleClick(x: Double, y: Double) -> String { "Desktop control is not available on this platform." }
    public static func rightClick(x: Double, y: Double) -> String { "Desktop control is not available on this platform." }
    public static func scroll(deltaX: Double, deltaY: Double) -> String { "Desktop control is not available on this platform." }
    public static func type(_ text: String) -> String { "Desktop control is not available on this platform." }
    public static func hotkey(_ keys: [String]) -> String { "Desktop control is not available on this platform." }
    #endif
}
