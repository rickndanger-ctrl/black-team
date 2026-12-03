import SwiftUI
import AppKit

/// A tiny, flat, sharp geometric mark: no artwork, no fog, no glow. Just a crisp monochrome symbol.
struct BrandEmblem: View {
    var size: CGFloat = 64
    var cornerRadius: CGFloat = 12
    @Environment(\.btTheme) private var theme
    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(theme.surface2)
            .overlay(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).stroke(theme.line2, lineWidth: 1))
            .overlay(IconView(.terminal, size: size * 0.46, stroke: 1.5).foregroundStyle(theme.ink))
            .frame(width: size, height: size)
            .accessibilityLabel("Black Team")
    }
}

/// The wordmark: a flat monochrome mark, the name set in type, and the tagline underneath. No artwork,
/// no fog, no feathering — just clean, still type (Claude / Codex-plain).
struct BrandWordmark: View {
    var caption: String? = "LOCAL. PRIVATE. UNTRACKED."
    @Environment(\.btTheme) private var theme
    @Environment(\.btMetrics) private var metrics

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 9) {
                IconView(.terminal, size: 17, stroke: 1.6).foregroundStyle(theme.ink)
                Text("BLACK TEAM").font(BTFont.mono(metrics.compact ? 12 : 13, .semibold)).tracking(0.6).foregroundStyle(theme.ink)
            }
            if let caption {
                Text(caption)
                    .font(BTFont.mono(metrics.compact ? 6 : 7, .medium))
                    .tracking(metrics.compact ? 1.2 : 1.6)
                    .foregroundStyle(theme.faint)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
        }
        .padding(.horizontal, 4)
        .padding(.top, 14).padding(.bottom, 12)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Black Team. Local. Private. Untracked.")
    }
}
