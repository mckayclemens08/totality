import SwiftUI
import TotalityCore
import TotalityUI

/// The Clock overview and its full alarm, city, timer and stopwatch screens.
public struct ClockHomeView: View {
    private let model: ClockModel
    private let onClose: (() -> Void)?
    @State private var tab: ClockModel.Tab?
    @State private var row: ClockModel.RowRequest?
    @State private var newTimer = false
    @State private var newAlarm: ClockAlarm?
    @State private var openBedtime = false
    @Environment(\.scenePhase) private var scenePhase

    public init(model: ClockModel, onClose: (() -> Void)? = nil) {
        self.model = model
        self.onClose = onClose
    }

    public var body: some View {
        VStack(spacing: 0) {
            header
            switch model.phase {
            case .loading:
                LoadingCard("Clock", status: "Opening the Clock")
                    .statePage()
            case .failed:
                ProblemCard(
                    "The Clock couldn't open", systemImage: "exclamationmark.triangle",
                    detail: "Its records on this iPhone couldn't be read. Sign in, then open the Clock again."
                )
                .statePage()
            case .ready:
                Group {
                    switch tab {
                    case .world: WorldClockView(model: model, requestedRow: row?.tab == .world ? row : nil)
                    case .alarms: AlarmsView(model: model, requestedRow: row?.tab == .alarms ? row : nil, bedtime: $openBedtime)
                    case .timers: TimersView(model: model, requestedRow: row?.tab == .timers ? row : nil)
                    case .stopwatch: StopwatchView(model: model)
                    case nil: ClockOverview(model: model) { tab = $0 }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
        }
        .background(Backdrop())
        .task { if model.phase == .loading { await model.load() } }
        .task(id: model.focus.session.endsAt) {
            model.refreshFocus()
            guard let end = model.focus.session.endsAt else { return }
            do {
                try await Task.sleep(for: .seconds(max(0, end.timeIntervalSince(model.now))))
                model.refreshFocus()
            } catch {}
        }
        .onAppear(perform: takeRequest)
        .onHomeShortcut(.newTimer, ready: model.phase == .ready) {
            tab = .timers
            newTimer = true
        }
        .onHomeShortcut(.newAlarm, ready: model.phase == .ready) {
            tab = .alarms
            newAlarm = ClockAlarm(hour: 7, minute: 0)
        }
        .sheet(item: $newAlarm) { alarm in
            AlarmEditor(model: model, alarm: alarm, isNew: true) { newAlarm = nil }
        }
        .onChange(of: model.requestedTab) { takeRequest() }
        .onChange(of: model.requestedRow) { takeRequest() }
        .onChange(of: model.requestedSection) { takeRequest() }
        .onChange(of: model.phase) { takeRequest() }
        .onChange(of: tab) { if row?.tab != tab { row = nil } }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                model.refreshFocus()
                Task { await model.refreshAccess() }
            }
        }
        .sheet(isPresented: $newTimer) {
            LengthSheet(title: "New timer", action: "Start") { seconds, label in
                newTimer = false
                if let seconds {
                    tab = .timers
                    Task { await model.startTimer(seconds: seconds, label: label) }
                }
            }
        }
        .alert("Clock", isPresented: Binding(get: { model.notice != nil }, set: { if !$0 { model.notice = nil } })) {
            Button("OK", role: .cancel) { model.notice = nil }
        } message: {
            Text(model.notice ?? "")
        }
    }

    private func takeRequest() {
        if let requested = model.requestedTab {
            tab = requested
            row = nil
            model.requestedTab = nil
        }
        if model.phase == .ready, let section = model.takeRequestedSection() {
            if section == "bedtime" {
                tab = .alarms
                row = nil
                openBedtime = true
            } else if section == "focus" {
                tab = nil
                row = nil
            }
        }
        if model.phase == .ready, let requested = model.requestedRow {
            tab = requested.tab
            row = model.takeRequestedRow()
        }
    }

    private var header: some View {
        VStack(spacing: Space.s3) {
            ModuleHeader("Clock", backTitle: tab == nil ? "Home" : "Clock", onBack: backAction) {
                if tab != nil {
                    AskTotalityButton(context: AIAskContext(module: .clock))
                } else if model.phase == .ready {
                    HeaderButton("New timer", systemImage: "plus") { newTimer = true }
                }
            }
            if model.phase == .ready, let selected = tab {
                ClockTabs(selection: Binding(get: { tab ?? selected }, set: { tab = $0 }))
            }
        }
        .padding(.horizontal, Space.s4)
        .padding(.top, Space.s2)
        .padding(.bottom, tab == nil ? 0 : Space.s2)
    }

    private var backAction: (() -> Void)? {
        if tab != nil { return { tab = nil } }
        return onClose
    }
}
