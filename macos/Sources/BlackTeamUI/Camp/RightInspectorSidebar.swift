import SwiftUI
import AppKit
import WebKit
import BlackTeamKit

/// One browser tab's native WKWebView state: kept alive on the owning `InspectorBrowserModel` so it survives
/// tab switches and the sidebar being collapsed and reopened.
@MainActor
final class BrowserTabState: Identifiable {
    let id: String
    var urlString = ""
    var title = ""
    var canGoBack = false
    var canGoForward = false
    /// Bumped on every snapshot/navigation; a `click_ref`/`fill_ref` with a `snapshot_id` from an older value is rejected as stale.
    var snapshotId = 0
    private var ownedWebView: WKWebView?
    var webView: WKWebView? { ownedWebView }

    init(id: String) { self.id = id }

    func ensureWebView() -> WKWebView {
        if let existing = ownedWebView { return existing }
        let view = WKWebView(frame: .zero)
        ownedWebView = view
        return view
    }
}

/// Up to 4 tabs (`tab-1`...`tab-4`) of native WKWebView state, driven by the model's `browser` tool and shown in
/// the Right Inspector Sidebar's Browser tab. `tab-1` is the default active tab shown in the sidebar; up to 3
/// more run in the background (their WKWebViews are never mounted in SwiftUI) and keep loading even while the
/// sidebar is collapsed.
@MainActor
final class InspectorBrowserModel: ObservableObject {
    static let maxTabs = 4
    static let defaultTab = "tab-1"

    /// Tabs currently open, in the order they were created. Always contains at least `tab-1`.
    @Published private(set) var tabOrder: [String] = [InspectorBrowserModel.defaultTab]
    /// The tab shown in the sidebar's web view.
    @Published var activeTabId = InspectorBrowserModel.defaultTab
    private var tabs: [String: BrowserTabState] = [InspectorBrowserModel.defaultTab: BrowserTabState(id: InspectorBrowserModel.defaultTab)]

    /// The address bar text for the active tab, bound to by `BrowserTab`'s `TextField`.
    @Published var urlString = "http://localhost:3000"
    @Published var canGoBack = false
    @Published var canGoForward = false

    var webView: WKWebView? { tabs[activeTabId]?.webView }
    var hasMultipleTabs: Bool { tabOrder.count > 1 }

    func title(_ tabId: String) -> String { tabs[tabId]?.title ?? "" }
    func url(_ tabId: String) -> String { tabs[tabId]?.urlString ?? "" }

    /// The tab for `id`, creating it (and a backing `BrowserTabState`) on first use.
    private func state(_ id: String) -> BrowserTabState {
        if let existing = tabs[id] { return existing }
        let created = BrowserTabState(id: id)
        tabs[id] = created
        if !tabOrder.contains(id) { tabOrder.append(id) }
        return created
    }

    /// Refreshes the published `urlString`/`canGoBack`/`canGoForward` the sidebar's toolbar reads, from whichever
    /// tab is active, after a tab switch or a background tab's navigation finished.
    private func syncActivePublished() {
        let active = state(activeTabId)
        urlString = active.urlString.isEmpty ? urlString : active.urlString
        canGoBack = active.canGoBack
        canGoForward = active.canGoForward
    }

    func selectTab(_ id: String) {
        activeTabId = id
        syncActivePublished()
    }

    func ensureWebView(_ tabId: String? = nil) -> WKWebView { state(tabId ?? activeTabId).ensureWebView() }

    /// Loads `raw` into `tabId` (default the active tab), auto-prepending `http://` for localhost/127.0.0.1 and
    /// `https://` otherwise.
    func load(_ raw: String, tabId: String? = nil) {
        let id = tabId ?? activeTabId
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var text = trimmed
        if !text.contains("://") {
            text = (text.hasPrefix("localhost") || text.hasPrefix("127.0.0.1")) ? "http://\(text)" : "https://\(text)"
        }
        guard let url = URL(string: text) else { return }
        let tab = state(id)
        tab.urlString = text
        if id == activeTabId { urlString = text }
        tab.ensureWebView().load(URLRequest(url: url))
    }

