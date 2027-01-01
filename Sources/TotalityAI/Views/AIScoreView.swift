#if DEBUG
import SwiftUI
import TotalityUI

/// A debug screen: scores both models on the same 100 questions on this iPhone, and switches between them.
/// It sends nothing and keeps only the two numbers.
struct AIScoreView: View {
    let store: LocalOpenModelStore
    let onDone: () -> Void
    @State private var scores = AIScores.saved()
    @State private var apple = AIEngineChoice.chosen() == .apple
    @State private var running: Task<Void, Never>?
    @State private var progress = ""
    @State private var problem: String?

    var body: some View {
        let theme = Theme.current
        VStack(spacing: Space.s3) {
            ModuleHeader("Model scores", backTitle: "Close", onBack: onDone) { EmptyView() }
                .headerPageInsets()
            PageScroll {
                VStack(alignment: .leading, spacing: Space.s3) {
                    Text("Our model: \(line(scores.ours))").font(Typeface.body).foregroundStyle(theme.textPrimary.color)
                    Text("Apple’s model: \(line(scores.apple))").font(Typeface.body).foregroundStyle(theme.textPrimary.color)
                    if let problem { Text(problem).font(Typeface.caption).foregroundStyle(theme.textSecondary.color) }
                    if running == nil {
                        HeaderPill("Score both", isProminent: true, expands: true) { run() }
                    } else {
                        Text(progress).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                        HeaderPill("Stop", expands: true) { running?.cancel() }
                    }
                    Toggle("Use Apple’s model", isOn: $apple)
                        .toggleStyle(GlassToggleStyle())
                        .disabled(!AppleModel.isReady && !apple)
                }
                .itemCard()
            }
        }
        .background(Backdrop().ignoresSafeArea())
        .presentationBackground { Backdrop() }
        .onChange(of: apple) { _, on in (on ? AIEngineChoice.apple : .ours).choose() }
        .onDisappear { running?.cancel() }
    }

    private func line(_ score: Int?) -> String {
        score.map { "\($0) of \(AIScoring.questions.count)" } ?? "not scored"
    }

    private func run() {
        problem = nil
        running = Task { @MainActor in
            defer { running = nil }
            do {
                if let file = await store.verifiedModel() {
                    let engine = LocalOpenModelEngine(modelStore: store)
                    scores.ours = try await AIScoring.score(plan: { try await engine.planOurs(file, $0, $1) },
                                                           progress: { progress = "Our model, question \($0)" })
                    scores.save()
                    await engine.unload()
                } else {
                    problem = "Our model isn’t on this iPhone."
                }
                if AppleModel.isReady {
                    scores.apple = try await AIScoring.score(plan: { try await AppleModel.generate(system: $0, user: $1) },
                                                            progress: { progress = "Apple’s model, question \($0)" })
                    scores.save()
                } else {
                    problem = "Apple’s model isn’t available on this iPhone."
                }
            } catch {}
        }
    }
}
#endif
