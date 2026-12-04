import SwiftUI
import TotalityCore
import TotalityUI

/// The Clock overview and its full alarm, city, timer and stopwatch screens.
public struct ClockHomeView: View {
    private let model: ClockModel
    private let onClose: (() -> Void)?
    @State private var tab: ClockModel.Tab?
    @State private var newTimer = false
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
                ProgressView()
                    .accessibilityLabel("Opening the Clock")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed:
                ClockEmpty(
                    title: "The Clock couldn't open",
                    detail: "Its records on this iPhone couldn't be read. Sign in, then open the Clock again.",
                    button: nil
                )
                .padding(Space.s4)
                Spacer()
            case .ready:
                Group {
                    switch tab {
                    case .world: WorldClockView(model: model)
                    case .alarms: AlarmsView(model: model)
                    case .timers: TimersView(model: model)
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
        .onChange(of: model.requestedTab) { takeRequest() }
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
        guard let requested = model.requestedTab else { return }
        tab = requested
        model.requestedTab = nil
    }

    private var header: some View {
        VStack(spacing: Space.s3) {
            ModuleHeader("Clock", backTitle: tab == nil ? "Home" : "Clock", onBack: backAction) {
                if tab != nil {
                    AskTotalityButton(context: AIAskContext(id: "clock.home", module: .clock, title: "Clock"))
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
        .padding(.bottom, Space.s2)
    }

    private var backAction: (() -> Void)? {
        if tab != nil { return { tab = nil } }
        return onClose
    }
}
