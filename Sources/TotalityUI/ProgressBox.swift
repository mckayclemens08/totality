import SwiftUI
import TotalityCore

/// The small box above the bar for work that goes on after its page is left. Beside the music player
/// it's the ring alone.
public struct ProgressBox: View {
    private let jobs: ProgressJobs
    private let isCompact: Bool
    private let open: (ProgressJob) -> Void
    @State private var listing = false

    public init(jobs: ProgressJobs, isCompact: Bool, open: @escaping (ProgressJob) -> Void) {
        self.jobs = jobs
        self.isCompact = isCompact
        self.open = open
    }

    public var body: some View {
        Group {
            if let job = jobs.front {
                if isCompact {
                    Button { listing = true } label: {
                        JobRing(job: job)
                            .frame(width: Self.compactSide, height: Self.compactSide)
                            .neumorphic(.subtle, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(job.name), \(job.line)")
                    .accessibilityHint("Shows what’s in progress")
                } else {
                    box(job)
                }
            }
        }
        .motion(Motion.smooth, value: jobs.front?.id)
        .onChange(of: jobs.spoken) { _, spoken in
            if let spoken { AccessibilityNotification.Announcement(spoken.text).post() }
        }
        .sheet(isPresented: $listing) { ProgressList(jobs: jobs) { listing = false } }
        #if DEBUG
        .onAppear { if CommandLine.arguments.contains("progress-list") { listing = true } }
        #endif
    }

    static let compactSide: CGFloat = 60

    private func box(_ job: ProgressJob) -> some View {
        let theme = Theme.current
        let title: String
        let detail: String
        switch job.state {
        case .failed(let what, let got):
            title = what
            detail = got.isEmpty ? job.name : "\(job.name) · \(got)"
        case .waiting:
            title = "Waiting for signal"
            detail = [job.name, job.amount.words].compactMap { $0 }.joined(separator: " · ")
        default:
            title = job.name
            detail = job.line
        }
        return HStack(spacing: Space.s3) {
            Button { listing = true } label: {
                HStack(spacing: Space.s3) {
                    JobRing(job: job)
                    VStack(alignment: .leading, spacing: Space.s1) {
                        Text(title).font(Typeface.callout).foregroundStyle(theme.textPrimary.color)
                        Text(detail).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                    }
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, minHeight: Metric.headerButton, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityHint("Shows what’s in progress")
            action(job)
        }
        .padding(.horizontal, Space.s3)
        .padding(.vertical, Space.s2)
        .neumorphic(.subtle, in: RoundedRectangle(cornerRadius: Radius.md))
    }

    @ViewBuilder
    private func action(_ job: ProgressJob) -> some View {
        let controls = jobs.controls(of: job.id)
        switch job.state {
        case .failed where controls.retry != nil:
            HeaderPill("Try again") { jobs.retry(job.id) }
        case .finished where job.opens:
            HeaderPill("Open") {
                jobs.end(job.id)
                open(job)
            }
        default:
            ProgressPauseButton(jobs: jobs, job: job)
        }
    }
}

private struct JobRing: View {
    let job: ProgressJob

    var body: some View {
        let theme = Theme.current
        let color = if case .failed = job.state { theme.danger.color } else { theme.accent.color }
        let icon = switch job.state {
        case .failed: "exclamationmark.triangle"
        case .waiting: "wifi.slash"
        case .finished: "checkmark"
        default: job.icon
        }
        let filled: Double = switch job.state {
        case .failed, .finished: 1
        default: job.amount.fraction ?? 0
        }
        ZStack {
            Circle().stroke(theme.textTertiary.color.opacity(0.3), lineWidth: 3.5)
            Circle().trim(from: 0, to: filled)
                .stroke(color, style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Image(systemName: icon)
                .font(Typeface.callout)
                .foregroundStyle(color)
                .fixedIcon()
        }
        .frame(width: 40, height: 40)
        .accessibilityHidden(true)
    }
}

private struct ProgressPauseButton: View {
    let jobs: ProgressJobs
    let job: ProgressJob

    var body: some View {
        let controls = jobs.controls(of: job.id)
        if job.state == .paused, controls.resume != nil {
            button("play.fill", "Carry on") { jobs.resume(job.id) }
        } else if job.state == .running, controls.pause != nil {
            button("pause.fill", "Pause") { jobs.pause(job.id) }
        }
    }

    private func button(_ icon: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { ProgressGlyph(icon) }
            .buttonStyle(.plain)
            .accessibilityLabel(label)
    }
}

private struct ProgressGlyph: View {
    let icon: String
    init(_ icon: String) { self.icon = icon }

    var body: some View {
        Image(systemName: icon)
            .font(Typeface.callout)
            .foregroundStyle(Theme.current.textPrimary.color)
            .fixedIcon()
            .frame(width: Metric.headerButton, height: Metric.headerButton)
            .contentShape(Rectangle())
    }
}

/// Everything that's running, one line each.
struct ProgressList: View {
    let jobs: ProgressJobs
    let onClose: () -> Void

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s3) {
                    GlassGroup {
                        ForEach(jobs.shown) { job in
                            if job.id != jobs.shown.first?.id { RowLine() }
                            row(job)
                        }
                        if jobs.shown.isEmpty { Text("Nothing in progress").font(Typeface.body) }
                    }
                    if jobs.saysKeepOpen {
                        Text("Keep Totality open until these finish.")
                            .font(Typeface.caption)
                            .foregroundStyle(theme.textSecondary.color)
                            .frame(maxWidth: .infinity)
                    }
                }
                .padding(Space.s4)
            }
            .background(Backdrop())
            .sheetHeader("In progress", onClose: onClose)
        }
        .presentationDetents([.medium, .large])
    }

    private func row(_ job: ProgressJob) -> some View {
        let theme = Theme.current
        let controls = jobs.controls(of: job.id)
        let canRemove = if case .failed = job.state { true } else { controls.cancel != nil && !job.isOver }
        return VStack(alignment: .leading, spacing: Space.s2) {
            HStack(spacing: Space.s2) {
                JobRing(job: job)
                VStack(alignment: .leading, spacing: Space.s1) {
                    Text(job.name).font(Typeface.callout).foregroundStyle(theme.textPrimary.color)
                    Text(job.destination).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                ProgressPauseButton(jobs: jobs, job: job)
                if canRemove {
                    Button { jobs.cancel(job.id) } label: { ProgressGlyph("xmark") }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Cancel \(job.name)")
                }
            }
            if let fraction = job.amount.fraction {
                ProgressView(value: fraction)
                    .tint(theme.accent.color)
                    .accessibilityHidden(true)
            }
            if !job.line.isEmpty, job.state != .finished {
                Text(job.line).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
            }
            if case .failed = job.state, controls.retry != nil {
                HeaderPill("Try again") { jobs.retry(job.id) }
            }
        }
        .padding(.vertical, Space.s2)
    }
}
