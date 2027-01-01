import SwiftUI
import TotalityCore
import TotalityUI

/// The Clock: one page of alarms, timers, focus, cities, bedtime and the stopwatch, with its editors.
public struct ClockHomeView: View {
    private let model: ClockModel
    private let onClose: (() -> Void)?
    @State private var sheet: ClockSheet?
    @State private var row: ClockModel.RowRequest?
    @State private var section: ClockModel.Tab?
    @State private var showsStopwatch = false
    @Environment(\.scenePhase) private var scenePhase

    public init(model: ClockModel, onClose: (() -> Void)? = nil) {
        self.model = model
        self.onClose = onClose
    }

    public var body: some View {
        VStack(spacing: 0) {
            if showsStopwatch, model.phase == .ready {
                StopwatchView(model: model) { showsStopwatch = false }
            } else {
                header
                page.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
        }
        .background(Backdrop())
        .edgeSwipeBack(showsStopwatch ? { showsStopwatch = false } : onClose, closesModule: !showsStopwatch)
        .task { if model.phase == .loading { await model.load() } }
        .task(id: model.focus.session.endsAt) {
            model.refreshFocus()
            guard let end = model.focus.session.endsAt else { return }
            do {
                try await Task.sleep(for: .seconds(max(0, end.timeIntervalSince(model.now))))
                model.refreshFocus()
            } catch {}
        }
        // Five seconds to take a delete back.
        .task(id: model.deletedAlarm?.id) {
            guard model.deletedAlarm != nil, !model.isSample else { return }
            do {
                try await Task.sleep(for: .seconds(5))
                model.forgetDeleted()
            } catch {}
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let alarm = model.deletedAlarm {
                UndoBar(alarm.label.isEmpty ? "Deleted alarm" : "Deleted \u{201C}\(alarm.label)\u{201D}") {
                    Task { await model.undoDelete() }
                }
                .padding(Space.s4)
            }
        }
        .onAppear(perform: takeRequest)
        .onHomeShortcut(.newTimer, ready: model.phase == .ready) {
            showsStopwatch = false
            sheet = .timer(nil)
        }
        .onHomeShortcut(.newAlarm, ready: model.phase == .ready) {
            showsStopwatch = false
            sheet = .newAlarm
        }
        .sheet(item: $sheet, content: content)
        .onChange(of: model.requestedTab) { takeRequest() }
        .onChange(of: model.requestedRow) { takeRequest() }
        .onChange(of: model.requestedSection) { takeRequest() }
        .onChange(of: model.phase) { takeRequest() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                model.refreshFocus()
                Task {
                    await model.holdToClockChanges()
                    await model.refreshAccess()
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemClockDidChange).receive(on: DispatchQueue.main)) { _ in
            Task { await model.holdToClockChanges() }
        }
        .onReceive(NotificationCenter.default.publisher(for: FocusControls.changed).receive(on: DispatchQueue.main)) { _ in
            model.refreshFocus()
        }
        .alert("Clock", isPresented: Binding(get: { model.notice != nil }, set: { if !$0 { model.notice = nil } })) {
            Button("OK", role: .cancel) { model.notice = nil }
        } message: {
            Text(model.notice ?? "")
        }
    }

    private var header: some View {
        HStack(spacing: Space.s2) {
            ScreenTitle("Clock")
            if model.phase == .ready {
                HeaderMenu("Add", systemImage: "plus") {
                    Button("Alarm", systemImage: "alarm") { sheet = .newAlarm }
                    Button("Timer", systemImage: "timer") { sheet = .timer(nil) }
                    Button("City", systemImage: "globe") { sheet = .city }
                }
            }
        }
        .padding(.horizontal, Space.s4)
        .padding(.top, Space.s2)
    }

    @ViewBuilder private var page: some View {
        switch model.phase {
        case .loading:
            // The saved page is a moment away, so nothing spins in its place.
            Color.clear.accessibilityLabel("Opening the Clock")
        case .failed:
            ProblemCard(
                "The Clock couldn't open", systemImage: "exclamationmark.triangle",
                detail: "Its records on this iPhone couldn't be read. Sign in, then open the Clock again."
            ) {
                HeaderPill("Try again", systemImage: "arrow.clockwise") { Task { await model.load() } }
            }
            .statePage()
        case .ready:
            ClockOverview(model: model, requestedRow: row, section: section, open: { sheet = $0 }) {
                showsStopwatch = true
            }
        }
    }

    @ViewBuilder private func content(_ sheet: ClockSheet) -> some View {
        switch sheet {
        case .newAlarm:
            AlarmEditor(model: model, alarm: ClockAlarm(hour: 7, minute: 0), isNew: true) { self.sheet = nil }
        case .alarm(let alarm, let original):
            AlarmEditor(model: model, alarm: alarm, isNew: false, changedFrom: original) { self.sheet = nil }
        case .timer(let preset):
            TimerSheet(model: model, preset: preset) { self.sheet = nil }
        case .newPreset:
            TimerSheet(model: model, preset: nil, keeps: true) { self.sheet = nil }
        case .bedtime:
            BedtimeSheet(model: model, sleep: model.device.sleep) { self.sheet = nil }
        case .city:
            CityPicker { choice in
                self.sheet = nil
                if let choice { Task { await model.addCity(choice) } }
            }
        }
    }

    private func takeRequest() {
        if let requested = model.requestedTab {
            showsStopwatch = requested == .stopwatch
            section = requested
            row = nil
            model.requestedTab = nil
        }
        guard model.phase == .ready else { return }
        if let requested = model.takeRequestedSection() {
            showsStopwatch = false
            row = nil
            section = nil
            if requested == "bedtime" { sheet = .bedtime }
        }
        if model.requestedRow != nil {
            showsStopwatch = false
            row = model.takeRequestedRow()
        }
        #if DEBUG
        takeDebugRoute()
        #endif
    }

    #if DEBUG
    private func takeDebugRoute() {
        guard let route = model.debugRoute else { return }
        model.debugRoute = nil
        let first = model.device.alarms.first { !$0.label.isEmpty }
        switch route {
        case "alarm": if let first { sheet = .alarm(first, changedFrom: nil) }
        case "unsaved":
            if let first {
                var original = first
                original.hour = 7
                original.minute = 0
                sheet = .alarm(first, changedFrom: original)
            }
        case "preset": sheet = .timer(model.items.shownPresets.first)
        case "bed": sheet = .bedtime
        case "stopwatch": showsStopwatch = true
        default: break
        }
    }
    #endif
}

/// What the Clock's front page can open.
enum ClockSheet: Identifiable {
    case newAlarm
    /// `changedFrom` is what was saved, when the alarm arrives already changed (the sample screen).
    case alarm(ClockAlarm, changedFrom: ClockAlarm?)
    case timer(TimerPreset?)
    case newPreset
    case bedtime
    case city

    var id: String {
        switch self {
        case .newAlarm: "new-alarm"
        case .alarm(let alarm, _): "alarm-\(alarm.id)"
        case .timer(let preset): "timer-\(preset?.id.uuidString ?? "new")"
        case .newPreset: "preset"
        case .bedtime: "bedtime"
        case .city: "city"
        }
    }
}