    func goBack() { webView?.goBack() }
    func goForward() { webView?.goForward() }
    func reload() { webView?.reload() }

    /// Called by `InspectorWebView.Coordinator` once the active tab's own navigation finishes.
    func navigationFinished(_ tabId: String, url: String?, title: String?, canGoBack: Bool, canGoForward: Bool) {
        let tab = state(tabId)
        if let url { tab.urlString = url }
        if let title { tab.title = title }
        tab.canGoBack = canGoBack
        tab.canGoForward = canGoForward
        if tabId == activeTabId { syncActivePublished() }
    }

    /// Runs one `BrowserCommand` from the model's `browser` tool against the right tab's WKWebView.
    func runBrowserCommand(_ command: BrowserCommand) async throws -> String {
        let tabId = command.tabId ?? activeTabId
        switch command.action {
        case "open":
            guard let url = command.url, !url.isEmpty else { return "Give a url to open." }
            load(url, tabId: tabId)
            await waitForLoad(tabId)
            return try await indexedSnapshot(tabId)
        case "read", "snapshot":
            return try await indexedSnapshot(tabId)
        case "search":
            guard let query = command.query, !query.isEmpty else { return "Give a search query." }
            return try await search(query, tabId: tabId)
        case "open_many":
            guard let urls = command.urls, !urls.isEmpty else { return "Give up to 4 urls." }
            return try await openMany(urls)
        case "tabs":
            return listTabs()
        case "close":
            guard let target = command.tabId else { return "Give a tab_id to close." }
            return closeTab(target)
        case "click":
            return try await evalClick(selector: command.selector, text: command.text, tabId: tabId)
        case "click_ref":
            guard let ref = command.ref else { return "Give a ref number from the last snapshot." }
            return try await clickRef(ref, snapshotId: command.snapshotId, tabId: tabId)
        case "type":
            return try await evalType(selector: command.selector, text: command.text, tabId: tabId)
        case "fill_ref":
            guard let ref = command.ref else { return "Give a ref number from the last snapshot." }
            return try await fillRef(ref, text: command.text ?? "", submit: command.submit == true, snapshotId: command.snapshotId, tabId: tabId)
        case "eval":
            guard let script = command.script, !script.isEmpty else { return "Give a script to run." }
            return try await evalScript(script, tabId: tabId)
        default:
            return "Unknown browser action \(command.action). Use open, read, snapshot, search, open_many, tabs, close, click_ref, fill_ref or eval."
        }
    }

    // MARK: Tabs

    private func listTabs() -> String {
        tabOrder.map { id in
            let tab = state(id)
            let marker = id == activeTabId ? "*" : " "
            return "\(marker)\(id)  \(tab.title.isEmpty ? "(untitled)" : tab.title)  \(tab.urlString)"
        }.joined(separator: "\n")
    }

    private func closeTab(_ id: String) -> String {
        guard tabOrder.contains(id) else { return "No tab \(id) is open." }
        guard id != Self.defaultTab else {
            // tab-1 is the default tab shown in the sidebar; "closing" it clears it instead of removing the slot.
            let tab = state(id)
            tab.webView?.loadHTMLString("", baseURL: nil)
            tab.urlString = ""; tab.title = ""
            if id == activeTabId { urlString = "" }
            return "Cleared \(id)."
        }
        tabs.removeValue(forKey: id)
        tabOrder.removeAll { $0 == id }
        if activeTabId == id { selectTab(Self.defaultTab) }
        return "Closed \(id)."
    }

