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
        "Skipping through the shadows\u{2026}",
        "Dippin\u{2019} through the darkness\u{2026}",
        "Bouncing beyond the boundaries\u{2026}",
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
/// Adapts across all three themes:
/// - **Light**: crisp normal mascot directly on the warm studio parchment.
/// - **Ghost**: draped in a matte cream bedsheet ghost costume with cut-out eye holes peeking through.
/// - **Covert**: illuminated by a sleek overhead stealth spotlight cone & warm floor pool.
/// When `animated` / `wearingShades` is active (thinking), dons stealth shades and bounces/waves playfully.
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
                let flap = sin(t * 9.0)
                // Playful 6.5s cycle: slides stealth shades ON for ~3.6s, then slides them OFF for ~2.9s to peek!
                let cycle = t.truncatingRemainder(dividingBy: 6.5)
                let shadesAmount: Double = {
                    if cycle < 0.35 { return cycle / 0.35 }
                    if cycle < 3.6 { return 1.0 }
                    if cycle < 3.95 { return 1.0 - (cycle - 3.6) / 0.35 }
                    return 0.0
                }()
                themedMascot(glintPhase: shimmer, wave: wave, hop: hop, flap: flap, shadesAmount: wearingShades ? shadesAmount : 0)
            }
        } else {
            themedMascot(glintPhase: 0.4, wave: 0, hop: 0, flap: 0, shadesAmount: wearingShades ? 1.0 : 0)
        }
    }

    @ViewBuilder private func themedMascot(glintPhase: Double, wave: Double, hop: CGFloat, flap: Double, shadesAmount: Double) -> some View {
        if let nsImage = Self.cachedImage {
            switch theme.id {
            case .light:
                characterLayer(nsImage: nsImage, iconSize: size, glintPhase: glintPhase, flap: flap, shadesAmount: shadesAmount)
                    .rotationEffect(.degrees(wave), anchor: .bottom)
                    .offset(y: hop)
                    .frame(width: size, height: size)

            case .ghost:
                ghostCostumeMascot(nsImage: nsImage, iconSize: size, glintPhase: glintPhase, flap: flap, shadesAmount: shadesAmount)
                    .rotationEffect(.degrees(wave), anchor: .bottom)
                    .offset(y: hop)
                    .frame(width: size, height: size)

            case .covert:
                let stageW = size * 1.38
                let stageH = size * 1.24
                let iconSize = size * 0.86
                ZStack(alignment: .bottom) {
                    CovertSpotlightBackdrop()
                        .frame(width: stageW, height: stageH)
                    characterLayer(nsImage: nsImage, iconSize: iconSize, glintPhase: glintPhase, flap: flap, shadesAmount: shadesAmount)
                        .rotationEffect(.degrees(wave), anchor: .bottom)
                        .offset(y: hop - stageH * 0.08)
                }
                .frame(width: stageW, height: stageH)
            }
        } else {
            BrandEmblem(size: size, cornerRadius: max(6, size * 0.24))
        }
    }

    private func characterLayer(nsImage: NSImage, iconSize: CGFloat, glintPhase: Double, flap: Double, shadesAmount: Double) -> some View {
        ZStack {
            if animated && !flatLayout {
                FlappingWingsOverlay(iconSize: iconSize, flap: flap)
            }
            Image(nsImage: nsImage)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
            if shadesAmount > 0.01 {
                StealthSunglasses(glintPhase: glintPhase)
                    .frame(width: iconSize * 0.44, height: iconSize * 0.145)
                    .rotationEffect(.degrees(-5.5))
                    .offset(x: iconSize * 0.036, y: -iconSize * 0.075 - CGFloat(1.0 - shadesAmount) * iconSize * 0.14)
                    .opacity(shadesAmount)
            }
        }
        .frame(width: iconSize, height: iconSize)
    }

    /// Ghost-mode costume: matte off-white draped sheet over the charcoal body with scalloped hem,
    /// `/` slash antenna poking out top, and clean eye holes cut right over his sideways sneaky eyes.
    private func ghostCostumeMascot(nsImage: NSImage, iconSize: CGFloat, glintPhase: Double, flap: Double, shadesAmount: Double) -> some View {
        ZStack {
            if animated && !flatLayout {
                FlappingWingsOverlay(iconSize: iconSize, flap: flap)
            }
            // Base mascot (tilted `/` antenna pokes cleanly above the sheet, feet peek just under the hem)
            Image(nsImage: nsImage)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: iconSize, height: iconSize)

            // Draped bedsheet overlay with real cut-out eye holes using even-odd fill
            GhostSheetCutoutShape()
                .fill(
                    LinearGradient(
                        colors: [
                            Color(red: 0.97, green: 0.95, blue: 0.91),
                            Color(red: 0.90, green: 0.87, blue: 0.82),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    style: FillStyle(eoFill: true)
                )
                .overlay(
                    GhostSheetOutlineShape()
                        .stroke(Color(red: 0.78, green: 0.74, blue: 0.68).opacity(0.65), lineWidth: max(0.9, iconSize * 0.018))
                )
                .shadow(color: .black.opacity(0.24), radius: max(1.5, iconSize * 0.04), y: 2)
                .frame(width: iconSize, height: iconSize)

            if shadesAmount > 0.01 {
                StealthSunglasses(glintPhase: glintPhase)
                    .frame(width: iconSize * 0.44, height: iconSize * 0.145)
                    .rotationEffect(.degrees(-5.5))
                    .offset(x: iconSize * 0.036, y: -iconSize * 0.075 - CGFloat(1.0 - shadesAmount) * iconSize * 0.14)
                    .opacity(shadesAmount)
            }
        }
        .frame(width: iconSize, height: iconSize)
    }
}

