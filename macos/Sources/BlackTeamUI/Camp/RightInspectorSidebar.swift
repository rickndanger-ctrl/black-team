import SwiftUI
import AppKit
import WebKit
import BlackTeamKit

/// The native WKWebView state for the Browser tab, kept alive on the model so it survives tab switches and the
/// sidebar being collapsed and reopened.
@MainActor
final class InspectorBrowserModel: ObservableObject {
    @Published var urlString = "http://localhost:3000"
    @Published var canGoBack = false
    @Published var canGoForward = false
    /// Owned lazily so the model's `browser` tool works on the very first call even if the Browser tab
    /// has not finished mounting in SwiftUI yet (eliminates "The Browser tab is not open." failures).
    private var ownedWebView: WKWebView?
    var webView: WKWebView? { ownedWebView }

    func ensureWebView() -> WKWebView {
        if let existing = ownedWebView { return existing }
        let view = WKWebView(frame: .zero)
        ownedWebView = view
        return view
    }

    /// Loads `raw`, auto-prepending `http://` for localhost/127.0.0.1 and `https://` otherwise.
    func load(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var text = trimmed
        if !text.contains("://") {
            text = (text.hasPrefix("localhost") || text.hasPrefix("127.0.0.1")) ? "http://\(text)" : "https://\(text)"
        }
        guard let url = URL(string: text) else { return }
        urlString = text
        ensureWebView().load(URLRequest(url: url))
    }

    func goBack() { webView?.goBack() }
    func goForward() { webView?.goForward() }
    func reload() { webView?.reload() }

    /// Runs one `BrowserCommand` from the model's `browser` tool against this tab's WKWebView.
    func runBrowserCommand(_ command: BrowserCommand) async throws -> String {
        switch command.action {
        case "open":
            guard let url = command.url, !url.isEmpty else { return "Give a url to open." }
            load(url)
            await waitForLoad()
            return try await describePage()
        case "read":
            return try await describePage()
        case "click":
            return try await evalClick(selector: command.selector, text: command.text)
        case "type":
            return try await evalType(selector: command.selector, text: command.text)
        case "eval":
            guard let script = command.script, !script.isEmpty else { return "Give a script to run." }
            return try await evalScript(script)
        default:
            return "Unknown browser action \(command.action). Use open, read, click, type or eval."
        }
    }

    /// Polls `isLoading` up to 10s. The web view has no awaitable "load finished" of its own here, so this is
    /// the simplest correct wait that does not require adding a second navigation delegate.
    private func waitForLoad() async {
        let webView = ensureWebView()
        let deadline = Date().addingTimeInterval(10)
        // Give WKWebView a brief moment to flip `isLoading` to true after `load(_:)` starts.
        try? await Task.sleep(nanoseconds: 150_000_000)
        while webView.isLoading, Date() < deadline {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    private static func jsString(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "\\'")
            .replacingOccurrences(of: "\n", with: "\\n")
    }

    private func describePage() async throws -> String {
        let webView = ensureWebView()
        let script = """
        (function() {
          var links = Array.from(document.querySelectorAll('a,button')).slice(0, 30).map(function(el, i) {
            var t = (el.innerText || el.textContent || '').trim().replace(/\\s+/g, ' ').slice(0, 60);
            return (i + 1) + '. ' + (t || '(no text)');
          }).join('\\n');
          return JSON.stringify({
            title: document.title || '',
            url: location.href,
            text: (document.body ? document.body.innerText : '').slice(0, 3500),
            links: links
          });
        })();
        """
        guard let raw = try await webView.evaluateJavaScript(script) as? String,
              let data = raw.data(using: .utf8),
              let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: String] else {
            return "Could not read the page."
        }
        let title = parsed["title"] ?? "", url = parsed["url"] ?? "", text = parsed["text"] ?? "", links = parsed["links"] ?? ""
        return "Title: \(title)\nURL: \(url)\n\nText:\n\(text)\n\nClickable (a, button):\n\(links.isEmpty ? "(none)" : links)"
    }

    private func evalClick(selector: String?, text: String?) async throws -> String {
        let webView = ensureWebView()
        let sel = Self.jsString(selector ?? ""), needle = Self.jsString((text ?? "").lowercased())
        let script = """
        (function() {
          var el = null;
          var sel = '\(sel)';
          if (sel) { try { el = document.querySelector(sel); } catch (e) { el = null; } }
          if (!el) {
            var needle = '\(needle)';
            if (needle) {
              el = Array.from(document.querySelectorAll('a,button')).find(function(e) {
                return (e.innerText || e.textContent || '').trim().toLowerCase().indexOf(needle) !== -1;
              }) || null;
            }
          }
          if (!el) return 'No matching element found.';
          el.click();
          var label = (el.innerText || el.textContent || '').trim().slice(0, 60);
          return 'Clicked ' + el.tagName.toLowerCase() + (label ? (': ' + label) : '') + '.';
        })();
        """
        let result = try await webView.evaluateJavaScript(script)
        return (result as? String) ?? "Click attempted."
    }

