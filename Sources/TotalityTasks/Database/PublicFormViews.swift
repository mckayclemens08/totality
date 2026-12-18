import SwiftUI
import TotalityCore
import TotalityUI

/// A form's public link (docs/publishing-spec.md; databases mockup screen 10). Anyone with the link can answer
/// without an account. The questions are public; answers wait unencrypted on the server, readable only by
/// the publisher, until their phone adds them to the encrypted database.
struct PublicFormSheet: View {
    let form: DBForm
    let schema: DBSchema
    let groupName: String
    let service: any PublishingService
    /// Adds one waiting answer to the database and deletes the server copy. True when done.
    let importAnswer: (PublicFormAnswer) async -> Bool

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var status: PublicFormStatus?
    @State private var loaded = false
    @State private var isBusy = false
    @State private var problem: String?
    @State private var confirmingOff = false
    @State private var copied = false

    var questions: [PublicFormQuestion] { Self.questions(form, schema) }

    static func questions(_ form: DBForm, _ schema: DBSchema) -> [PublicFormQuestion] {
        form.shownFields(in: schema).map { field, property in
            PublicFormQuestion(id: property.id, name: property.name, kind: property.kind.rawValue,
                               required: field.required, options: property.kind == .select ? property.options : [])
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    if let problem {
                        ProblemCard("Couldn’t change the public link", systemImage: "exclamationmark.triangle", detail: problem)
                    }
                    if !loaded {
                        ProgressView().frame(maxWidth: .infinity).padding(Space.s6)
                    } else if let status {
                        on(status)
                    } else {
                        off
                    }
                }
                .padding(Space.s4)
                .disabled(isBusy)
            }
            .background(Backdrop())
            .navigationTitle("Public link")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
            .confirmationDialog("Turn off the public link?", isPresented: $confirmingOff, titleVisibility: .visible) {
                Button("Turn off", role: .destructive) { Task { await turnOff() } }
            } message: {
                Text("The link will stop working. Answers not yet added to the database are deleted.")
            }
        }
        .task { await load() }
    }

    @ViewBuilder private var off: some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            Text(form.title).font(Typeface.headline)
            ForEach(questions, id: \.id) { question in
                Text(question.required ? "\(question.name) *" : question.name).font(Typeface.callout)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .itemCard()
        consequence("Anyone with the link can answer without an account. The form’s title and questions are public, and it shows your username. Answers are stored on Totality’s server without end-to-end encryption until your phone adds them to this database.")
        HeaderPill(isBusy ? "Turning on…" : "Turn on public link", isProminent: true, expands: true) { Task { await turnOn() } }
            .disabled(questions.isEmpty)
    }

    @ViewBuilder private func on(_ status: PublicFormStatus) -> some View {
        let theme = Theme.current
        VStack(alignment: .leading, spacing: Space.s2) {
            Label(status.accepting ? "Taking answers" : "Paused", systemImage: "globe").font(Typeface.headline)
            Text(status.url.absoluteString).font(Typeface.callout).textSelection(.enabled)
            if let waiting = status.waiting, waiting > 0 {
                Text("\(waiting) answer\(waiting == 1 ? "" : "s") waiting to be added")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .itemCard()
        HStack(spacing: Space.s2) {
            HeaderPill(copied ? "Copied" : "Copy link", systemImage: "doc.on.doc", expands: true) { copy(status.url) }
            HeaderPill("Open", systemImage: "safari", expands: true) { openURL(status.url) }
        }
        if status.mine {
            if let waiting = status.waiting, waiting > 0 {
                HeaderPill(isBusy ? "Adding…" : "Add answers to the database", systemImage: "tray.and.arrow.down", expands: true) {
                    Task { await importWaiting() }
                }
            }
            HeaderPill(status.accepting ? "Pause" : "Resume", systemImage: status.accepting ? "pause" : "play", expands: true) {
                Task { await setAccepting(!status.accepting) }
            }
            HeaderPill("Turn off public link", systemImage: "eye.slash", expands: true) { confirmingOff = true }
        } else {
            consequence("Another editor turned on this link. Only they can change it, and answers go to their phone first.")
        }
    }

    private func consequence(_ text: String) -> some View {
        Text(text)
            .font(Typeface.caption)
            .foregroundStyle(Theme.current.textSecondary.color)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func copy(_ url: URL) {
        #if os(iOS)
        UIPasteboard.general.url = url
        #endif
        copied = true
    }

    private func run(_ work: () async throws -> Void) async {
        isBusy = true
        defer { isBusy = false }
        do {
            try await work()
            status = try await service.form(form.id)
            problem = nil
        } catch {
            problem = Self.message(error)
        }
    }

    private func load() async {
        do { status = try await service.form(form.id) } catch { problem = Self.message(error) }
        loaded = true
        // Keep the public copy of the questions in step with the form.
        if let status, status.mine,
           (try? await service.updateForm(form.id, title: form.title, groupName: groupName, questions: questions,
                                          accepting: status.accepting && form.accepting)) == nil {
            problem = Self.message(PublishingError.failed)
        }
    }

    private func turnOn() async {
        await run { try await Publishing.openForm(service, form: form.id, group: groupName, title: form.title, questions: questions) }
    }

    private func setAccepting(_ accepting: Bool) async {
        await run { try await service.updateForm(form.id, title: form.title, groupName: groupName, questions: questions, accepting: accepting) }
    }

    private func turnOff() async {
        await run { try await service.closeForm(form.id) }
    }

    private func importWaiting() async {
        await run {
            for answer in try await service.waitingAnswers(form.id) {
                guard await importAnswer(answer) else { throw PublishingError.failed }
            }
        }
    }

    static func message(_ error: any Error) -> String {
        switch error as? PublishingError {
        case .offline: "You’re offline. Try again when you’re connected."
        case .notSignedIn: "Sign in again, then try again."
        case .alreadyPublished: "Someone already turned on a public link for this form."
        case .rejected: "This form can’t go public as it is, or you can no longer change it."
        default: "Something went wrong. Try again."
        }
    }
}
