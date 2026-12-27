import SwiftUI
import TotalityCore

public extension FailedRefreshCard {
    init(hasSaved: Bool, _ title: String = "Couldn’t get anything new", refresher: Refresher) {
        self.init(hasSaved: hasSaved, title) {
            Task { await refresher.refresh(.pulled) }
        }
    }
}

public extension View {
    /// Pulling down anywhere inside refreshes, and the system spinner stays until every step is done.
    /// Automatic refreshes come from `AppRefresh`, so they need nothing here.
    func pullsToRefresh(with refresher: Refresher) -> some View {
        refreshable { await refresher.refresh(.pulled) }
    }
}

/// One small line, only when something went wrong after a pull or kept going wrong. Never "Updating",
/// and never a full-screen wait.
public struct RefreshStatusLine: View {
    private let refresher: Refresher

    public init(_ refresher: Refresher) {
        self.refresher = refresher
    }

    public var body: some View {
        if let problem = refresher.problem {
            if problem == Refresher.offlineLine {
                StateBanner("You're offline", detail: "Showing what was saved at your last update.")
                    .padding(.horizontal, Space.s4)
            } else {
                StateBanner(problem, systemImage: "exclamationmark.arrow.triangle.2.circlepath")
                    .padding(.horizontal, Space.s4)
            }
        }
    }
}