    /// Focuses the matched element, sets its value, and dispatches `input`/`change`. The task's `BrowserCommand`
    /// has no explicit submit flag, so this does not try to guess a form submission; the model can follow up
    /// with a `click` on the submit button, or an `eval` that calls `form.submit()`, when one is needed.
    private func evalType(selector: String?, text: String?) async throws -> String {
        let webView = ensureWebView()
        guard let selector, !selector.isEmpty else { return "Give a selector to type into." }
        let sel = Self.jsString(selector), value = Self.jsString(text ?? "")
        let script = """
        (function() {
          var el = null;
          try { el = document.querySelector('\(sel)'); } catch (e) { el = null; }
          if (!el) return 'No matching element found.';
          el.focus();
          el.value = '\(value)';
          el.dispatchEvent(new Event('input', { bubbles: true }));
          el.dispatchEvent(new Event('change', { bubbles: true }));
          return 'Typed into ' + el.tagName.toLowerCase() + '.';
        })();
        """
        let result = try await webView.evaluateJavaScript(script)
        return (result as? String) ?? "Type attempted."
    }

    private func evalScript(_ script: String) async throws -> String {
        let webView = ensureWebView()
        let result = try await webView.evaluateJavaScript(script)
        if let dict = result as? [String: Any], let data = try? JSONSerialization.data(withJSONObject: dict), let text = String(data: data, encoding: .utf8) { return text }
        if let list = result as? [Any], let data = try? JSONSerialization.data(withJSONObject: list), let text = String(data: data, encoding: .utf8) { return text }
        return String(describing: result)
    }
}

/// The collapsible right inspector: a context meter, a Live Code / Browser switcher, and the matching tab body.
/// Docked on the right of the chat column; its width is dragged from the sash on its left edge.
struct RightInspectorSidebar: View {
    @ObservedObject var model: AppModel
    @Environment(\.btTheme) private var theme
    @State private var hoveringSash = false
    @State private var dragging = false
    @State private var dragStartWidth: CGFloat = 0
    @State private var cursorPushed = false

    private var sashHighlighted: Bool { hoveringSash || dragging }

    private var maxWidth: CGFloat {
        let windowWidth = NSApp.keyWindow?.frame.width ?? 1200
        return max(520, min(980, windowWidth * 0.72))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ContextMeterHeader(model: model).padding(16)
            Divider().overlay(theme.line)
            HStack {
                BTInspectorSegmented(selection: $model.inspectorTab)
            }
            .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 10)
            Divider().overlay(theme.line)
            Group {
                switch model.inspectorTab {
                case .code: LiveCodeTab(model: model)
                case .browser: BrowserTab(model: model)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(theme.sidebar)
        .overlay(alignment: .leading) {
            Rectangle().fill(sashHighlighted ? theme.accent : theme.line).frame(width: 1)
                .animation(dragging ? nil : .easeOut(duration: 0.12), value: sashHighlighted)
        }
        .overlay(alignment: .leading) {
            Rectangle().fill(Color.clear).frame(width: 8)
                .contentShape(Rectangle())
                .onHover { inside in
                    hoveringSash = inside
                    if inside, !cursorPushed { NSCursor.resizeLeftRight.push(); cursorPushed = true }
                    else if !inside, !dragging, cursorPushed { NSCursor.pop(); cursorPushed = false }
                }
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .global)
                        .onChanged { value in
                            if !dragging {
                                dragging = true
                                dragStartWidth = model.rightSidebarWidth
                                if !cursorPushed { NSCursor.resizeLeftRight.push(); cursorPushed = true }
                            }
                            let proposed = (dragStartWidth - value.translation.width).rounded()
                            let clamped = min(max(320, proposed), maxWidth)
                            if clamped != model.rightSidebarWidth {
                                var tx = Transaction()
                                tx.disablesAnimations = true
                                withTransaction(tx) {
                                    model.rightSidebarWidth = clamped
                                }
                            }
                        }
                        .onEnded { _ in
                            dragging = false
                            if !hoveringSash, cursorPushed { NSCursor.pop(); cursorPushed = false }
                        }
                )
        }
    }
}

