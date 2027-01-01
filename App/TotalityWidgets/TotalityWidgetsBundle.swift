import SwiftUI
import WidgetKit

@main
struct TotalityWidgetsBundle: WidgetBundle {
    var body: some Widget {
        CountsWidget()
        ListWidget()
        HikeLiveActivity()
        FocusLiveActivity()
        if #available(iOS 26, *) { ClockTimerLiveActivity() }
    }
}
