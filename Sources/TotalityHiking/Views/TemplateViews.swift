import SwiftUI
import TotalityCore
import TotalityUI

/// Reusable trips (app-wide mockup, screens 21–22): pick one to review, or make and edit them.
struct TemplatesView: View {
    @Bindable var model: HikingModel
    let onClose: () -> Void
    @State private var editing: TripTemplate?
    @State private var reviewing: TripTemplate?
    /// Edit details waits for the review sheet to go before the editor opens.
    @State private var editAfterReview: TripTemplate?
    @State private var pendingDelete: TripTemplate?

    var body: some View {
        VStack(spacing: 0) { content }
        .sheetHeader("Templates", onClose: onClose) {
            if model.templatesState == .ready, !model.templates.isEmpty {
                HeaderButton("New trip template", systemImage: "plus") { editing = TripTemplate() }
            }
        }
        .background(Backdrop())
        .task {
            await model.loadTemplates()
            openRequested()
        }
        .onChange(of: model.requestedTemplate) { openRequested() }
        .sheet(item: $editing) { template in
            TripTemplateEditor(model: model, template: template) { editing = nil }
        }
        .sheet(item: $reviewing, onDismiss: {
            if let next = editAfterReview {
                editAfterReview = nil
                editing = next
            }
        }) { template in
            ReviewTripView(model: model, template: template) { reviewing = nil } onEdit: {
                editAfterReview = template
                reviewing = nil
            }
        }
        .confirmationDialog(
            pendingDelete.map { "Delete “\($0.displayName)”?" } ?? "Delete this template?",
            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
            titleVisibility: .visible,
            presenting: pendingDelete
        ) { template in
            Button("Delete template", role: .destructive) { Task { await model.deleteTemplate(template) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Trips already made from it stay in the Calendar and Tasks.")
        }
    }

    private func openRequested() {
        guard model.templatesState == .ready, let id = model.requestedTemplate else { return }
        model.requestedTemplate = nil
        if let template = model.templates.first(where: { $0.id == id }) {
            reviewing = template
        } else {
            model.notice = "This template is no longer here."
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.templatesState {
        case .loading:
            LoadingCard("Templates", status: "Opening templates…")
                .statePage()
        case .failed:
            EmptyCard("Couldn’t open templates", systemImage: "exclamationmark.triangle") {
                HeaderPill("Try again") { Task { await model.loadTemplates() } }
            }
            .statePage()
        case .ready where model.templates.isEmpty && model.unreadableTemplates == 0:
            EmptyCard("No templates yet", systemImage: "square.on.square") {
                HeaderPill("New trip template", systemImage: "plus", isProminent: true) { editing = TripTemplate() }
            }
            .statePage()
        case .ready:
            ScrollView {
                VStack(spacing: Space.s3) {
                    if model.unreadableTemplates > 0 {
                        StateBanner(model.unreadableTemplates == 1 ? "1 template couldn’t be opened" : "\(model.unreadableTemplates) templates couldn’t be opened",
                                    systemImage: "lock.trianglebadge.exclamationmark")
                    }
                    ForEach(model.templates) { template in
                        row(template)
                    }
                }
                .padding(Space.s4)
            }
        }
    }

    private func row(_ template: TripTemplate) -> some View {
        let theme = Theme.current
        return HStack(spacing: Space.s3) {
            Button { reviewing = template } label: {
                VStack(alignment: .leading, spacing: Space.s1) {
                    Text(template.displayName)
                        .font(Typeface.headline)
                        .foregroundStyle(theme.textPrimary.color)
                    Text(Self.summary(template, units: model.units))
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(SoftPress())
            HeaderMenu("More", systemImage: "ellipsis") {
                Button("Edit", systemImage: "pencil") { editing = template }
                Button("Delete", systemImage: "trash", role: .destructive) { pendingDelete = template }
            }
        }
        .itemCard()
    }

    static func summary(_ template: TripTemplate, units: HikeUnits) -> String {
        var parts: [String] = []
        if let name = template.trailName { parts.append(name) }
        if let metres = template.trailMetres { parts.append(units.distance(metres)) }
        parts.append(startText(template))
        let count = template.packing.count
        if count > 0 { parts.append(count == 1 ? "1 item to pack" : "\(count) items to pack") }
        return parts.joined(separator: " · ")
    }

    static func startText(_ template: TripTemplate) -> String {
        var parts = DateComponents()
        parts.hour = template.startHour
        parts.minute = template.startMinute
        let date = Calendar.current.date(from: parts) ?? Date()
        return date.formatted(date: .omitted, time: .shortened)
    }
}

/// Make or edit a trip template.
struct TripTemplateEditor: View {
    @Bindable var model: HikingModel
    @State var template: TripTemplate
    /// Packing items with their own IDs, so removing one never leaves a field bound to a stale place.
    @State private var items: [PackingRow]
    let onDone: () -> Void
    @State private var choosingRoute = false
    @State private var saving = false
    @FocusState private var focusedItem: UUID?

    struct PackingRow: Identifiable, Hashable {
        let id = UUID()
        var text: String
    }

    init(model: HikingModel, template: TripTemplate, onDone: @escaping () -> Void) {
        self.model = model
        _template = State(initialValue: template)
        _items = State(initialValue: template.packing.map { PackingRow(text: $0) })
        self.onDone = onDone
    }

    private var edited: TripTemplate {
        var copy = template
        copy.packing = items.map(\.text)
        return copy
    }

    private var isNew: Bool { !model.templates.contains { $0.id == template.id } }

    private var startTime: Binding<Date> {
        Binding(
            get: { Calendar.current.date(bySettingHour: template.startHour, minute: template.startMinute, second: 0, of: Date()) ?? Date() },
            set: {
                let parts = Calendar.current.dateComponents([.hour, .minute], from: $0)
                template.startHour = parts.hour ?? 8
                template.startMinute = parts.minute ?? 0
            }
        )
    }

    var body: some View {
        let theme = Theme.current
        VStack(spacing: Space.s3) {
            ModuleHeader(isNew ? "New trip template" : "Edit trip template", backTitle: "Cancel", onBack: onDone) {
                HeaderPill("Save", isProminent: true) {
                    saving = true
                    Task {
                        if await model.saveTemplate(edited) { onDone() }
                        saving = false
                    }
                }
                .disabled(saving || template.cleaned.name.isEmpty && template.trailName == nil)
            }
            .padding(.horizontal, Space.s4)
            .padding(.bottom, Space.s1)
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    VStack(alignment: .leading, spacing: Space.s2) {
                        label("Name")
                        TextField("", text: $template.name, prompt: placeholder("Saturday in the foothills"))
                            .font(Typeface.body)
                            .raisedField()
                    }
                    VStack(alignment: .leading, spacing: Space.s2) {
                        label("Route")
                        HStack(spacing: Space.s3) {
                            VStack(alignment: .leading, spacing: Space.s1) {
                                Text(template.trailName ?? "No route")
                                    .font(Typeface.headline)
                                    .foregroundStyle(theme.textPrimary.color)
                                if let metres = template.trailMetres {
                                    Text(model.units.distance(metres))
                                        .font(Typeface.caption)
                                        .foregroundStyle(theme.textSecondary.color)
                                }
                            }
                            Spacer(minLength: Space.s2)
                            HeaderPill(template.trailName == nil ? "Choose route" : "Change route") { choosingRoute = true }
                        }
                        .itemCard()
                    }
                    VStack(alignment: .leading, spacing: Space.s2) {
                        label("Start time")
                        DateTimeField("Start time", selection: startTime, displayedComponents: [.hourAndMinute])
                        Stepper(value: $template.hours, in: TripTemplate.hoursRange, step: 0.5) {
                            Text("Takes about \(Self.hoursText(template.hours))")
                        }
                    }
                    .font(Typeface.body)
                    .foregroundStyle(theme.textPrimary.color)
                    .itemCard()
                    VStack(alignment: .leading, spacing: Space.s2) {
                        label("Packing list")
                        ForEach($items) { $row in
                            HStack(spacing: Space.s2) {
                                TextField("", text: $row.text, prompt: placeholder("Item"))
                                    .font(Typeface.body)
                                    .focused($focusedItem, equals: row.id)
                                    .raisedField()
                                HeaderPill("Remove", systemImage: "minus.circle", iconOnly: true) {
                                    let id = row.id
                                    items.removeAll { $0.id == id }
                                }
                            }
                        }
                        if items.count < TripTemplate.packingLimit {
                            HeaderPill("Packing item", systemImage: "plus") {
                                let row = PackingRow(text: "")
                                items.append(row)
                                focusedItem = row.id
                            }
                        }
                    }
                }
                .padding(.horizontal, Space.s4)
                .padding(.bottom, Space.s6)
            }
            .topScrollFade()
        }
        .padding(.top, Space.s2)
        .background(Backdrop())
        .sheet(isPresented: $choosingRoute) {
            RoutePicker(model: model, chosen: template.trailID) { trail in
                template.trailID = trail?.id
                template.trailName = trail?.name
                template.trailMetres = trail?.metres
                choosingRoute = false
            }
        }
        .fullSheet()
    }

    private func label(_ text: String) -> some View {
        SectionLabel(text)
    }

    static func hoursText(_ hours: Double) -> String {
        if hours >= 24 { return "a day" }
        let whole = Int(hours)
        let half = hours - Double(whole) >= 0.5
        if whole == 0 { return "30 minutes" }
        let unit = whole == 1 && !half ? "hour" : "hours"
        return half ? "\(whole)½ \(unit)" : "\(whole) \(unit)"
    }
}

/// Saved trails to build a trip on.
private struct RoutePicker: View {
    let model: HikingModel
    let chosen: String?
    let onPick: (Trail?) -> Void

    var body: some View {
        let theme = Theme.current
        VStack(spacing: 0) {
            ModuleHeader("Route", backTitle: "Cancel", onBack: { onPick(model.saved.first { $0.id == chosen }) })
                .padding(.horizontal, Space.s4)
            if model.saved.isEmpty {
                EmptyCard("No saved trails", systemImage: "map") {
                    HeaderPill("No route") { onPick(nil) }
                }
                .statePage()
            } else {
                ScrollView {
                    VStack(spacing: Space.s2) {
                        ForEach(model.saved) { trail in
                            Button { onPick(trail) } label: {
                                HStack(spacing: Space.s2) {
                                    VStack(alignment: .leading, spacing: Space.s1) {
                                        Text(trail.name).font(Typeface.headline).foregroundStyle(theme.textPrimary.color)
                                        Text(model.units.distance(trail.metres)).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                                    }
                                    Spacer()
                                    if trail.id == chosen { Image(systemName: "checkmark").foregroundStyle(theme.accent.color) }
                                }
                                .itemCard()
                            }
                            .buttonStyle(SoftPress())
                        }
                        HeaderPill("No route") { onPick(nil) }
                    }
                    .padding(Space.s4)
                }
                .topScrollFade()
            }
        }
        .padding(.top, Space.s2)
        .background(Backdrop())
        .fullSheet()
    }
}

/// What a trip will make, before anything is made; then what was made, with Retry for what wasn't.
/// "Plan again" on a past hike: the copy is reviewed here, and nothing is kept before the last button.
struct PlanAgainSheet: View {
    @Bindable var model: HikingModel
    @State var template: TripTemplate
    let onDone: () -> Void
    @State private var editing = false

    var body: some View {
        if editing {
            TripTemplateEditor(model: model, template: template) {
                template = model.templates.first { $0.id == template.id } ?? template
                editing = false
            }
        } else {
            ReviewTripView(model: model, template: template, onDone: onDone) { editing = true }
        }
    }
}

struct ReviewTripView: View {
    @Bindable var model: HikingModel
    let template: TripTemplate
    let onDone: () -> Void
    let onEdit: () -> Void
    @State private var start: Date
    @State private var progress: TripProgress?
    @State private var working = false
    /// The group whose calendar gets the event; nil is just yours.
    @State private var group: String?

    init(model: HikingModel, template: TripTemplate, onDone: @escaping () -> Void, onEdit: @escaping () -> Void) {
        self.model = model
        self.template = template
        self.onDone = onDone
        self.onEdit = onEdit
        let saturday = Self.nextSaturday(after: Date())
        _start = State(initialValue: Calendar.current.date(
            bySettingHour: template.startHour, minute: template.startMinute, second: 0, of: saturday) ?? saturday)
    }

    static func nextSaturday(after now: Date, calendar: Calendar = .current) -> Date {
        let today = calendar.startOfDay(for: now)
        let weekday = calendar.component(.weekday, from: today)
        let ahead = (7 - weekday + 7) % 7
        return calendar.date(byAdding: .day, value: ahead == 0 ? 7 : ahead, to: today) ?? today
    }

    private var plan: TripPlan {
        var chosen = template
        let time = Calendar.current.dateComponents([.hour, .minute], from: start)
        chosen.startHour = time.hour ?? template.startHour
        chosen.startMinute = time.minute ?? template.startMinute
        return TripPlan(template: chosen, day: start, calendar: .current, now: Date())
    }

    var body: some View {
        VStack(spacing: Space.s3) {
            ModuleHeader(progress == nil ? "Plan \(template.displayName)" : "Trip", backTitle: progress == nil ? "Cancel" : "Done", onBack: onDone) {
                if progress == nil {
                    HeaderMenu("More", systemImage: "ellipsis") {
                        Button("Edit details", systemImage: "pencil") { onEdit() }
                    }
                }
            }
                .padding(.horizontal, Space.s4)
                .padding(.bottom, Space.s1)
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    if let progress {
                        result(progress)
                    } else {
                        review
                    }
                }
                .padding(.horizontal, Space.s4)
                .padding(.bottom, Space.s6)
            }
            .topScrollFade()
        }
        .padding(.top, Space.s2)
        .background(Backdrop())
        .task { await model.loadHikingGroups() }
        .sheetFitsContent()
    }

    private var review: some View {
        let plan = plan
        let things = template.packing.count
        return VStack(alignment: .leading, spacing: Space.s4) {
            GlassGroup {
                VStack(spacing: 0) {
                    DateTimeField("Starts", selection: $start, in: Calendar.current.startOfDay(for: Date())...,
                                  displayedComponents: [.date, .hourAndMinute])
                        .font(Typeface.body)
                        .padding(Space.s4)
                    Divider()
                    SettingsRow("Ends " + plan.end.formatted(.dateTime.weekday(.wide).hour().minute()), systemImage: "clock", hasChevron: false)
                    if let trail = template.trailName {
                        Divider()
                        SettingsRow(trail, detail: template.trailMetres.map { model.units.distance($0) }, systemImage: "map", hasChevron: false)
                    }
                    Divider()
                    let groups = model.hikingGroups.filter(\.canAddEvents)
                    if !groups.isEmpty {
                        Menu {
                            Picker("With", selection: $group) {
                                Text("Just me").tag(String?.none)
                                ForEach(groups) { Text($0.name).tag(String?.some($0.room)) }
                            }
                        } label: {
                            SettingsRow("With " + (groups.first { $0.room == group }?.name ?? "just me"), systemImage: "person.2")
                        }
                        .buttonStyle(SoftPress())
                        Divider()
                    }
                    Button { onEdit() } label: {
                        SettingsRow(things == 1 ? "Packing, 1 thing" : "Packing, \(things) things",
                                    detail: things == 0 ? nil : ListFormatter.localizedString(byJoining: template.packing)
                                        + " · Due " + plan.packingDue.formatted(.dateTime.weekday(.wide).hour().minute()),
                                    systemImage: "checklist")
                    }
                    .buttonStyle(SoftPress())
                }
            }
            if !plan.isAhead {
                StateBanner("That start time has passed. Choose another day.", systemImage: "clock")
            }
            HeaderPill(things == 0 ? "Add event" : "Add event and tasks", isProminent: true, expands: true) {
                create(after: TripProgress())
            }
            .disabled(working || !plan.isAhead)
        }
    }

    private func result(_ progress: TripProgress) -> some View {
        let theme = Theme.current
        let plan = plan
        let routeSaved = template.trailID.map { id in model.saved.contains { $0.id == id } }
        return VStack(alignment: .leading, spacing: Space.s4) {
            Text(progress.isDone(for: plan) ? "Trip saved" : "Trip partly saved")
                .font(Typeface.title)
                .foregroundStyle(theme.textPrimary.color)
            VStack(alignment: .leading, spacing: Space.s3) {
                if let routeSaved {
                    status(routeSaved ? "Route saved" : "Route isn’t saved anymore", ok: routeSaved)
                }
                if progress.eventSaved {
                    status("Event saved", ok: true)
                } else {
                    status(progress.missingCalendar ? "Calendar isn’t available" : "Event failed", ok: false)
                }
                if !template.packing.isEmpty {
                    let made = progress.packed.count
                    if made == template.packing.count {
                        status(made == 1 ? "1 packing item added" : "\(made) packing items added", ok: true)
                    } else if progress.missingTasks {
                        status("Tasks isn’t available · No tasks created", ok: false)
                    } else {
                        status(made == 0 ? "Packing list failed · No tasks created" : "Packing list failed · \(made) of \(template.packing.count) added", ok: false)
                    }
                }
            }
            .itemCard()
            if !progress.isDone(for: plan) {
                HeaderPill("Try again", isProminent: true, expands: true) { create(after: progress) }
                    .disabled(working)
            }
        }
    }

    private func status(_ text: String, ok: Bool) -> some View {
        let theme = Theme.current
        return Label(text, systemImage: ok ? "checkmark.circle" : "exclamationmark.circle")
            .font(Typeface.body)
            .foregroundStyle(ok ? theme.textPrimary.color : theme.danger.color)
    }

    private func create(after earlier: TripProgress) {
        working = true
        let plan = plan
        Task {
            // A copy of a past hike is kept only now, so its tasks have something to point back to.
            if !model.templates.contains(where: { $0.id == template.id }) { await model.saveTemplate(template) }
            progress = await model.createTrip(plan, after: earlier, with: group)
            working = false
        }
    }
}