/// The exact clean segmented-pill aesthetic used by `CampTopBar` and `ThemePicker`, for "Live Code" / "Browser".
private struct BTInspectorSegmented: View {
    @Binding var selection: InspectorTab
    @Environment(\.btTheme) private var theme

    var body: some View {
        HStack(spacing: 2) {
            button("Live Code", tab: .code)
            button("Browser", tab: .browser)
        }
        .padding(3)
        .background(RoundedRectangle(cornerRadius: 9).fill(theme.field))
    }

    private func button(_ title: String, tab: InspectorTab) -> some View {
        let selected = selection == tab
        return Button { selection = tab } label: {
            Text(title).font(BTFont.body(12.5, selected ? .semibold : .medium))
                .foregroundStyle(selected ? theme.ink : theme.muted)
                .padding(.horizontal, 16).frame(height: 28)
                .background(RoundedRectangle(cornerRadius: 7).fill(selected ? theme.surface : .clear))
                .btShadow(selected ? theme.shadow : .none)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// The top context meter: a terracotta progress bar, measured/context tokens and the percentage.
private struct ContextMeterHeader: View {
    @ObservedObject var model: AppModel
    @Environment(\.btTheme) private var theme

    private var context: ContextInfo? { model.messages.last(where: { $0.context != nil })?.context }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("CONTEXT").font(BTFont.mono(9)).tracking(1.26).foregroundStyle(theme.faint)
            if let context, context.context > 0 {
                let percent = min(100, Int((Double(context.measured) / Double(context.context) * 100).rounded()))
                Capsule().fill(theme.line).frame(maxWidth: .infinity).frame(height: 4)
                    .overlay(alignment: .leading) {
                        GeometryReader { geo in
                            Capsule().fill(theme.accent).frame(width: geo.size.width * CGFloat(percent) / 100)
                        }
                    }
                    .clipShape(Capsule())
                HStack(spacing: 6) {
                    Text("\(Fmt.number(context.measured)) / \(Fmt.number(context.context)) tokens")
                        .font(BTFont.mono(11)).foregroundStyle(theme.ink2)
                    Spacer(minLength: 0)
                    Text("\(percent)%").font(BTFont.mono(11, .semibold)).foregroundStyle(theme.accent)
                }
                if let meter = model.meter {
                    SpeedMeterView(meter: meter).padding(.top, 2)
                }
            } else {
                Capsule().fill(theme.line).frame(maxWidth: .infinity).frame(height: 4).clipShape(Capsule())
                Text("Ready \u{00B7} waiting for first turn").font(BTFont.mono(11)).foregroundStyle(theme.faint)
            }
        }
    }
}

// MARK: - Live Code tab

/// The local model's running code and workspace activity: live status, the active todo checklist, changed files,
/// the running tool/command log, and fenced code blocks lifted out of the latest assistant message.
private struct LiveCodeTab: View {
    @ObservedObject var model: AppModel
    @Environment(\.btTheme) private var theme

    private var latest: ChatMessage? { model.messages.last(where: { !$0.isUser }) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if model.activeJob, let activity = model.activity {
                    ShadowThinkingStatus(activity: activity, seed: latest?.id ?? "live")
                }
                if let latest {
                    if !latest.todo.isEmpty { TodoView(items: latest.todo) }
                    if !latest.changes.isEmpty { ChangesView(changes: latest.changes, busy: model.busy) { model.undo($0) } }
                    if !latest.events.isEmpty { WorkLogView(events: latest.events, open: true) }
                    ForEach(codeBlocks(latest.content)) { block in CodeBlockCard(block: block) }
                }
                if latest == nil || (latest!.todo.isEmpty && latest!.changes.isEmpty && latest!.events.isEmpty
                                      && codeBlocks(latest!.content).isEmpty && !model.activeJob) {
                    Text("No workspace activity yet. Changes and tool steps from the model appear here as they happen.")
                        .btBody(12, 1.7, theme.muted)
                }
            }
            .padding(16)
        }
    }

    /// Pulls ```lang\ncode``` fences out of the latest assistant message, in order.
    private func codeBlocks(_ content: String) -> [FencedCodeBlock] {
        var blocks: [FencedCodeBlock] = []
        var lines = content.components(separatedBy: "\n")[...]
        var index = 0
        while let openIndex = lines.firstIndex(where: { $0.hasPrefix("```") }) {
            let language = String(lines[openIndex].dropFirst(3)).trimmingCharacters(in: .whitespaces)
            let rest = lines[(openIndex + 1)...]
            guard let closeIndex = rest.firstIndex(where: { $0.hasPrefix("```") }) else { break }
            let code = rest[rest.startIndex..<closeIndex].joined(separator: "\n")
            blocks.append(FencedCodeBlock(id: index, language: language.isEmpty ? "text" : language, code: code))
            index += 1
            lines = rest[rest.index(after: closeIndex)...]
        }
        return blocks
    }
}