    /// Polls `isLoading` up to 10s. The web view has no awaitable "load finished" of its own here, so this is
    /// the simplest correct wait that does not require adding a second navigation delegate.
    private func waitForLoad(_ tabId: String) async {
        let webView = ensureWebView(tabId)
        let deadline = Date().addingTimeInterval(10)
        // Give WKWebView a brief moment to flip `isLoading` to true after `load(_:)` starts.
        try? await Task.sleep(nanoseconds: 150_000_000)
        while webView.isLoading, Date() < deadline {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    /// Waits briefly for any in-flight navigation/DOM settle after a click or fill, without requiring a
    /// full `isLoading` cycle (many clicks only mutate the DOM, they don't navigate).
    private func waitForSettle(_ tabId: String) async {
        await waitForLoad(tabId)
        try? await Task.sleep(nanoseconds: 200_000_000)
    }

    private static func jsString(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "\\'")
            .replacingOccurrences(of: "\n", with: "\\n")
    }

    // MARK: Set-of-mark indexed snapshot

    /// Tags up to 40 visible interactive elements in the live DOM with `data-bt-ref="1..N"` and
    /// `data-bt-snap="<snapshotId>"`, then returns `Tab: <id> | Snapshot: <id>` plus the page text and the
    /// indexed element list, in the exact shape `click_ref`/`fill_ref` expect to be given back a ref number.
    private func indexedSnapshot(_ tabId: String) async throws -> String {
        let tab = state(tabId)
        let webView = tab.ensureWebView()
        tab.snapshotId += 1
        let snapshotId = tab.snapshotId
        let script = """
        (function() {
          var snap = '\(snapshotId)';
          var selector = 'a,button,input,textarea,select,[role="button"],[role="link"],[role="textbox"]';
          var nodes = Array.from(document.querySelectorAll(selector)).filter(function(el) {
            var r = el.getBoundingClientRect();
            var style = window.getComputedStyle(el);
            return r.width > 0 && r.height > 0 && style.visibility !== 'hidden' && style.display !== 'none';
          }).slice(0, 40);
          var elements = nodes.map(function(el, i) {
            var ref = i + 1;
            el.setAttribute('data-bt-ref', String(ref));
            el.setAttribute('data-bt-snap', snap);
            var tag = el.tagName.toLowerCase();
            var role = (el.getAttribute('role') || '').toLowerCase();
            var kind = tag === 'input' ? ('input:' + (el.getAttribute('type') || 'text')) : (role || tag);
            var label = (el.innerText || el.getAttribute('aria-label') || el.getAttribute('placeholder') || el.value || '').trim().replace(/\\s+/g, ' ').slice(0, 60);
            var value = (tag === 'input' || tag === 'textarea') ? (el.value || '') : null;
            return { ref: ref, kind: kind, label: label, value: value };
          });
          return JSON.stringify({
            title: document.title || '',
            url: location.href,
            text: (document.body ? document.body.innerText : '').slice(0, 3500),
            elements: elements
          });
        })();
        """
        guard let raw = try await webView.evaluateJavaScript(script) as? String,
              let data = raw.data(using: .utf8),
              let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return "Could not read the page."
        }
        let title = parsed["title"] as? String ?? "", url = parsed["url"] as? String ?? "", text = parsed["text"] as? String ?? ""
        tab.title = title; tab.urlString = url
        if tabId == activeTabId { syncActivePublished() }
        let elements = parsed["elements"] as? [[String: Any]] ?? []
        let lines = elements.map { element -> String in
            let ref = element["ref"] as? Int ?? 0, kind = element["kind"] as? String ?? "", label = element["label"] as? String ?? ""
            let value = element["value"] as? String
            let valuePart = value.map { " (value: \"\($0)\")" } ?? ""
            return "[\(ref)] [\(kind)] \"\(label)\"\(valuePart)"
        }
        let elementsText = lines.isEmpty ? "(none)" : lines.joined(separator: "\n")
        return "Tab: \(tabId) | Snapshot: \(snapshotId)\nTitle: \(title)\nURL: \(url)\n\nText:\n\(text)\n\nInteractive Elements (use click_ref / fill_ref with ref number):\n\(elementsText)"
    }

    /// Loads a DuckDuckGo HTML search (clean, fast, no CAPTCHA) and returns the indexed snapshot of the results.
    private func search(_ query: String, tabId: String) async throws -> String {
        guard let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else { return "Could not encode that query." }
        load("https://html.duckduckgo.com/html/?q=\(encoded)", tabId: tabId)
        await waitForLoad(tabId)
        return try await indexedSnapshot(tabId)
    }

