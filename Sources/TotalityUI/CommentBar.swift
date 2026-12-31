import SwiftUI

/// The bar a comment is written in: a round button, the field, then the microphone while the field is empty
/// and Send once there are words. One bar for every place that takes a comment.
public struct CommentBar: View {
    /// The round button before the field.
    public struct Leading {
        let title: String
        let systemImage: String
        let action: () -> Void

        public init(_ title: String, systemImage: String, action: @escaping () -> Void) {
            self.title = title
            self.systemImage = systemImage
            self.action = action
        }
    }

    @Binding private var draft: String
    private let writing: FocusState<Bool>.Binding
    private let picksMentions: Bool
    private let leading: Leading?
    private let isEditing: Bool
    private let isBlocked: Bool
    @Binding private var failure: String?
    private let onSend: () -> Void
    #if os(iOS)
    @State private var dictation = CommentDictation()
    @Environment(\.scenePhase) private var scenePhase
    #endif

    public init(text: Binding<String>, writing: FocusState<Bool>.Binding, picksMentions: Bool = true,
                leading: Leading? = nil, isEditing: Bool = false, isBlocked: Bool = false,
                failure: Binding<String?>, onSend: @escaping () -> Void) {
        _draft = text
        self.writing = writing
        self.picksMentions = picksMentions
        self.leading = leading
        self.isEditing = isEditing
        self.isBlocked = isBlocked
        _failure = failure
        self.onSend = onSend
    }

    public var body: some View {
        VStack(spacing: Space.s2) {
            if failure?.contains("in Settings") == true { SystemSettingsPill() }
            row
        }
    }

    private var row: some View {
        HStack(alignment: .bottom, spacing: Space.s2) {
            if let leading {
                HeaderButton(leading.title, systemImage: leading.systemImage, action: leading.action)
            }
            MentionEditor(text: $draft, active: writing.wrappedValue && picksMentions) { value in
                TextField("", text: value, prompt: placeholder("Comment"), axis: .vertical)
                    .focused(writing).font(Typeface.callout).lineLimit(1...4).raisedField()
            }
            #if os(iOS)
            if DocumentCommentControls.showsMicrophone(draft: draft, editing: isEditing, listening: dictation.active) {
                HeaderButton(dictation.active ? "Stop dictation" : "Dictate comment", systemImage: dictation.active ? "stop.fill" : "mic") {
                    if dictation.active { dictation.stop() }
                    else {
                        writing.wrappedValue = false
                        failure = nil
                        dictation.start { draft = $0 } failed: { failure = $0 }
                    }
                }
                .disabled(isBlocked)
            } else { sendButton }
            #else
            sendButton
            #endif
        }
        #if os(iOS)
        .onDisappear { dictation.stop() }
        .onChange(of: scenePhase) { if scenePhase == .background { dictation.stop() } }
        .onChange(of: writing.wrappedValue) { if writing.wrappedValue { dictation.stop() } }
        #endif
    }

    private var sendButton: some View {
        HeaderButton(isEditing ? "Save" : "Post", systemImage: isEditing ? "checkmark" : "arrow.up", action: onSend)
            .disabled(isBlocked || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
}