/// Matte charcoal little side flippers/wings that flap rhythmically at the mascot's shoulders while working.
private struct FlappingWingsOverlay: View {
    let iconSize: CGFloat
    let flap: Double

    var body: some View {
        let wingColor = Color(red: 0.14, green: 0.135, blue: 0.13)
        let w = iconSize * 0.19
        let h = iconSize * 0.11
        ZStack {
            Capsule()
                .fill(wingColor)
                .frame(width: w, height: h)
                .rotationEffect(.degrees(-28 + flap * 28), anchor: .trailing)
                .offset(x: -iconSize * 0.36, y: iconSize * 0.07)
            Capsule()
                .fill(wingColor)
                .frame(width: w, height: h)
                .rotationEffect(.degrees(22 - flap * 28), anchor: .leading)
                .offset(x: iconSize * 0.36, y: iconSize * 0.04)
        }
    }
}

/// Outer silhouette of the draped ghost sheet, hugged tightly to the mascot's torso contour
/// with clean tucked armhole indents so both dark arms stick naturally out the sides and his feet peek beneath.
private struct GhostSheetOutlineShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        var p = Path()
        // Start at left temple just above left armhole
        p.move(to: CGPoint(x: w * 0.215, y: h * 0.49))
        // Smooth rounded hood hugging the head right below the `/` antenna (y ~ 0.205)
        p.addCurve(
            to: CGPoint(x: w * 0.505, y: h * 0.205),
            control1: CGPoint(x: w * 0.205, y: h * 0.285),
            control2: CGPoint(x: w * 0.34, y: h * 0.205)
        )
        p.addCurve(
            to: CGPoint(x: w * 0.785, y: h * 0.49),
            control1: CGPoint(x: w * 0.67, y: h * 0.205),
            control2: CGPoint(x: w * 0.79, y: h * 0.285)
        )
        // Right side: tuck gently inward behind the right arm so the arm pokes out cleanly through a hole
        p.addCurve(
            to: CGPoint(x: w * 0.765, y: h * 0.66),
            control1: CGPoint(x: w * 0.775, y: h * 0.545),
            control2: CGPoint(x: w * 0.76, y: h * 0.605)
        )
        // Flare gently below the right arm to the scalloped sheet hem (above feet)
        p.addCurve(
            to: CGPoint(x: w * 0.78, y: h * 0.775),
            control1: CGPoint(x: w * 0.775, y: h * 0.71),
            control2: CGPoint(x: w * 0.785, y: h * 0.745)
        )
        // Scalloped sheet hem revealing walking feet underneath
        p.addQuadCurve(to: CGPoint(x: w * 0.635, y: h * 0.77), control: CGPoint(x: w * 0.708, y: h * 0.835))
        p.addQuadCurve(to: CGPoint(x: w * 0.50, y: h * 0.78), control: CGPoint(x: w * 0.568, y: h * 0.725))
        p.addQuadCurve(to: CGPoint(x: w * 0.365, y: h * 0.77), control: CGPoint(x: w * 0.432, y: h * 0.835))
        p.addQuadCurve(to: CGPoint(x: w * 0.225, y: h * 0.775), control: CGPoint(x: w * 0.295, y: h * 0.725))
        // Flare gently up to the left armhole indent so the left arm stays fully visible outside the sheet
        p.addCurve(
            to: CGPoint(x: w * 0.235, y: h * 0.67),
            control1: CGPoint(x: w * 0.22, y: h * 0.74),
            control2: CGPoint(x: w * 0.228, y: h * 0.705)
        )
        p.addCurve(
            to: CGPoint(x: w * 0.215, y: h * 0.49),
            control1: CGPoint(x: w * 0.242, y: h * 0.61),
            control2: CGPoint(x: w * 0.225, y: h * 0.545)
        )
        p.closeSubpath()
        return p
    }
}

