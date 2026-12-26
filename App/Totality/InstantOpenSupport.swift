import Foundation
import Network
import SwiftUI
import TotalityCore
import TotalityUI

/// Encrypted on-device snapshot payload for Home tile glances (Ruling A1).
struct HomeSnapshot: Codable, Sendable, Equatable {
    var linesByModule: [String: [String]]
    var savedAt: Date

    static let key = "home.glances"
}

/// Encrypted on-device summary snapshot for Stage 1 instant-open modules
/// (Reader, Messages, Tasks, Calendar) so they open immediately with saved rows
/// instead of a blank spinner, even offline.
struct ModuleSnapshotSummary: Codable, Sendable, Equatable {
    struct Row: Codable, Sendable, Equatable, Identifiable {
        let id: String
        let title: String
        let detail: String?
    }

    let module: String
    var rows: [Row]
    var savedAt: Date

    static func key(for module: ModuleID) -> String { "module.\(module.rawValue)" }
}

/// Lightweight connectivity monitor so Stage 1 screens show the shared `OfflineLine`
/// immediately when offline, over saved content (never a blocking wall).
@MainActor
@Observable
final class NetworkMonitor {
    static let shared = NetworkMonitor()

    private(set) var isOffline = false
    @ObservationIgnored private let monitor = NWPathMonitor()
    @ObservationIgnored private var started = false

    private init() {}

    func start() {
        guard !started else { return }
        started = true
        monitor.pathUpdateHandler = { [weak self] path in
            let offline = path.status != .satisfied
            Task { @MainActor [weak self] in
                self?.isOffline = offline
            }
        }
        monitor.start(queue: DispatchQueue(label: "app.totality.network-monitor", qos: .utility))
    }
}

/// Shared wrapper that wires Stage 1 instant-open behavior onto Home, Reader, Messages, Tasks, and Calendar:
/// - Ends the `AppTiming` (`OSSignposter`) interval as soon as usable content (saved or live) is visible.
/// - Shows the shared `OfflineLine` when offline over saved content.
/// - Shows the shared `FailedRefreshCard` when a refresh failed over saved content, with retry + `Haptics.play(.fail)`.
/// - Shows a read-only preview of saved encrypted rows if the live module is still loading.
struct InstantOpenContainer<Content: View>: View {
    let module: ModuleID
    let isLoading: Bool
    let hasFailed: Bool
    let isOffline: Bool
    let savedSnapshot: ModuleSnapshotSummary?
    let onRetry: () -> Void
    @ViewBuilder let content: () -> Content

    @State private var didEndTiming = false

    var body: some View {
        VStack(spacing: 0) {
            if isOffline {
                OfflineLine()
                    .padding(.horizontal, Space.s4)
                    .padding(.top, Space.s2)
            }
            if hasFailed {
                FailedRefreshCard(onRetry: onRetry)
                    .padding(.horizontal, Space.s4)
                    .padding(.top, Space.s2)
            }
            if isLoading, let savedSnapshot, !savedSnapshot.rows.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.s2) {
                        ForEach(savedSnapshot.rows) { row in
                            VStack(alignment: .leading, spacing: Space.hairline * 2) {
                                Text(row.title)
                                    .font(Typeface.body)
                                    .foregroundStyle(Theme.current.textPrimary.color)
                                if let detail = row.detail, !detail.isEmpty {
                                    Text(detail)
                                        .font(Typeface.caption)
                                        .foregroundStyle(Theme.current.textSecondary.color)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .itemCard()
                        }
                    }
                    .padding(.horizontal, Space.s4)
                    .padding(.vertical, Space.s3)
                }
                .onAppear { endTimingIfNeeded() }
            } else {
                content()
                    .onAppear {
                        if !isLoading { endTimingIfNeeded() }
                    }
                    .onChange(of: isLoading) { _, loading in
                        if !loading { endTimingIfNeeded() }
                    }
            }
        }
        .onChange(of: hasFailed) { _, failed in
            if failed { Haptics.play(.fail) }
        }
    }

    private func endTimingIfNeeded() {
        guard !didEndTiming else { return }
        didEndTiming = true
        AppTiming.shared.end(module: module)
    }
}

#if DEBUG
/// Debug-only launch option (`-show NAME -as STATE`) so any screen can be opened in
/// `empty`, `offline`, `failed`, `loading`, or `normal` state without touching account data.
/// Compiled out of Release builds.
struct DebugScreenLaunch: Equatable, Sendable {
    enum State: String, Sendable {
        case normal, empty, offline, failed, loading
    }

    let screen: String
    let state: State

    static func parse(arguments: [String] = CommandLine.arguments) -> DebugScreenLaunch? {
        guard let showIndex = arguments.firstIndex(of: "-show"),
              showIndex + 1 < arguments.count else { return nil }
        let name = arguments[showIndex + 1].lowercased()
        let rawState: String
        if let asIndex = arguments.firstIndex(of: "-as"), asIndex + 1 < arguments.count {
            rawState = arguments[asIndex + 1].lowercased()
        } else {
            rawState = "normal"
        }
        let state = State(rawValue: rawState) ?? .normal
        return DebugScreenLaunch(screen: name, state: state)
    }

    var module: ModuleID? {
        ModuleID(rawValue: screen)
    }
}

/// Overlay displaying a non-destructive Debug preview state (`empty`, `offline`, `failed`, `loading`).
struct DebugStateOverlay: View {
    let launch: DebugScreenLaunch
    let onDismiss: () -> Void

    var body: some View {
        switch launch.state {
        case .normal:
            EmptyView()
        case .loading:
            VStack(alignment: .leading, spacing: Space.s4) {
                ModuleHeader(launch.screen.capitalized, backTitle: "Home", onBack: onDismiss)
                SkeletonList(rows: 6)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Space.s4)
            .padding(.top, Space.s4)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Backdrop().ignoresSafeArea())
        case .empty:
            VStack(alignment: .leading, spacing: Space.s4) {
                ModuleHeader(launch.screen.capitalized, backTitle: "Home", onBack: onDismiss)
                EmptyCard("Nothing here yet", systemImage: "tray")
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Space.s4)
            .padding(.top, Space.s4)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Backdrop().ignoresSafeArea())
        case .offline:
            VStack(spacing: Space.s3) {
                OfflineLine()
                    .padding(.horizontal, Space.s4)
                    .padding(.vertical, Space.s2)
                    .background(Theme.current.surface.color.opacity(0.95), in: Capsule())
                    .padding(.top, Space.s8 + Space.s5)
                Spacer(minLength: 0)
            }
            .allowsHitTesting(false)
        case .failed:
            VStack(spacing: Space.s3) {
                FailedRefreshCard(onRetry: onDismiss)
                    .padding(.horizontal, Space.s4)
                    .padding(.top, Space.s8 + Space.s5)
                Spacer(minLength: 0)
            }
        }
    }
}
#endif
