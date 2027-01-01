import SwiftUI
import TotalityCore
import TotalityUI

/// Adding your own writing asks how: as a doc the group edits together (picked first), or as a PDF to read.
struct GroupWritingChoice: View {
    enum Kind { case doc, pdf }

    @Bindable var model: GroupsModel
    let item: ReaderAttachment
    let source: any ReaderAttachmentSource
    let group: Group
    @Environment(\.dismiss) private var dismiss
    @State private var kind = Kind.doc
    @State private var writing: GroupDocText?
    @State private var problem: String?
    @State private var isAdding = false
    @State private var asking = false

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s3) {
                    if let problem { StateBanner(problem, systemImage: "exclamationmark.triangle") }
                    GlassGroup {
                        row(.doc, "Group doc", "\(group.name) can edit it together", "person.2", theme.plum)
                        RowLine()
                        row(.pdf, "PDF", "To read, and update from your Reader", "doc.text", theme.clay)
                    }
                    // Said before the tap.
                    if kind == .doc {
                        ForEach(writing?.leftOut ?? [], id: \.self) { StateBanner($0, systemImage: "exclamationmark.triangle") }
                    }
                    Text("Your own doc stays private in your Reader.")
                        .font(Typeface.callout)
                        .foregroundStyle(theme.textSecondary.color)
                    HeaderPill(isAdding ? "Adding" : "Add", isProminent: true, expands: true) { add() }
                        .disabled(isAdding || (kind == .doc && writing == nil))
                }
                .padding(Space.s4)
                .fitsSheet()
            }
            .background(Backdrop())
            .sheetHeader("Add \(item.ref.preview.title)", isCloseDisabled: isAdding, onClose: { dismiss() })
        }
        .interactiveDismissDisabled(isAdding)
        .asksAboutMarks(isPresented: $asking) { add(sharingMarks: $0) }
        .task {
            #if DEBUG
            if model.debugDocs { writing = GroupDocText(title: item.ref.preview.title, text: "Day one"); return }
            #endif
            do {
                writing = try await source.writing(item)
                problem = writing == nil ? "This doc couldn’t be read." : nil
            } catch {
                problem = "This doc couldn’t be read. Close and try again."
            }
        }
    }

    private func row(_ value: Kind, _ name: String, _ detail: String, _ symbol: String, _ tint: ColorToken) -> some View {
        let theme = Theme.current
        return Button { kind = value } label: {
            HStack(spacing: Space.s3) {
                Image(systemName: symbol)
                    .font(Typeface.headline)
                    .foregroundStyle(theme.accentOn.color)
                    .fixedIcon()
                    .frame(width: Metric.headerButton, height: Metric.headerButton)
                    .background(RoundedRectangle(cornerRadius: Radius.sm, style: .continuous).fill(tint.color))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Space.s1) {
                    Text(name).font(Typeface.headline)
                    Text(detail).font(Typeface.callout).foregroundStyle(theme.textSecondary.color)
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: Space.s2)
                Image(systemName: kind == value ? "checkmark.circle.fill" : "circle")
                    .font(Typeface.title)
                    .fixedIcon()
                    .accessibilityHidden(true)
            }
            .foregroundStyle(theme.textPrimary.color)
            .padding(.vertical, Space.s3)
            .contentShape(Rectangle())
        }
        .buttonStyle(SoftPress())
        .accessibilityAddTraits(kind == value ? .isSelected : [])
    }

    private func add(sharingMarks: Bool? = nil) {
        guard !isAdding else { return }
        guard kind == .doc else {
            model.startReaderUpload(item, source: source, in: group)
            dismiss()
            return
        }
        guard let writing else { return }
        (isAdding, problem, model.notice) = (true, nil, nil)
        Task {
            if sharingMarks == nil, await model.asksAboutMarks(writing) {
                (isAdding, asking) = (false, true)
                return
            }
            var going = writing
            going.sharesMarks = sharingMarks == true
            if await model.createDoc(going, in: group) != nil { dismiss() }
            else { problem = model.notice ?? "Couldn’t add it. Try again." }
            isAdding = false
        }
    }
}
