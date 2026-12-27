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
    var onSelectRow: ((String) -> Void)? = nil
    var onClose: (() -> Void)? = nil
    @ViewBuilder let content: () -> Content

    @State private var didEndTiming = false

    private var hasSavedRows: Bool {
        if let savedSnapshot { return !savedSnapshot.rows.isEmpty }
        return false
    }

    private var showSavedRows: Bool {
        hasSavedRows && (isLoading || hasFailed)
    }

    var body: some View {
        ZStack(alignment: .top) {
            // Keep the live view mounted at all times so its `.task` loader and observers never unmount (#7).
            content()
                .opacity(showSavedRows ? 0 : 1)
                .allowsHitTesting(!showSavedRows)
                .onAppear {
                    if !isLoading && !hasFailed { endTimingIfNeeded() }
                }
                .onChange(of: isLoading) { _, loading in
                    if !loading && !hasFailed { endTimingIfNeeded() }
                }

            VStack(spacing: 0) {
                if showSavedRows, let onClose {
                    ModuleHeader(module.rawValue.capitalized, onBack: onClose) { EmptyView() }
                        .headerPageInsets()
                }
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
                if showSavedRows, let savedSnapshot {
                    ScrollView {
                        VStack(alignment: .leading, spacing: Space.s2) {
                            ForEach(savedSnapshot.rows) { row in
                                Button {
                                    onSelectRow?(row.id)
                                } label: {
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
                                .buttonStyle(SoftPress())
                                .disabled(onSelectRow == nil)
                            }
                        }
                        .padding(.horizontal, Space.s4)
                        .padding(.vertical, Space.s3)
                    }
                    .background(Backdrop().ignoresSafeArea())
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

/// Overlay displaying a non-destructive Debug preview state (`empty`, `offline`, `failed`, `loading`)
/// with real page header insets so controls never collide with the status bar or Home pill row.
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
            .headerPageInsets()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Backdrop().ignoresSafeArea())
        case .empty:
            VStack(alignment: .leading, spacing: Space.s4) {
                ModuleHeader(launch.screen.capitalized, backTitle: "Home", onBack: onDismiss)
                EmptyCard("Nothing here yet", systemImage: "tray")
                Spacer(minLength: 0)
            }
            .headerPageInsets()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Backdrop().ignoresSafeArea())
        case .offline:
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                OfflineLine()
                    .padding(.horizontal, Space.s4)
                    .padding(.vertical, Space.s2)
                    .background(Theme.current.surface.color.opacity(0.95), in: Capsule())
                    .padding(.bottom, Metric.tabBar + Space.s4)
            }
            .allowsHitTesting(false)
        case .failed:
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                FailedRefreshCard(onRetry: onDismiss)
                    .padding(.horizontal, Space.s4)
                    .padding(.bottom, Metric.tabBar + Space.s4)
            }
        }
    }
}
#endif
