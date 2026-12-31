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
    /// Adds one waiting answer to the database and deletes the server copy.
    let importAnswer: (PublicFormAnswer) async -> PublicImport

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.freshDocLevel) private var freshLevel
    @State private var status: PublicFormStatus?
    @State private var loaded = false
    @State private var isBusy = false
    @State private var problem: String?
    @State private var confirmingOff = false
    @State private var confirmingDiscard = false
    @State private var copied = false
    /// Waiting answers that don't fit the form as it is now; kept until the publisher deletes them.
    @State private var unfit: [PublicFormAnswer] = []

    var questions: [PublicFormQuestion] { Self.questions(form, schema) }

    static func questions(_ form: DBForm, _ schema: DBSchema) -> [PublicFormQuestion] {
        form.shownFields(in: schema).prefix(40).map { field, property in
            PublicFormQuestion(id: property.id, name: property.name, kind: property.kind.rawValue,
                               required: field.required, options: property.kind == .select ? property.options : [])
        }
    }

    /// Fits the server's limits: titles 1–120 characters, group names 1–80.
    static func cleanTitle(_ title: String) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Form" : String(trimmed.prefix(120))
    }

    static func cleanGroup(_ name: String?) -> String { Publishing.cleanGroup(name) }

    private var title: String { Self.cleanTitle(form.title) }
    private var group: String { Self.cleanGroup(groupName) }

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
                    } else if problem == nil {
                        off
                    } else {
                        HeaderPill("Try again") { Task { await load() } }
                    }
                }
                .padding(Space.s4)
                .disabled(isBusy)
            }
            .background(Backdrop())
            .sheetHeader("Public link", close: "Done", onClose: { dismiss() })
            .confirmationDialog("Turn off the public link?", isPresented: $confirmingOff, titleVisibility: .visible) {
                Button("Turn off", role: .destructive) { Task { await turnOff() } }
            } message: {
                Text("The link will stop working. Answers not yet added to the database are deleted.")
            }
            .confirmationDialog("Delete answers that don’t fit?", isPresented: $confirmingDiscard, titleVisibility: .visible) {
                Button("Delete \(unfit.count)", role: .destructive) { Task { await discardUnfit() } }
            } message: {
                Text("They can’t be recovered.")
            }
        }
        .task { await load() }
    }

    @ViewBuilder private var off: some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            Text(title).font(Typeface.headline)
            ForEach(questions, id: \.id) { question in
                Text(question.required ? "\(question.name) *" : question.name).font(Typeface.callout)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .itemCard()
        if questions.isEmpty {
            consequence("Add a field to this form first.")
        } else if !form.accepting {
            consequence("This form is closed. Open it again to take answers.")
        } else {
            consequence("Public content is not encrypted. Anyone with the link can answer without an account. The form’s title and questions are public, and it shows your username. Answers are stored on Totality’s server without end-to-end encryption until your phone adds them to this database.")
            HeaderPill(isBusy ? "Turning on…" : "Turn on public link", isProminent: true, expands: true) { Task { await turnOn() } }
        }
    }

    @ViewBuilder private func on(_ status: PublicFormStatus) -> some View {
        let theme = Theme.current
        VStack(alignment: .leading, spacing: Space.s2) {
            Text("Public content is not encrypted.").font(Typeface.callout)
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
            if let waiting = status.waiting, waiting > unfit.count {
                HeaderPill(isBusy ? "Adding…" : "Add answers to the database", systemImage: "tray.and.arrow.down", expands: true) {
                    Task { await importWaiting() }
                }
            }
            if !unfit.isEmpty { unfitList }
            if form.accepting && !questions.isEmpty {
                HeaderPill(status.accepting ? "Pause" : "Resume", systemImage: status.accepting ? "pause" : "play", expands: true) {
                    Task { await setAccepting(!status.accepting) }
                }
            } else if status.accepting && !questions.isEmpty {
                HeaderPill("Pause", systemImage: "pause", expands: true) { Task { await setAccepting(false) } }
            }
            HeaderPill("Turn off public link", systemImage: "eye.slash", expands: true) { confirmingOff = true }
        } else {
            consequence("Another editor turned on this link. Only they can change it, and answers go to their phone first.")
        }
    }

    private var unfitList: some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            Text("\(unfit.count) answer\(unfit.count == 1 ? "" : "s") don’t fit the form now").font(Typeface.headline)
            ForEach(unfit, id: \.id) { answer in
                VStack(alignment: .leading, spacing: Space.s1) {
                    ForEach(questions.filter { answer.answers[$0.id] != nil }, id: \.id) { question in
                        Text("\(question.name): \(answer.answers[question.id] ?? "")").font(Typeface.callout)
                    }
                    ForEach(answer.answers.keys.filter { id in !questions.contains { $0.id == id } }
                        .sorted { $0.uuidString < $1.uuidString }, id: \.self) { id in
                        Text("Removed question (\(id.uuidString)): \(answer.answers[id] ?? "")").font(Typeface.callout)
                    }
                    Text(answer.sentAt.formatted(date: .abbreviated, time: .shortened))
                        .font(Typeface.caption)
                        .foregroundStyle(Theme.current.textSecondary.color)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .itemCard()
            }
            HeaderPill("Delete these answers", systemImage: "trash", expands: true) { confirmingDiscard = true }
        }
    }

    private func consequence(_ text: String) -> some View {
        Text(text)
            .font(Typeface.caption)
            .foregroundStyle(Theme.current.textSecondary.color)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func copy(_ url: URL) {
        copied = Clipboard.copy(url)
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
        loaded = false
        problem = nil
        do {
            status = try await service.form(form.id)
            // Decision A7 (X31): losing the last question pauses the public link ("This form is closed")
            // without sending an empty questions array that violates the 1–40 question constraint.
            if let current = status, current.mine {
                if questions.isEmpty {
                    if current.accepting { try await service.pauseForm(form.id) }
                } else {
                    try await service.updateForm(form.id, title: title, groupName: group, questions: questions,
                                                 accepting: current.shouldAccept(formOpen: form.accepting))
                }
                status = try await service.form(form.id)
            }
            if let status, status.mine, (status.waiting ?? 0) > 0 {
                let waiting = try await service.waitingAnswers(form.id)
                unfit = waiting.filter { form.publicRow($0, order: 0, schema: schema) == nil }
            }
        } catch {
            problem = Self.message(error)
        }
        loaded = true
    }

    /// Asked from the room just before a form opens to the public. Editors may open one (docs/publishing-spec.md).
    private func mayOpen() async -> Bool {
        guard let refusal = await RightsCheck.ask(freshLevel, atLeast: 50).refusal else { return true }
        problem = refusal
        return false
    }

    private func turnOn() async {
        guard await mayOpen() else { return }
        await run { try await Publishing.openForm(service, form: form.id, group: group, title: title, questions: questions) }
    }

    private func setAccepting(_ accepting: Bool) async {
        if accepting { guard await mayOpen() else { return } }
        await run { try await service.updateForm(form.id, title: title, groupName: group, questions: questions, accepting: accepting) }
    }

    private func turnOff() async {
        await run { try await service.closeForm(form.id) }
        unfit = []
    }

    private func importWaiting() async {
        var kept: [PublicFormAnswer] = []
        await run {
            for answer in try await service.waitingAnswers(form.id) {
                switch await importAnswer(answer) {
                case .added: continue
                case .unfit: kept.append(answer)
                case .failed: throw PublishingError.failed
                }
            }
        }
        unfit = kept
    }

    private func discardUnfit() async {
        let doomed = unfit
        await run {
            for answer in doomed { try await service.deleteAnswer(answer.id) }
        }
        unfit = []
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
