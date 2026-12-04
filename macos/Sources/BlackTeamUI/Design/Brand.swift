import SwiftUI
import AppKit

/// Clean slash mark (`/`) echoing slash commands like `/redteam` → `/blackteam`.
struct BrandEmblem: View {
    var size: CGFloat = 64
    var cornerRadius: CGFloat = 14
    @Environment(\.btTheme) private var theme
    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(theme.surface2)
            .overlay(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).stroke(theme.line, lineWidth: 1))
            .overlay(Text("/").font(BTFont.mono(size * 0.46, .semibold)).foregroundStyle(theme.accent))
            .frame(width: size, height: size)
            .accessibilityLabel("/blackteam")
    }
}

/// Clean slash-command wordmark: `/blackteam` (no space, no terminal icon, no tagline clutter).
struct BrandWordmark: View {
    var caption: String? = nil
    @Environment(\.btTheme) private var theme
    @Environment(\.btMetrics) private var metrics

    var body: some View {
        HStack(spacing: 1) {
            Text("/").font(BTFont.mono(metrics.compact ? 15 : 16, .semibold)).foregroundStyle(theme.accent)
            Text("blackteam").font(BTFont.mono(metrics.compact ? 14 : 15, .semibold)).tracking(-0.3).foregroundStyle(theme.ink)
        }
        .padding(.horizontal, 4)
        .padding(.top, 12).padding(.bottom, 10)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("/blackteam")
    }
}
