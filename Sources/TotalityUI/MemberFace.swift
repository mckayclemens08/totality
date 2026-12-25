import SwiftUI

/// Who someone is, for a module that only knows their username. The app lends it what Messages already has.
@MainActor
public protocol PeopleFaces: AnyObject {
    func photo(of username: String) -> Data?
    func shownName(of username: String) -> String
    /// Asks for someone not known yet. Several asked for together go in one request.
    func want(_ username: String)
}

public typealias PersonCard = @MainActor (_ username: String, _ onClose: @escaping () -> Void) -> AnyView

extension EnvironmentValues {
    @Entry public var peopleFaces: (any PeopleFaces)? = nil
    /// Someone's profile, as a sheet over whatever shows them.
    @Entry public var personCard: PersonCard? = nil
}

/// Someone's photo by their username, or their initials. A tap opens their profile, as it does in Messages and
/// Social.
public struct MemberFace: View {
    private let username: String
    private let diameter: CGFloat
    private let opens: Bool
    @Environment(\.peopleFaces) private var faces
    @Environment(\.personCard) private var card
    @State private var isShowing = false

    /// `opens` is off inside a row that's already a button of its own.
    public init(_ username: String, diameter: CGFloat = Metric.headerButton, opens: Bool = true) {
        self.username = username
        self.diameter = diameter
        self.opens = opens
    }

    public var body: some View {
        Group {
            if opens, let card {
                Button { isShowing = true } label: { face }
                    .buttonStyle(SoftPress())
                    .touchTarget()
                    .accessibilityLabel("\(faces?.shownName(of: username) ?? username), view profile")
                    .sheet(isPresented: $isShowing) { card(username) { isShowing = false } }
            } else {
                face
            }
        }
        .onAppear { faces?.want(username) }
        .onChange(of: username) { faces?.want(username) }
    }

    private var face: some View {
        PersonFace(photo: faces?.photo(of: username), name: faces?.shownName(of: username) ?? username, diameter: diameter)
    }
}
