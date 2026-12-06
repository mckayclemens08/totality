#if DEBUG
import SwiftUI

/// The canvas's reference board for comparing the shared states across modules in Xcode.
private struct StatesOverview: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s6) {
                ScreenTitle("Module states")
                ForEach(Self.examples) { example in
                    VStack(alignment: .leading, spacing: Space.s3) {
                        Text(example.module)
                            .font(Typeface.title)
                            .foregroundStyle(Theme.current.textPrimary.color)
                            .accessibilityAddTraits(.isHeader)
                        ViewThatFits(in: .horizontal) {
                            HStack(alignment: .top, spacing: Space.s4) {
                                states(example, minimumWidth: Space.s8 * 4)
                            }
                            VStack(alignment: .leading, spacing: Space.s4) {
                                states(example, minimumWidth: nil)
                            }
                        }
                    }
                }
            }
            .padding(Space.s4)
        }
        .background(Backdrop().ignoresSafeArea())
        .onAppear { BundledFonts.register() }
        .onChange(of: scheme, initial: true) { _, scheme in
            ThemeStore.shared.systemIsDark = scheme == .dark
        }
    }

    @ViewBuilder
    private func states(_ example: Example, minimumWidth: CGFloat?) -> some View {
        captioned("Loading", minimumWidth: minimumWidth) {
            LoadingCard(example.module, status: example.loading)
        }
        captioned("Empty", minimumWidth: minimumWidth) {
            EmptyCard(example.empty, systemImage: example.symbol, detail: example.detail)
        }
        captioned("Error or offline", minimumWidth: minimumWidth) {
            ProblemCard(example.problem, systemImage: "exclamationmark.triangle", detail: example.recovery)
        }
    }

    private func captioned<Content: View>(
        _ label: String, minimumWidth: CGFloat?, @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            Text(label.uppercased())
                .font(Typeface.tileLabel)
                .tracking(Typeface.tileLabelTracking)
                .foregroundStyle(Theme.current.textSecondary.color)
            content()
        }
        .frame(minWidth: minimumWidth)
    }

    private struct Example: Identifiable {
        let module: String
        let loading: String
        let empty: String
        let symbol: String
        let detail: String
        let problem: String
        let recovery: String

        var id: String { module }
    }

    private static let examples: [Example] = [
        .init(module: "Calendar", loading: "Loading your calendar", empty: "No events today", symbol: "calendar",
              detail: "New events and invites will show up here.", problem: "Calendar couldn't open",
              recovery: "Close Calendar and try again."),
        .init(module: "Tasks", loading: "Loading tasks", empty: "Nothing due today", symbol: "checkmark",
              detail: "You’re all caught up.", problem: "Tasks couldn't open", recovery: "Close Tasks and try again."),
        .init(module: "Mail", loading: "Fetching mail", empty: "Nothing in your Inbox", symbol: "envelope",
              detail: "New mail lands here.", problem: "You're offline", recovery: "Your stored mail still opens."),
        .init(module: "Messages", loading: "Getting your messages", empty: "No conversations yet", symbol: "bubble.left",
              detail: "Start a conversation with someone's Totality username.", problem: "Messages couldn't open",
              recovery: "Check your connection and try again."),
        .init(module: "Social", loading: "Loading posts", empty: "Nothing here yet", symbol: "person.badge.plus",
              detail: "Posts from people you follow will show up here.", problem: "You're offline",
              recovery: "Showing posts already on this phone."),
        .init(module: "Reader", loading: "Opening your library", empty: "Your library is empty", symbol: "book",
              detail: "Write a doc or import a file to get started.", problem: "The Reader didn't open",
              recovery: "Close the Reader and try again."),
        .init(module: "Music", loading: "Loading music", empty: "Your library is empty", symbol: "music.note.list",
              detail: "Add audio files or connect a music service.", problem: "Apple Music access is off",
              recovery: "Allow access in Settings to play your library."),
        .init(module: "Clock", loading: "Opening the Clock", empty: "No alarms set", symbol: "alarm",
              detail: "Add an alarm to choose when it should ring.", problem: "The Clock couldn't open",
              recovery: "Open the Clock again to retry."),
        .init(module: "Weather", loading: "Getting the forecast", empty: "Add a place to see its weather", symbol: "cloud.sun",
              detail: "Use your location or search for a city.", problem: "You're offline",
              recovery: "The forecast will update when you're back online."),
        .init(module: "Hiking", loading: "Finding nearby trails", empty: "No hikes yet", symbol: "figure.hiking",
              detail: "Record a hike or import a GPX file.", problem: "Trails couldn't load",
              recovery: "You can still open your saved trails and hikes."),
        .init(module: "Health", loading: "Reading Apple Health", empty: "Connect Apple Health", symbol: "heart",
              detail: "Steps, sleep and heart rate come from Apple Health.", problem: "Health can't open",
              recovery: "Your goals couldn't be read on this device."),
        .init(module: "Contacts", loading: "Loading contacts", empty: "No contacts yet", symbol: "person.crop.circle",
              detail: "Bring in people from your iPhone, or add someone yourself.", problem: "Contacts can't open",
              recovery: "Your contacts couldn't be read on this device."),
        .init(module: "Ask Totality", loading: "Starting the on-device model", empty: "Ask Totality can’t see anything yet",
              symbol: "sparkles", detail: "Choose which modules it may read.", problem: "The model isn't downloaded",
              recovery: "Download the model before asking a question."),
    ]
}

#Preview("Module states") {
    StatesOverview()
}
#endif
