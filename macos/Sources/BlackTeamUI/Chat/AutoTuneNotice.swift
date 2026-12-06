import SwiftUI
import BlackTeamKit

/// While Black Team tunes a model by itself (the first time it loads on this computer, Runtime/AutoTune.swift): what it is doing,
/// and a Skip that stops it. Skip is the same stop as the Optimize button's; Black Team remembers it and does not ask again until
/// the llama.cpp program or the model file changes.
struct AutoTuneNotice: View {
    @ObservedObject var model: AppModel
    @Environment(\.btTheme) private var theme
    @State private var skipping = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let state = model.backend.optimizeStatus()
            if state["running"]?.bool == true, state["auto"]?.bool == true {
                notice(name: state["name"]?.string ?? "your model", message: state["message"]?.string ?? "",
                       elapsed: Int(state["elapsedSeconds"]?.double ?? 0), budget: Int(state["budgetSeconds"]?.double ?? 180))
            }
        }
    }

    private func notice(name: String, message: String, elapsed: Int, budget: Int) -> some View {
        HStack(alignment: .center, spacing: 12) {
            WarmPulsingDot(size: 6)
            VStack(alignment: .leading, spacing: 4) {
                Text("Tuning \(name) for this computer\u{2026}").font(BTFont.mono(11.5, .medium)).foregroundStyle(theme.ink)
                Text("First load only: Black Team tries a few settings and keeps the fastest. The model restarts a few times; up to \(max(1, budget / 60)) minutes.")
                    .font(BTFont.body(12)).foregroundStyle(theme.muted).fixedSize(horizontal: false, vertical: true)
                if !message.isEmpty {
                    Text("\(message) (\(elapsed) s)").font(BTFont.mono(11)).foregroundStyle(theme.muted).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            Button(skipping ? "Skipping\u{2026}" : "Skip") {
                skipping = true
                model.backend.cancelOptimize()
            }
            .buttonStyle(.btSecondary)
            .disabled(skipping)
            .help("Stop tuning and keep the usual settings. Black Team will not ask again until llama.cpp or the model file changes.")
        }
        .padding(.horizontal, 17).padding(.vertical, 13)
        .background(RoundedRectangle(cornerRadius: Theme.radius).fill(theme.surface2))
        .overlay(RoundedRectangle(cornerRadius: Theme.radius).inset(by: 0.5).stroke(theme.accent.opacity(0.35), lineWidth: 1))
        .padding(.bottom, 16)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Tuning \(name) for this computer")
        .onDisappear { skipping = false }
    }
}
