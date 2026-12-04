import SwiftUI

// Every colour, radius, spacing and shadow token from src/theme.css, for the three themes
// the Linux app defines: Covert (matte black), Light (cool paper) and Ghost (lights off).

extension Color {
    /// "#rrggbb" or "#rrggbbaa", as written in the CSS.
    init(css: String) {
        var hex = css.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        if hex.count == 3 { hex = hex.map { "\($0)\($0)" }.joined() }
        var value: UInt64 = 0
        Scanner(string: hex).scanHexInt64(&value)
        let hasAlpha = hex.count == 8
        let r = Double((value >> (hasAlpha ? 24 : 16)) & 0xFF) / 255
        let g = Double((value >> (hasAlpha ? 16 : 8)) & 0xFF) / 255
        let b = Double((value >> (hasAlpha ? 8 : 0)) & 0xFF) / 255
        let a = hasAlpha ? Double(value & 0xFF) / 255 : 1
        self.init(.sRGB, red: r, green: g, blue: b, opacity: a)
    }
}

/// The person's appearance choice. Stored in `@AppStorage(ThemeSetting.storageKey)`.
public enum ThemeSetting: String, CaseIterable, Identifiable {
    case system, covert, light, ghost
    public var id: String { rawValue }
    public static let storageKey = "black-team-theme"
    public var label: String {
        switch self {
        case .system: return "Match system"
        case .covert: return "Covert"
        case .light: return "Light"
        case .ghost: return "Ghost"
        }
    }
}

struct ShadowSpec {
    struct Layer { var color: Color; var radius: CGFloat; var y: CGFloat }
    var layers: [Layer]
    static let none = ShadowSpec(layers: [])
}

struct HazeLayer {
    var cx: CGFloat, cy: CGFloat   // centre as a fraction of the window
    var rx: CGFloat, ry: CGFloat   // radii in points
    var color: Color
    var stop: CGFloat              // where the colour has faded to nothing, as a fraction of the radius
}

struct Theme {
    enum ID: String { case covert, light, ghost }
    var id: ID
    var isDark: Bool

    // Surfaces
    var bg: Color, sidebar: Color, surface: Color, surface2: Color, field: Color, edge: Color
    // Type
    var ink: Color, ink2: Color, muted: Color, faint: Color
    // Lines
    var line: Color, line2: Color
    // Accent and buttons
    var accent: Color, accent2: Color, onAccent: Color, ring: Color
    var btnPrimaryBg: Color, btnPrimaryInk: Color, btnPrimaryLine: Color, btnPrimaryHover: Color
    // Status
    var ok: Color, okBg: Color, okLine: Color
    var warn: Color, warnBg: Color, warnLine: Color
    var bad: Color, badBg: Color, badLine: Color
    // Depth
    var shadow: ShadowSpec, shadowLg: ShadowSpec
    // Brand artwork
    var brandBg: Color, brandCaption: Color, mist1: Color, mist2: Color, mist3: Color
    // Background haze
    var hazeLayers: [HazeLayer]
    var hazeBase: [Gradient.Stop]

    // Shape and spacing (the CSS has one radius pair and a 38px control height).
    static let radius: CGFloat = 6
    static let radiusLg: CGFloat = 10
    static let control: CGFloat = 38
    enum Space {
        static let xs: CGFloat = 4, s: CGFloat = 8, m: CGFloat = 12, l: CGFloat = 16, xl: CGFloat = 24, xxl: CGFloat = 32
    }

    static func resolve(_ setting: ThemeSetting, system: ColorScheme) -> Theme {
        switch setting {
        case .system: return system == .light ? .light : .covert
        case .covert: return .covert
        case .light: return .light
        case .ghost: return .ghost
        }
    }

