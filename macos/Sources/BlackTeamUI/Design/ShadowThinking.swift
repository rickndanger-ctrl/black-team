import SwiftUI
import AppKit
import BlackTeamKit

/// Witty, stealthy local-AI status lines shown while `/blackteam` is thinking, coding, or generating locally.
enum ShadowThinkingCatalog {
    static let phrases: [String] = [
        "Sneaking around the idea\u{2026}",
        "Coding in the shadows\u{2026}",
        "Letting the darkness take the code away\u{2026}",
        "Whispering to local silicon\u{2026}",
        "Conspiring completely offline\u{2026}",
        "Scheming in the dark\u{2026}",
        "Smuggling tokens across Metal\u{2026}",
        "Skulking through the syntax\u{2026}",
        "Tiptoeing past the cloud\u{2026}",
        "Brewing quiet mischief\u{2026}",
        "Prowling through local weights\u{2026}",
        "Working off the grid\u{2026}",
        "Slipping logic through the back door\u{2026}",
        "Plotting in warm silence\u{2026}",
    ]

    /// Stable starting offset derived from a message/thread seed so consecutive turns open on different lines.
    static func startIndex(for seed: String) -> Int {
        guard !phrases.isEmpty else { return 0 }
        let hash = seed.unicodeScalars.reduce(UInt64(5381)) { (($0 << 5) &+ $0) &+ UInt64($1.value) }
        return Int(hash % UInt64(phrases.count))
    }

    static func phrase(at step: Int, seed: String) -> String {
        guard !phrases.isEmpty else { return "Coding in the shadows\u{2026}" }
        let idx = (startIndex(for: seed) + max(0, step)) % phrases.count
        return phrases[idx]
    }
}

/// The sneaky `/blackteam` agent mascot (transparent cutout from Resources/blackteam-mascot.png).
/// Renders directly on the warm paper canvas in Light mode and inside a soft warm parchment disc on dark themes.
/// When `thinking` is true, dons sleek stealth sunglasses and bounces/waves his head playfully.
struct BlackTeamMascot: View {
    var size: CGFloat = 34
    var animated: Bool = false
    var wearingShades: Bool = false
    @Environment(\.btTheme) private var theme
    @Environment(\.btFlatLayout) private var flatLayout

    private static let cachedImage: NSImage? = {
        guard let url = Bundle.module.url(forResource: "blackteam-mascot", withExtension: "png") else { return nil }
        return NSImage(contentsOf: url)
    }()

    var body: some View {
        if animated && !flatLayout {
            TimelineView(.animation(minimumInterval: 1.0 / 24.0)) { context in
                let t = context.date.timeIntervalSinceReferenceDate
                let wave = sin(t * 2.8) * 7.0
                let hop = -abs(sin(t * 4.6)) * min(4.0, size * 0.11)
                let shimmer = (sin(t * 3.2) + 1.0) * 0.5
                mascotMark(glintPhase: shimmer)
                    .rotationEffect(.degrees(wave), anchor: .bottom)
                    .offset(y: hop)
            }
        } else {
            mascotMark(glintPhase: 0.4)
        }
    }

    @ViewBuilder private func mascotMark(glintPhase: Double) -> some View {
        if let nsImage = Self.cachedImage {
            let iconSize = theme.isDark ? size * 0.84 : size
            let character = ZStack {
                Image(nsImage: nsImage)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                if wearingShades {
                    StealthSunglasses(glintPhase: glintPhase)
                        .frame(width: iconSize * 0.44, height: iconSize * 0.145)
                        .rotationEffect(.degrees(-5.5))
                        .offset(x: iconSize * 0.036, y: -iconSize * 0.075)
                }
            }
            .frame(width: iconSize, height: iconSize)

            if theme.isDark {
                character
                    .frame(width: size, height: size)
                    .background(Circle().fill(Color(red: 0.96, green: 0.94, blue: 0.90)))
                    .overlay(Circle().stroke(theme.line, lineWidth: 1))
            } else {
                character
            }
        } else {
            BrandEmblem(size: size, cornerRadius: max(6, size * 0.24))
        }
    }
}

/// Sleek matte stealth shades with a warm bronze-cream glint that sit right across the mascot's eyes while thinking.
private struct StealthSunglasses: View {
    var glintPhase: Double

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let lensW = w * 0.43
            let bridgeW = w * 0.14
            HStack(spacing: 0) {
                lens(width: lensW, height: h)
                Rectangle()
                    .fill(Color(red: 0.10, green: 0.09, blue: 0.09))
                    .frame(width: bridgeW, height: max(1.5, h * 0.28))
                    .offset(y: -h * 0.16)
                lens(width: lensW, height: h)
            }
            .shadow(color: .black.opacity(0.35), radius: 1.5, y: 1)
        }
    }

    private func lens(width: CGFloat, height: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: height * 0.34, style: .continuous)
            .fill(
                LinearGradient(
                    colors: [
                        Color(red: 0.13, green: 0.12, blue: 0.11),
                        Color(red: 0.05, green: 0.05, blue: 0.05),
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            .overlay(
                RoundedRectangle(cornerRadius: height * 0.34, style: .continuous)
                    .stroke(Color(red: 0.80, green: 0.55, blue: 0.40).opacity(0.75), lineWidth: max(0.8, height * 0.11))
            )
            .overlay(alignment: .topLeading) {
                Capsule()
                    .fill(Color(red: 0.98, green: 0.95, blue: 0.90).opacity(0.45 + 0.35 * glintPhase))
                    .frame(width: width * 0.36, height: max(1.0, height * 0.18))
                    .rotationEffect(.degrees(-22))
                    .offset(x: width * 0.16, y: height * 0.22)
            }
            .frame(width: width, height: height)
    }
}

/// Open-canvas live thinking indicator with the sneaking `/blackteam` mascot (in shades!) and rotating shadowy local-AI phrases.
/// Action-required states (approval, stopping, offline) always keep their exact operational message.
struct ShadowThinkingStatus: View {
    let activity: ResponseActivity
    let seed: String
    @Environment(\.btTheme) private var theme
    @Environment(\.btFlatLayout) private var flatLayout
    @State private var startedAt = Date()

    private var usesWittyStatus: Bool {
        switch activity.phase {
        case .thinking, .preparing, .processing, .working, .responding:
            return true
        case .offline, .approval, .stopping:
            return false
        }
    }

    var body: some View {
        HStack(spacing: 11) {
            BlackTeamMascot(size: 34, animated: activity.glowing && usesWittyStatus, wearingShades: usesWittyStatus)
            if usesWittyStatus && !flatLayout {
                TimelineView(.periodic(from: startedAt, by: 2.8)) { context in
                    let step = Int(max(0, context.date.timeIntervalSince(startedAt)) / 2.8)
                    let phrase = ShadowThinkingCatalog.phrase(at: step, seed: seed)
                    Text(phrase)
                        .font(BTFont.mono(11.5, .medium))
                        .foregroundStyle(theme.accent)
                        .id(phrase)
                        .transition(.opacity)
                        .animation(.easeInOut(duration: 0.25), value: phrase)
                }
            } else {
                Text(usesWittyStatus ? ShadowThinkingCatalog.phrase(at: 0, seed: seed) : activity.label)
                    .font(BTFont.mono(11.5, .medium))
                    .foregroundStyle(activity.phase == .approval ? theme.warn : (usesWittyStatus ? theme.accent : theme.muted))
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(usesWittyStatus ? ShadowThinkingCatalog.phrase(at: 0, seed: seed) : activity.label)
    }
}
