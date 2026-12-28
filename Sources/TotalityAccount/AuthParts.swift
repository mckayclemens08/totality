import LocalAuthentication
import SwiftUI
import TotalityUI

/// A full screen of the way in: an optional back button, a large title, then what the screen is for.
struct AuthPage<Content: View>: View {
    let title: String
    let back: (() -> Void)?
    var isBackDisabled = false
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s4) {
                if let back {
                    HeaderButton("Back", systemImage: "chevron.left", action: back)
                        .disabled(isBackDisabled)
                }
                Text(title)
                    .font(Typeface.display)
                    .foregroundStyle(Theme.current.textPrimary.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                content
            }
            .padding(Space.s4)
            .frame(maxWidth: Metric.formWidth, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Backdrop().ignoresSafeArea())
        .tint(Theme.current.accent.color)
        #if os(iOS)
        .toolbar(.hidden, for: .navigationBar)
        #endif
        .edgeSwipeBack(isBackDisabled ? nil : back)
    }
}

struct UsernameField: View {
    @Binding var text: String
    var isBad = false

    var body: some View {
        TextField("Username", text: $text, prompt: placeholder("Username"))
            .font(Typeface.body)
            .foregroundStyle(Theme.current.textPrimary.color)
            .autocorrectionDisabled()
            .textContentType(.username)
            #if os(iOS)
            .textInputAutocapitalization(.never)
            #endif
            .raisedField()
            .problemEdge(isBad)
    }
}

/// A password, hidden unless Show is on. What's typed lives only in the screen that owns it.
struct PasswordField: View {
    let title: String
    @Binding var text: String
    /// A password being chosen, so iOS offers to make and save one.
    var isNew = false
    var isBad = false
    @State private var isShown = false
    @FocusState private var focus: Bool?

    var body: some View {
        HStack(spacing: Space.s2) {
            Group {
                if isShown {
                    TextField(title, text: $text, prompt: placeholder(title))
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.asciiCapable)
                        #endif
                        .focused($focus, equals: true)
                } else {
                    SecureField(title, text: $text, prompt: placeholder(title))
                        .focused($focus, equals: false)
                }
            }
            #if os(iOS)
            .textContentType(isNew ? .newPassword : .password)
            #else
            .textContentType(.password)
            #endif
            .font(Typeface.body)
            .foregroundStyle(Theme.current.textPrimary.color)
            Button {
                let wasTyping = focus != nil
                isShown.toggle()
                if wasTyping { focus = isShown }
            } label: {
                Image(systemName: isShown ? "eye.slash" : "eye")
                    .font(Typeface.callout)
                    .foregroundStyle(Theme.current.textSecondary.color)
                    .touchTarget()
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isShown ? "Hide password" : "Show password")
        }
        .raisedField()
        .problemEdge(isBad)
        .hiddenFromPictures(when: isShown)
        .onChange(of: text) { if text.isEmpty { isShown = false } }
    }
}

extension View {
    /// The box a problem is about.
    func problemEdge(_ isBad: Bool) -> some View {
        overlay {
            if isBad {
                RoundedRectangle(cornerRadius: Radius.field, style: .continuous)
                    .stroke(Theme.current.danger.color, lineWidth: Space.hairline)
            }
        }
    }
}

struct SmallText: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(Typeface.caption)
            .foregroundStyle(Theme.current.textSecondary.color)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct ProblemText: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(Typeface.caption)
            .foregroundStyle(Theme.current.danger.color)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// An icon, a line and a smaller line under it, on a raised card, with anything else below.
struct StepCard<Actions: View>: View {
    let title: String
    let detail: String?
    let systemImage: String
    let tint: Color?
    let actions: Actions

    init(_ title: String, detail: String? = nil, systemImage: String, tint: Color? = nil, @ViewBuilder actions: () -> Actions) {
        self.title = title
        self.detail = detail
        self.systemImage = systemImage
        self.tint = tint
        self.actions = actions()
    }

    var body: some View {
        let theme = Theme.current
        VStack(alignment: .leading, spacing: Space.s3) {
            HStack(spacing: Space.s3) {
                Image(systemName: systemImage)
                    .font(Typeface.callout)
                    .foregroundStyle(tint ?? theme.textPrimary.color)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Space.s1) {
                    Text(title)
                        .font(Typeface.callout)
                        .foregroundStyle(theme.textPrimary.color)
                    if let detail {
                        Text(detail)
                            .font(Typeface.caption)
                            .foregroundStyle(theme.textSecondary.color)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .accessibilityElement(children: .combine)
            if Actions.self != EmptyView.self { actions }
        }
        .itemCard()
    }
}

extension StepCard where Actions == EmptyView {
    init(_ title: String, detail: String? = nil, systemImage: String, tint: Color? = nil) {
        self.init(title, detail: detail, systemImage: systemImage, tint: tint) { EmptyView() }
    }
}

/// Face ID, Touch ID or the passcode, before a recovery key kept here is shown or used.
enum OwnerCheck {
    enum Answer: Equatable {
        case passed, refused
        /// With no passcode there's nothing to ask with, and anyone could be holding it.
        case noPasscode

        var problem: String? { self == .noPasscode ? "Set a passcode for this device in Settings first." : nil }
    }

    @MainActor static func ask(_ reason: String) async -> Answer {
        let context = LAContext()
        var problem: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &problem) else {
            return problem?.code == LAError.passcodeNotSet.rawValue ? .noPasscode : .refused
        }
        return (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) == true ? .passed : .refused
    }
}