/// Ghost sheet with two clean oval cut-out eye holes positioned directly over the mascot's sideways eyes.
private struct GhostSheetCutoutShape: Shape {
    func path(in rect: CGRect) -> Path {
        var p = GhostSheetOutlineShape().path(in: rect)
        let w = rect.width, h = rect.height
        // Left eye hole (centered around x=0.43, y=0.435)
        let leftEye = CGRect(x: w * 0.345, y: h * 0.375, width: w * 0.165, height: h * 0.115)
        // Right eye hole (centered around x=0.635, y=0.415)
        let rightEye = CGRect(x: w * 0.555, y: h * 0.355, width: w * 0.165, height: h * 0.115)
        p.addEllipse(in: leftEye)
        p.addEllipse(in: rightEye)
        return p
    }
}

/// Covert-mode pure overhead stealth spotlight cone shining cleanly down onto the mascot (no enclosing circle).
private struct CovertSpotlightBackdrop: View {
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            ZStack {
                // Pure tapered overhead spotlight cone — bright warm beam fading smoothly down to the floor
                SpotlightConeShape()
                    .fill(
                        LinearGradient(
                            colors: [
                                Color(red: 0.98, green: 0.95, blue: 0.90).opacity(0.06),
                                Color(red: 0.96, green: 0.91, blue: 0.84).opacity(0.30),
                                Color(red: 0.95, green: 0.89, blue: 0.81).opacity(0.56),
                                Color(red: 0.94, green: 0.86, blue: 0.77).opacity(0.24),
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .mask(
                        LinearGradient(
                            stops: [
                                .init(color: .clear, location: 0.0),
                                .init(color: .white, location: 0.22),
                                .init(color: .white, location: 0.86),
                                .init(color: .clear, location: 1.0),
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )

                // Soft warm floor light ellipse right at the base of the cone under his feet
                Ellipse()
                    .fill(
                        LinearGradient(
                            colors: [
                                Color(red: 0.96, green: 0.90, blue: 0.82).opacity(0.34),
                                Color(red: 0.80, green: 0.55, blue: 0.40).opacity(0.14),
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .frame(width: w * 0.74, height: h * 0.14)
                    .blur(radius: 3)
                    .offset(y: h * 0.37)
            }
        }
    }
}

private struct SpotlightConeShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        var p = Path()
        p.move(to: CGPoint(x: w * 0.38, y: 0))
        p.addLine(to: CGPoint(x: w * 0.62, y: 0))
        p.addLine(to: CGPoint(x: w * 0.96, y: h * 0.90))
        p.addLine(to: CGPoint(x: w * 0.04, y: h * 0.90))
        p.closeSubpath()
        return p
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
                TimelineView(.animation(minimumInterval: 1.0 / 24.0)) { context in
                    let elapsed = max(0, context.date.timeIntervalSince(startedAt))
                    let step = Int(elapsed / 3.2)
                    let phrase = ShadowThinkingCatalog.phrase(at: step, seed: seed)
                    // Physical letter-by-letter ripple wave across the words, followed by three hopping periods (doot-doot-doot!)
                    let cleanBase = phrase.hasSuffix("\u{2026}") ? String(phrase.dropLast()) : phrase
                    WaveBouncingPhrase(baseText: cleanBase, elapsed: elapsed)
                        .id(phrase)
                        .transition(.opacity)
                        .animation(.easeInOut(duration: 0.28), value: phrase)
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

/// Draws a phrase where a soft physical wave ripples across the letters left-to-right,
/// followed by three trailing periods hopping in sequence (`doot-doot-doot`).
private struct WaveBouncingPhrase: View {
    let baseText: String
    let elapsed: TimeInterval
    @Environment(\.btTheme) private var theme

    var body: some View {
        let chars = Array(baseText)
        let totalUnits = Double(chars.count + 3)
        // One full wave travels across the phrase + 3 hopping dots every ~2.2s, with a tiny breather at the end.
        let cycle = elapsed.truncatingRemainder(dividingBy: 2.4)
        let wavePos = (cycle / 2.0) * (totalUnits + 4.0) - 2.0
        let baseColor = theme.accent.opacity(0.55)
        let peakColor = theme.isDark
            ? Color(red: 1.0, green: 0.78, blue: 0.52)
            : Color(red: 0.88, green: 0.42, blue: 0.14)

        HStack(spacing: 0) {
            ForEach(chars.indices, id: \.self) { i in
                let dist = abs(Double(i) - wavePos)
                let crest = max(0.0, 1.0 - dist / 2.6)
                let lift = -CGFloat(sin(crest * .pi * 0.5)) * 2.6
                Text(String(chars[i]))
                    .font(BTFont.mono(11.5, .medium))
                    .foregroundStyle(crest > 0.35 ? peakColor : baseColor)
                    .offset(y: lift)
            }
            ForEach(0..<3, id: \.self) { d in
                let idx = Double(chars.count + d)
                let dist = abs(idx - wavePos)
                let crest = max(0.0, 1.0 - dist / 1.45)
                let hop = -CGFloat(sin(crest * .pi * 0.5)) * 4.2
                Text(".")
                    .font(BTFont.mono(12.5, .semibold))
                    .foregroundStyle(crest > 0.2 ? peakColor : baseColor)
                    .offset(y: hop)
            }
        }
    }
}

/// Reusable warm terracotta-orange wave shimmer for `"Starting…"` / loading states so it is immediately clear
/// the model or cluster is actively working — without bulky color fills.
struct WarmWaveText: View {
    let text: String
    var font: Font = BTFont.mono(11.5, .medium)
    var tracking: CGFloat = 0
    @Environment(\.btTheme) private var theme
    @Environment(\.btFlatLayout) private var flatLayout

    var body: some View {
        if flatLayout {
            Text(text).font(font).tracking(tracking).foregroundStyle(theme.accent)
        } else {
            TimelineView(.animation(minimumInterval: 1.0 / 24.0)) { context in
                let t = context.date.timeIntervalSinceReferenceDate
                let waveProgress = (t.truncatingRemainder(dividingBy: 1.85)) / 1.85
                let center = -0.35 + waveProgress * 1.7
                let baseColor = theme.accent.opacity(0.45)
                let peakColor = theme.isDark
                    ? Color(red: 1.0, green: 0.72, blue: 0.44)
                    : Color(red: 0.90, green: 0.44, blue: 0.16)
                Text(text)
                    .font(font)
                    .tracking(tracking)
                    .foregroundStyle(baseColor)
                    .overlay {
                        GeometryReader { geo in
                            LinearGradient(
                                stops: [
                                    .init(color: .clear, location: max(0, center - 0.26)),
                                    .init(color: peakColor, location: min(1, max(0, center))),
                                    .init(color: .clear, location: min(1, center + 0.26)),
                                ],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                            .frame(width: geo.size.width, height: geo.size.height)
                        }
                        .mask(Text(text).font(font).tracking(tracking))
                    }
            }
        }
    }
}

/// Subtle breathing terracotta dot paired with `WarmWaveText` during startup/cluster initialization.
struct WarmPulsingDot: View {
    var size: CGFloat = 6
    @Environment(\.btTheme) private var theme
    @Environment(\.btFlatLayout) private var flatLayout

    var body: some View {
        if flatLayout {
            Circle().fill(theme.accent).frame(width: size, height: size)
        } else {
            TimelineView(.animation(minimumInterval: 1.0 / 20.0)) { context in
                let t = context.date.timeIntervalSinceReferenceDate
                let pulse = 0.42 + 0.58 * ((sin(t * 3.4) + 1.0) * 0.5)
                let scale = 0.88 + 0.20 * pulse
                Circle()
                    .fill(theme.accent.opacity(pulse))
                    .frame(width: size, height: size)
                    .scaleEffect(scale)
            }
        }
    }
}