private struct FencedCodeBlock: Identifiable {
    let id: Int
    let language: String
    let code: String
}

/// One extracted fenced code block: a language badge and a one-click Copy button.
private struct CodeBlockCard: View {
    let block: FencedCodeBlock
    @State private var copied = false
    @Environment(\.btTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(block.language.uppercased()).font(BTFont.mono(9)).tracking(1.1).foregroundStyle(theme.accent)
                Spacer(minLength: 0)
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(block.code, forType: .string)
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
                } label: {
                    Text(copied ? "Copied" : "Copy").font(BTFont.body(10.5, .medium)).foregroundStyle(copied ? theme.accent : theme.muted)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 8)
            ScrollView(.horizontal) {
                Text(block.code).font(BTFont.mono(10.5)).foregroundStyle(theme.ink2).textSelection(.enabled)
                    .padding(.horizontal, 12).padding(.bottom, 12)
            }
        }
        .background(RoundedRectangle(cornerRadius: Theme.radius).fill(theme.field))
        .overlay(RoundedRectangle(cornerRadius: Theme.radius).stroke(theme.line, lineWidth: 1))
    }
}

// MARK: - Browser tab

/// An embedded native WKWebView with a compact toolbar: Back, Forward, Reload, an editable URL field, and quick-open chips.
private struct BrowserTab: View {
    @ObservedObject var model: AppModel
    @Environment(\.btTheme) private var theme
    @Environment(\.btFlatLayout) private var flat
    @State private var urlField = ""

    private var browser: InspectorBrowserModel { model.inspectorBrowser }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                toolbarButton("chevron.left", enabled: browser.canGoBack) { browser.goBack() }
                toolbarButton("chevron.right", enabled: browser.canGoForward) { browser.goForward() }
                toolbarButton("arrow.clockwise", enabled: true) { browser.reload() }
                TextField("Address", text: $urlField, onCommit: { browser.load(urlField) })
                    .textFieldStyle(.plain).font(BTFont.mono(11.5)).foregroundStyle(theme.ink)
                    .padding(.horizontal, 10).frame(height: 28)
                    .background(RoundedRectangle(cornerRadius: 6).fill(theme.field))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(theme.line, lineWidth: 1))
            }
            .padding(.horizontal, 16).padding(.top, 12)
            HStack(spacing: 6) {
                chip("localhost:3000"); chip("localhost:5173"); chip("google.com")
            }
            .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 10)
            Divider().overlay(theme.line)
            if flat {
                VStack {
                    Spacer()
                    Text("Browser preview is not available in a static render.").btBody(11.5, 1.6, theme.muted)
                        .frame(maxWidth: .infinity, alignment: .center)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(theme.field)
            } else {
                InspectorWebView(browser: browser).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear { urlField = browser.urlString }
        .onChange(of: browser.urlString) { _, next in urlField = next }
    }

    private func toolbarButton(_ symbol: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12, weight: .medium)).foregroundStyle(enabled ? theme.muted : theme.faint)
                .frame(width: 26, height: 26).contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(!enabled)
    }

    private func chip(_ text: String) -> some View {
        Button { urlField = text; browser.load(text) } label: {
            Text(text).font(BTFont.mono(10.5)).foregroundStyle(theme.muted)
                .padding(.horizontal, 9).frame(height: 22)
                .background(RoundedRectangle(cornerRadius: 11).fill(theme.field))
                .overlay(RoundedRectangle(cornerRadius: 11).stroke(theme.line, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }
}

/// The real AppKit `WKWebView`, bound to the persistent `InspectorBrowserModel` so it keeps its page across tab
/// switches and sidebar collapse/expand.
private struct InspectorWebView: NSViewRepresentable {
    let browser: InspectorBrowserModel

    func makeNSView(context: Context) -> WKWebView {
        let alreadyLoaded = browser.webView != nil
        let view = browser.ensureWebView()
        view.navigationDelegate = context.coordinator
        if !alreadyLoaded, let url = URL(string: browser.urlString) { view.load(URLRequest(url: url)) }
        return view
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(browser: browser) }

    final class Coordinator: NSObject, WKNavigationDelegate {
        let browser: InspectorBrowserModel
        init(browser: InspectorBrowserModel) { self.browser = browser }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            Task { @MainActor in
                if let url = webView.url?.absoluteString { browser.urlString = url }
                browser.canGoBack = webView.canGoBack
                browser.canGoForward = webView.canGoForward
            }
        }
    }
}