    /// Matte stealth black: flat opaque surfaces, zero glow, zero haze. A single restrained bone accent and a
    /// quiet 6pt green dot for "running / local" are the only colour accents in the whole app.
    static let covert: Theme = {
        let accent = Color(css: "#C9A072")
        return Theme(
            id: .covert, isDark: true,
            bg: Color(css: "#0A0B0D"), sidebar: Color(css: "#111317"), surface: Color(css: "#171A21"),
            surface2: Color(css: "#20242E"), field: Color(css: "#0D0F13"), edge: Color(css: "#ffffff24"),
            ink: Color(css: "#F5F6F8"), ink2: Color(css: "#D0D5DC"), muted: Color(css: "#939CA8"), faint: Color(css: "#6E7784"),
            line: Color(css: "#ffffff18"), line2: Color(css: "#ffffff28"),
            accent: accent, accent2: Color(css: "#DDB78B"), onAccent: Color(css: "#110E0B"), ring: Color(css: "#C9A07228"),
            btnPrimaryBg: accent, btnPrimaryInk: Color(css: "#110E0B"), btnPrimaryLine: Color(css: "#DDB78B"), btnPrimaryHover: Color(css: "#DDB78B"),
            ok: Color(css: "#4C9A6B"), okBg: Color(css: "#15201A"), okLine: Color(css: "#2A3E31"),
            warn: Color(css: "#C9B27F"), warnBg: Color(css: "#201C14"), warnLine: Color(css: "#463B26"),
            bad: Color(css: "#C47A7A"), badBg: Color(css: "#201617"), badLine: Color(css: "#483034"),
            shadow: ShadowSpec(layers: [.init(color: Color.black.opacity(0.42), radius: 14, y: 6), .init(color: Color.black.opacity(0.28), radius: 2, y: 1)]),
            shadowLg: ShadowSpec(layers: [.init(color: Color.black.opacity(0.55), radius: 24, y: 12), .init(color: Color.black.opacity(0.32), radius: 4, y: 2)]),
            brandBg: Color(css: "#0A0B0D"), brandCaption: Color(css: "#939CA8"),
            mist1: .clear, mist2: .clear, mist3: .clear,
            hazeLayers: [],
            hazeBase: [.init(color: Color(css: "#0A0B0D"), location: 0), .init(color: Color(css: "#0A0B0D"), location: 1)])
    }()

    static let light: Theme = {
        var t = covert
        t.id = .light; t.isDark = false
        t.bg = Color(css: "#E8EBF0"); t.sidebar = Color(css: "#F2F4F7"); t.surface = Color(css: "#FFFFFF")
        t.surface2 = Color(css: "#F4F6F9"); t.field = Color(css: "#E9EDF2"); t.edge = Color(css: "#FFFFFF")
        t.ink = Color(css: "#12151A"); t.ink2 = Color(css: "#343B46"); t.muted = Color(css: "#5F6875"); t.faint = Color(css: "#7E8794")
        t.line = Color(css: "#D4DAE2"); t.line2 = Color(css: "#BCC5D0")
        t.accent = Color(css: "#9C6936"); t.accent2 = Color(css: "#B37B44"); t.onAccent = Color(css: "#FFFFFF"); t.ring = Color(css: "#9C693622")
        t.btnPrimaryBg = Color(css: "#171B22"); t.btnPrimaryInk = Color(css: "#FFFFFF"); t.btnPrimaryLine = Color(css: "#171B22"); t.btnPrimaryHover = Color(css: "#282F3B")
        t.ok = Color(css: "#2f6b4a"); t.okBg = Color(css: "#e9f3ed"); t.okLine = Color(css: "#bcd8c7")
        t.warn = Color(css: "#7a5a14"); t.warnBg = Color(css: "#f9f2dd"); t.warnLine = Color(css: "#e4d3a4")
        t.bad = Color(css: "#9a3843"); t.badBg = Color(css: "#f9e9eb"); t.badLine = Color(css: "#e5bfc4")
        t.shadow = ShadowSpec(layers: [.init(color: Color.black.opacity(0.07), radius: 10, y: 3), .init(color: Color.black.opacity(0.04), radius: 2, y: 1)])
        t.shadowLg = ShadowSpec(layers: [.init(color: Color.black.opacity(0.12), radius: 22, y: 8), .init(color: Color.black.opacity(0.05), radius: 3, y: 1)])
        t.brandCaption = Color(css: "#5F6875")
        t.mist1 = .clear; t.mist2 = .clear; t.mist3 = .clear
        t.hazeLayers = []
        t.hazeBase = [.init(color: Color(css: "#E8EBF0"), location: 0), .init(color: Color(css: "#E8EBF0"), location: 1)]
        return t
    }()