    /// Opens up to 4 URLs concurrently across tabs (creating or reusing background tabs), waits for all loads
    /// in parallel, and returns one compact digest: URL, title, the first 1200 characters of text, and the tab it loaded into.
    private func openMany(_ urls: [String]) async throws -> String {
        let targets = Array(urls.prefix(Self.maxTabs))
        // Assigns tab-1..tab-N in order, reusing whichever of those slots already exist.
        let assigned: [(url: String, tabId: String)] = targets.enumerated().map { index, url in (url, "tab-\(index + 1)") }
        for (url, tabId) in assigned { load(url, tabId: tabId) }
        await withTaskGroup(of: Void.self) { group in
            for (_, tabId) in assigned { group.addTask { await self.waitForLoad(tabId) } }
        }
        var digests: [String] = []
        for (url, tabId) in assigned {
            let tab = state(tabId)
            let script = "JSON.stringify({title: document.title || '', url: location.href, text: (document.body ? document.body.innerText : '').slice(0, 1200)})"
            guard let raw = try? await tab.ensureWebView().evaluateJavaScript(script) as? String,
                  let data = raw.data(using: .utf8),
                  let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: String] else {
                digests.append("[\(tabId)] \(url) \u{2014} could not read the page.")
                continue
            }
            let title = parsed["title"] ?? "", finalUrl = parsed["url"] ?? url, text = parsed["text"] ?? ""
            tab.title = title; tab.urlString = finalUrl
            digests.append("[\(tabId)] \(finalUrl)\nTitle: \(title)\n\(text)")
        }
        if assigned.contains(where: { $0.tabId == activeTabId }) { syncActivePublished() }
        return digests.joined(separator: "\n\n\u{2014}\u{2014}\u{2014}\n\n")
    }

    // MARK: Click / fill by ref

    private func requireFreshSnapshot(_ tab: BrowserTabState, _ snapshotId: String?) -> String? {
        guard let snapshotId, !snapshotId.isEmpty else { return nil }
        guard String(tab.snapshotId) == snapshotId else {
            return "Snapshot is stale \u{2014} call browser read/snapshot first."
        }
        return nil
    }

    private func clickRef(_ ref: Int, snapshotId: String?, tabId: String) async throws -> String {
        let tab = state(tabId)
        if let stale = requireFreshSnapshot(tab, snapshotId) { return stale }
        let webView = tab.ensureWebView()
        let script = """
        (function() {
          var el = document.querySelector('[data-bt-ref="\(ref)"]');
          if (!el) return 'No element with ref \(ref) in the current snapshot.';
          el.click();
          return 'Clicked ref \(ref).';
        })();
        """
        let result = try await webView.evaluateJavaScript(script)
        let message = (result as? String) ?? "Click attempted."
        await waitForSettle(tabId)
        return "\(message)\n\n\(try await indexedSnapshot(tabId))"
    }

    /// Sets the matched element's value through the native `HTMLInputElement`/`HTMLTextAreaElement` prototype
    /// setter (not the overridden instance property), so a React/Vue controlled input notices the change, then
    /// dispatches `input` and `change`. Optionally submits the form or sends Enter.
    private func fillRef(_ ref: Int, text: String, submit: Bool, snapshotId: String?, tabId: String) async throws -> String {
        let tab = state(tabId)
        if let stale = requireFreshSnapshot(tab, snapshotId) { return stale }
        let webView = tab.ensureWebView()
        let value = Self.jsString(text)
        let script = """
        (function() {
          var el = document.querySelector('[data-bt-ref="\(ref)"]');
          if (!el) return 'No element with ref \(ref) in the current snapshot.';
          var proto = el.tagName.toLowerCase() === 'textarea' ? window.HTMLTextAreaElement.prototype : window.HTMLInputElement.prototype;
          var setter = Object.getOwnPropertyDescriptor(proto, 'value');
          if (setter && setter.set) { setter.set.call(el, '\(value)'); } else { el.value = '\(value)'; }
          el.dispatchEvent(new Event('input', { bubbles: true }));
          el.dispatchEvent(new Event('change', { bubbles: true }));
          if (\(submit ? "true" : "false")) {
            var form = el.form;
            if (form && typeof form.requestSubmit === 'function') { form.requestSubmit(); }
            else if (form) { form.submit(); }
            else {
              el.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', code: 'Enter', keyCode: 13, bubbles: true }));
              el.dispatchEvent(new KeyboardEvent('keyup', { key: 'Enter', code: 'Enter', keyCode: 13, bubbles: true }));
            }
          }
          return 'Filled ref \(ref).';
        })();
        """
        let result = try await webView.evaluateJavaScript(script)
        let message = (result as? String) ?? "Fill attempted."
        await waitForSettle(tabId)
        return "\(message)\n\n\(try await indexedSnapshot(tabId))"
    }

    // MARK: Legacy selector/text actions (kept for backwards compatibility)

    private func evalClick(selector: String?, text: String?, tabId: String) async throws -> String {
        let webView = state(tabId).ensureWebView()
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

    /// Focuses the matched element, sets its value, and dispatches `input`/`change`. The legacy `type` action has
    /// no explicit submit flag, so this does not try to guess a form submission; use `fill_ref` with `submit: true`,
    /// or follow up with a `click`/`click_ref` on the submit button.
    private func evalType(selector: String?, text: String?, tabId: String) async throws -> String {
        let webView = state(tabId).ensureWebView()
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

    private func evalScript(_ script: String, tabId: String) async throws -> String {
        let webView = state(tabId).ensureWebView()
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
            if browser.hasMultipleTabs {
                HStack(spacing: 6) {
                    ForEach(browser.tabOrder, id: \.self) { tabId in tabChip(tabId) }
                }
                .padding(.horizontal, 16).padding(.top, 8)
            }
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
                InspectorWebView(browser: browser).id(browser.activeTabId).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear { urlField = browser.urlString }
        .onChange(of: browser.urlString) { _, next in urlField = next }
    }

    /// A subtle compact chip for one open tab, shown in the toolbar only once more than one tab is open.
    private func tabChip(_ tabId: String) -> some View {
        let selected = tabId == browser.activeTabId
        let title = browser.title(tabId)
        return Button { browser.selectTab(tabId) } label: {
            Text(title.isEmpty ? tabId : title).font(BTFont.mono(10.5)).lineLimit(1)
                .foregroundStyle(selected ? theme.ink : theme.muted)
                .padding(.horizontal, 9).frame(height: 22).frame(maxWidth: 110)
                .background(RoundedRectangle(cornerRadius: 11).fill(selected ? theme.surface : theme.field))
                .overlay(RoundedRectangle(cornerRadius: 11).stroke(selected ? theme.accent : theme.line, lineWidth: 1))
        }
        .buttonStyle(.plain)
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

/// The real AppKit `WKWebView` for the active tab, bound to the persistent `InspectorBrowserModel` so it keeps
/// its page across tab switches and sidebar collapse/expand. `BrowserTab` gives this view `.id(activeTabId)`,
/// so SwiftUI makes a fresh one (mounting that tab's own already-loading `WKWebView`) whenever the active tab changes.
private struct InspectorWebView: NSViewRepresentable {
    let browser: InspectorBrowserModel

    func makeNSView(context: Context) -> WKWebView {
        let tabId = browser.activeTabId
        let alreadyLoaded = browser.webView != nil
        let view = browser.ensureWebView(tabId)
        view.navigationDelegate = context.coordinator
        if !alreadyLoaded, let url = URL(string: browser.url(tabId)), !browser.url(tabId).isEmpty { view.load(URLRequest(url: url)) }
        return view
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(browser: browser, tabId: browser.activeTabId) }

    final class Coordinator: NSObject, WKNavigationDelegate {
        let browser: InspectorBrowserModel
        let tabId: String
        init(browser: InspectorBrowserModel, tabId: String) { self.browser = browser; self.tabId = tabId }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            Task { @MainActor in
                browser.navigationFinished(tabId, url: webView.url?.absoluteString, title: webView.title, canGoBack: webView.canGoBack, canGoForward: webView.canGoForward)
            }
        }
    }
}
