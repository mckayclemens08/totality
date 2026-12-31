import SwiftUI
import TotalityUI

/// The model chosen for this device, its download, and where inference runs.
public struct AIModelView: View {
    @Bindable private var model: AIModel
    #if DEBUG
    @State private var showingScores = false
    #endif
    private let onDone: () -> Void

    public init(model: AIModel, onDone: @escaping () -> Void) {
        self.model = model
        self.onDone = onDone
    }

    public var body: some View {
        let theme = Theme.current
        VStack(spacing: 0) {
            ModuleHeader("Model and privacy", backTitle: "Close", onBack: onDone)
            .headerPageInsets()
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    optionCard(
                        title: "On this iPhone",
                        subtitle: "\(model.preferredModel.name) · \(model.preferredModel.sizeLabel) download. Runs offline without Apple Intelligence.",
                        detail: "Everything stays on this device. Your Ask conversations and history stay on this iPhone and never sync.",
                        isSelected: true,
                        theme: theme
                    ) {
                        modelStatusControls(theme: theme)
                    }

                    #if DEBUG
                    HeaderPill("Model scores", expands: true) { showingScores = true }
                    #endif

                    optionCard(
                        title: "On your Mac · later",
                        subtitle: "Run a larger open model on your Mac over your own connection.",
                        detail: "Your Mac sees your question and what the AI reads. Not active yet.",
                        isSelected: false,
                        theme: theme
                    ) { EmptyView() }

                    optionCard(
                        title: "Hosted model, ask each time · later",
                        subtitle: "Optional cloud model, used only after you approve each context item by title.",
                        detail: "The provider sees only what you approve to send. Not active yet.",
                        isSelected: false,
                        theme: theme
                    ) { EmptyView() }
                }
                .padding(.horizontal, Space.s4)
                .padding(.bottom, Space.s4)
            }
            .topScrollFade()
        }
        .background(Backdrop().ignoresSafeArea())
        .presentationBackground { Backdrop() }
        .tint(theme.accent.color)
        #if DEBUG
        .sheet(isPresented: $showingScores) { AIScoreView(store: model.scoringStore) { showingScores = false } }
        #endif
    }

    private func optionCard<Footer: View>(
        title: String,
        subtitle: String,
        detail: String,
        isSelected: Bool,
        theme: Theme,
        @ViewBuilder footer: () -> Footer
    ) -> some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            HStack {
                Text(title)
                    .font(Typeface.headline)
                    .foregroundStyle(theme.textPrimary.color)
                Spacer(minLength: 0)
                Group {
                    if isSelected {
                        Image(systemName: "checkmark")
                            .font(Typeface.micro.weight(.heavy))
                            .foregroundStyle(theme.accentOn.color)
                            .fixedIcon()
                            .frame(width: Metric.choiceMark, height: Metric.choiceMark)
                            .background(Circle().fill(theme.accent.color))
                    } else {
                        Circle()
                            .strokeBorder(theme.textTertiary.color, lineWidth: Metric.selectionOutline)
                            .frame(width: Metric.choiceMark, height: Metric.choiceMark)
                    }
                }
                .accessibilityHidden(true)
            }
            Text(subtitle)
                .font(Typeface.body)
                .foregroundStyle(theme.textSecondary.color)
                .fixedSize(horizontal: false, vertical: true)
            Text(detail)
                .font(Typeface.caption)
                .foregroundStyle(isSelected ? theme.success.color : theme.textSecondary.color)
                .fixedSize(horizontal: false, vertical: true)
            footer()
        }
        .itemCard()
        .opacity(isSelected ? 1 : 0.78)
    }

    @ViewBuilder
    private func modelStatusControls(theme: Theme) -> some View {
        if let installed = model.installedModel {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Space.s3) {
                    readyLabel(installed, theme: theme)
                    Spacer(minLength: 0)
                    removeButton
                }
                VStack(alignment: .leading, spacing: Space.s2) {
                    readyLabel(installed, theme: theme)
                    removeButton
                }
            }
        }
        switch model.localModelStatus {
        case .ready:
            if let installed = model.installedModel, installed != model.preferredModel {
                Text("The new model follows requests far better and takes half the space. Your current one is removed once it's here.")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
                downloadButton("Download new model (\(model.preferredModel.sizeLabel))")
            } else if model.installedModel == nil {
                downloadButton("Download local model (\(model.preferredModel.sizeLabel))")
            }
        case .notDownloaded:
            downloadButton("Download local model (\(model.preferredModel.sizeLabel))")
        case .downloading(let progress):
            VStack(alignment: .leading, spacing: Space.s2) {
                ProgressView(value: progress)
                    .tint(theme.accent.color)
                HStack {
                    Text("Downloading \(model.preferredModel.name) · \(Int((progress * 100).rounded()))%")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                        .monospacedDigit()
                    Spacer(minLength: 0)
                    HeaderPill("Pause") { model.cancelModelDownload() }
                }
                Text("You can leave this screen. On iPhone the download can continue in the background.")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
            }
        case .failed(let message):
            Text(message)
                .font(Typeface.caption)
                .foregroundStyle(theme.danger.color)
                .fixedSize(horizontal: false, vertical: true)
            downloadButton("Try again")
        }
    }

    private func readyLabel(_ installed: LocalOpenModel, theme: Theme) -> some View {
        Label("\(installed.name) ready · \(installed.sizeLabel)", systemImage: "checkmark.circle.fill")
            .font(Typeface.caption.weight(.semibold))
            .foregroundStyle(theme.success.color)
    }

    private var removeButton: some View {
        let downloading = if case .downloading = model.localModelStatus { true } else { false }
        return HeaderPill("Remove") { Task { await model.removeLocalModel() } }
            .disabled(downloading)
    }

    private func downloadButton(_ title: String) -> some View {
        HeaderPill(title, systemImage: "arrow.down.circle.fill", isProminent: true, expands: true) {
            Task { await model.downloadLocalModel() }
        }
    }
}