    static let ghost: Theme = {
        var t = covert
        t.id = .ghost; t.isDark = true
        t.bg = .black; t.sidebar = .black; t.surface = .black; t.surface2 = Color(css: "#0b0c0e"); t.field = .black; t.edge = .clear
        t.ink = Color(css: "#d6d9dd"); t.ink2 = Color(css: "#a4a9b0"); t.muted = Color(css: "#6e737b"); t.faint = Color(css: "#4e535a")
        t.line = Color(css: "#1c1f23"); t.line2 = Color(css: "#30343a")
        t.accent = Color(css: "#e4e7eb"); t.accent2 = .white; t.onAccent = .black; t.ring = Color(css: "#e4e7eb22")
        t.btnPrimaryBg = .clear; t.btnPrimaryInk = t.accent; t.btnPrimaryLine = Color(css: "#8e949c"); t.btnPrimaryHover = Color(css: "#ffffff12")
        t.ok = Color(css: "#8fb8a0"); t.okBg = .clear; t.okLine = Color(css: "#2b4637")
        t.warn = Color(css: "#c9b27f"); t.warnBg = .clear; t.warnLine = Color(css: "#4a4027")
        t.bad = Color(css: "#d49a9a"); t.badBg = .clear; t.badLine = Color(css: "#55343a")
        t.shadow = .none
        t.shadowLg = .none
        t.mist1 = .clear; t.mist2 = .clear; t.mist3 = .clear
        t.hazeLayers = []
        t.hazeBase = [.init(color: .black, location: 0), .init(color: .black, location: 1)]
        return t
    }()
}

// MARK: - Environment

private struct ThemeKey: EnvironmentKey { static let defaultValue = Theme.covert }
private struct FlatLayoutKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    var btTheme: Theme {
        get { self[ThemeKey.self] }
        set { self[ThemeKey.self] = newValue }
    }
    /// True when rendering to an image: scroll views draw nothing there, so views lay out in full instead.
    var btFlatLayout: Bool {
        get { self[FlatLayoutKey.self] }
        set { self[FlatLayoutKey.self] = newValue }
    }
}

/// The window background: base colour plus the soft haze of light.
struct ThemeBackground: View {
    let theme: Theme
    var body: some View {
        GeometryReader { geo in
            ZStack {
                theme.bg
                LinearGradient(stops: theme.hazeBase, startPoint: UnitPoint(x: 0.38, y: 0), endPoint: UnitPoint(x: 0.62, y: 1))
                Canvas { ctx, size in
                    for layer in theme.hazeLayers.reversed() {
                        var c = ctx
                        c.translateBy(x: layer.cx * size.width, y: layer.cy * size.height)
                        c.scaleBy(x: 1, y: layer.ry / layer.rx)
                        let radius = layer.rx * layer.stop
                        let rect = CGRect(x: -radius, y: -radius, width: radius * 2, height: radius * 2)
                        c.fill(Path(ellipseIn: rect),
                               with: .radialGradient(Gradient(colors: [layer.color, layer.color.opacity(0)]),
                                                     center: .zero, startRadius: 0, endRadius: radius))
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height)
            }
        }
        .ignoresSafeArea()
    }
}

private struct Themed: ViewModifier {
    @AppStorage(ThemeSetting.storageKey) private var stored = ThemeSetting.system.rawValue
    @AppStorage(TextWeightSetting.storageKey) private var plainHeadings = false
    @Environment(\.colorScheme) private var scheme
    let forced: ThemeSetting?

    func body(content: Content) -> some View {
        let setting = forced ?? ThemeSetting(rawValue: stored) ?? .system
        let theme = Theme.resolve(setting, system: scheme)
        content
            .environment(\.btTheme, theme)
            .font(BTFont.body())
            .foregroundStyle(theme.ink)
            .tint(theme.accent)
            .background(ThemeBackground(theme: theme))
            // Following the system must not feed back into the scheme it follows.
            .preferredColorScheme(setting == .system ? nil : (theme.isDark ? .dark : .light))
            // Fonts are chosen when a view is built, so the whole window is rebuilt when the weight choice changes.
            .id(plainHeadings)
    }
}

public extension View {
    /// Applies the saved appearance (or `forcing`) to this view and everything inside it.
    /// Put it once on the root of each window.
    func blackTeamTheme(forcing: ThemeSetting? = nil) -> some View {
        modifier(Themed(forced: forcing))
    }
}

extension View {
    func btShadow(_ spec: ShadowSpec) -> some View {
        spec.layers.reduce(AnyView(self)) { view, layer in
            AnyView(view.shadow(color: layer.color, radius: layer.radius, x: 0, y: layer.y))
        }
    }
}
