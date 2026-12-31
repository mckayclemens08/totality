import SwiftUI
import TotalityUI

/// The journal's row, pinned at the top of the Reader: today's words and how many days running.
struct JournalRow: View {
    let model: ReaderModel

    var body: some View {
        let theme = Theme.current
        HStack(spacing: Space.s3) {
            TileIconSquare("square.and.pencil", color: theme.plum.color)
            VStack(alignment: .leading, spacing: Space.s1) {
                // The lock sits by the name, so the line under it has the whole width.
                HStack(spacing: Space.s1) {
                    Text("Journal")
                        .font(Typeface.headline)
                        .foregroundStyle(theme.textPrimary.color)
                    Image(systemName: "lock")
                        .font(Typeface.micro)
                        .foregroundStyle(theme.textTertiary.color)
                        .accessibilityLabel("Private")
                }
                Text(detail)
                    .font(Typeface.caption)
                    .foregroundStyle(model.journalLoaded == false ? theme.danger.color : theme.textSecondary.color)
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var detail: String {
        if let sample = model.sampleDetail(of: ReaderModel.sampleJournalID) { return sample }
        switch model.journalLoaded {
        case nil: return "Opening"
        case false?: return "Your journal didn't open. Pull down to try again."
        case true?:
            let words = model.journalTodayWords == 1 ? "1 word" : "\(model.journalTodayWords) words"
            let streak = model.journalStreak
            return streak > 1 ? "Today, \(words) · \(streak) days running" : "Today, \(words)"
        }
    }
}

/// The journal (issue 128). It opens on today alone, with the cursor ready, and only today can be written
/// in. Earlier days are reached only by the calendar or the journal's own search (owner, 2026-11-20), and
/// open one at a time: read-only, and can be listened to, copied, and take notes added under them.
struct JournalView: View {
    let model: ReaderModel
    /// A day to show first, as from a search. Today when nil.
    let showing: String?

    @State private var today: ReaderItem?
    @State private var failed = false
    @State private var editor = WritingEditorController()
    @State private var texts: [UUID: String] = [:]
    /// Writing that is there but could not be opened, so it never reads as an empty day.
    @State private var unreadable: Set<UUID> = []
    @State private var noteFor: NoteDraft?
    @State private var showsMonth = false
    @State private var showsMenu = false
    /// How tall today's notes are, up to the cap.
    @State private var asideHeight: CGFloat = 0
    @State private var loadingTexts = false
    @State private var readGeneration = UUID()
    @State private var pendingListen = false
    @State private var pendingExport = false
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var showsExport = false
    @State private var place = JournalPlace()
    @State private var query = ""
    @State private var readingFocusID = UUID()
    @Environment(\.dismiss) private var dismiss

    struct NoteDraft: Identifiable {
        let item: ReaderItem
        var id: UUID { item.id }
    }

    private var todayDay: String? { today?.journal?.day }

    private var written: Set<String> {
        var days = model.journal.days.union(model.journal.notes.compactMap { day, notes in
            notes.contains { $0.byteCount > 0 } ? day : nil
        })
        if let todayDay, !editor.text.isEmpty { days.insert(todayDay) }
        return days
    }

    private var footer: String {
        var words = editor.stats.words
        #if DEBUG
        if let sample = model.journalSample, sample.state != "empty", editor.revision <= 1 { words = 214 }
        #endif
        let count = todayDay.map { JournalClock.streak(days: written, today: $0) } ?? 0
        let total = words == 1 ? "1 word" : "\(words) words"
        return count == 0 ? total : total + (count == 1 ? " · 1 day" : " · \(count) days")
    }

    var body: some View {
        Group {
            if failed {
                ProblemCard("Your journal didn’t open", systemImage: "lock.slash",
                            detail: "This device’s copy couldn’t be read.") {
                    HeaderPill("Try again") { Task { await open(retry: true) } }
                }.statePage()
            } else if let today {
                ZStack {
                    // Today's page stays put underneath, so its writing page doesn't start over.
                    todayPage(today)
                        .opacity(place.isToday && !showsMonth ? 1 : 0)
                        .allowsHitTesting(place.isToday && !showsMonth)
                        .accessibilityHidden(!place.isToday || showsMonth)
                    if showsMonth {
                        JournalMonthSheet(days: written, today: todayDay, showing: place.day,
                                          onSearch: { showsMonth = false; place.search() }) { day in
                            showsMonth = false
                            place.goToToday()
                            place.open(day, today: todayDay)
                        }
                    } else if let day = place.day {
                        dayPage(day)
                    } else if place.searching {
                        searchPage
                    }
                }
            } else {
                LoadingCard("Journal", status: "Opening your journal").statePage()
            }
        }
        .background(Backdrop())
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if today != nil, place.isToday, !showsMonth {
                VStack(spacing: Space.s2) {
                    Text(footer).font(Typeface.caption).foregroundStyle(Theme.current.textSecondary.color)
                    WritingBar(controller: editor, journal: true)
                }
            }
        }
        .navigationTitle("Journal")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        // The Journal draws its own header (redesign, 2026-11-17).
        .toolbar(.hidden, for: .navigationBar)
        #endif
        .safeAreaInset(edge: .top, spacing: 0) {
            JournalHeader(place: place, day: place.day ?? todayDay, month: showsMonth,
                          onBack: back, onToday: { showsMonth = false; place.goToToday() },
                          onCalendar: { editor.run("blur"); showsMonth = true },
                          onMenu: { editor.run("blur"); showsMenu = true })
        }
        .edgeSwipeBack { back() }
        .overlay {
            if showsMenu {
                ZStack {
                    Theme.current.bg.color.opacity(0.001).ignoresSafeArea().onTapGesture { showsMenu = false }
                    GlassGroup {
                        VStack(spacing: 0) {
                            ForEach(JournalAction.allCases, id: \.self) { action in
                                if action != .search { Divider() }
                                Button { perform(action) } label: {
                                    HStack {
                                        Text(action.rawValue)
                                        Spacer()
                                        Image(systemName: action.icon)
                                    }
                                    .frame(minHeight: Metric.headerButton)
                                    .contentShape(Rectangle())
                                }.buttonStyle(SoftPress())
                            }
                        }
                    }
                    .font(Typeface.body)
                    .foregroundStyle(Theme.current.textPrimary.color)
                    .frame(maxWidth: typeSize.isAccessibilitySize ? .infinity : Space.s8 * 4 + Space.s2)
                    .padding(.horizontal, Space.s4)
                    .accessibilityAddTraits(.isModal)
                    .accessibilityAction(.escape) { showsMenu = false }
                }
            }
        }
        .sheet(isPresented: $showsExport) {
            if let today {
                ExportSheet(
                    item: today, model: model,
                    read: { text in
                        await editor.exportDocument(text, title: "Journal")
                    },
                    currentText: { await manuscript() },
                    journalDays: written.sorted(),
                    journalText: { first, last in await manuscript(from: first, to: last) }
                )
            }
        }
        .sheet(item: $noteFor) { draft in
            JournalNoteSheet(draft: draft.item, model: model)
        }
        .task { await open() }
        .onChange(of: editor.phase) {
            guard editor.phase == .ready else { return }
            if pendingListen { pendingListen = false; perform(.listen) }
            if pendingExport { pendingExport = false; showsExport = true }
        }
        .onChange(of: model.journal) { Task { await loadTexts() } }
        .onChange(of: visibleDayEntryID, initial: true) { _, id in
            model.beginReading(id, token: readingFocusID)
        }
        .onChange(of: model.requestedJournalDay, initial: true) { _, day in
            guard let day, today != nil else { return }
            model.requestedJournalDay = nil
            showsMenu = false
            showsMonth = false
            withMotion(Motion.smooth) { place.open(day, today: todayDay) }
        }
        .onDisappear { model.endReading(token: readingFocusID) }
    }

    /// The journal for export, with today's page as it is on the screen, saved yet or not.
    private func manuscript(from first: String? = nil, to last: String? = nil) async -> String {
        await editor.flush()
        // Until the page has loaded, the kept entry is what there is.
        let open = editor.phase == .ready ? today.map { (id: $0.id, day: $0.journal?.day, text: editor.text) } : nil
        return await model.journalManuscript(from: first, to: last, open: open)
    }

    private func back() {
        if showsMenu { showsMenu = false }
        else if showsMonth { showsMonth = false }
        else if place.isToday {
            dismiss()
        } else {
            withMotion(Motion.smooth) { place.back() }
        }
    }

    private func perform(_ action: JournalAction) {
        showsMenu = false
        switch action {
        case .search:
            editor.run("blur")
            place.search()
        case .export:
            if editor.phase == .starting { pendingExport = true }
            else { showsExport = true }
        case .listen:
            guard !model.isJournalSample else { return }
            if editor.phase == .starting { pendingListen = true; return }
            Task {
                if place.isToday {
                    await editor.flush()
                    if editor.text.isEmpty { model.notice = "Nothing written today."; return }
                    if let today {
                        model.listenToJournal(today, text: editor.text)
                    }
                } else if let id = visibleDayEntryID {
                    await model.openListenPlayer(for: id)
                }
            }
        }
    }


    private func todayPage(_ today: ReaderItem) -> some View {
        let unsaved = model.journalDrafts.values.filter { $0.item.id != today.id }
        let notes = model.journal.notes[todayDay ?? ""] ?? []
        return VStack(spacing: Space.s2) {
            // Capped and scrolling, so long notes never push today's page off the screen.
            if !unsaved.isEmpty || !notes.isEmpty {
                ScrollView {
                    VStack(spacing: Space.s2) {
                        ForEach(unsaved.map(\.item)) { item in
                            if let pending = model.journalDrafts[item.id] {
                                ProblemCard("Writing hasn’t saved", systemImage: "lock.slash",
                                            detail: item.displayTitle) {
                                    HeaderPill("Try again") {
                                        Task { _ = await model.saveJournal(item, text: pending.text, basedOn: item.updatedAt, baseText: pending.base) }
                                    }
                                }
                            }
                        }
                        ForEach(notes) { note in
                            JournalNoteBlock(note: note, text: texts[note.id] ?? "") { noteFor = NoteDraft(item: note) }
                        }
                    }
                    .padding(.horizontal, Space.s4)
                    .onGeometryChange(for: CGFloat.self, of: \.size.height) { asideHeight = $0 }
                }
                .frame(height: min(asideHeight, Space.s8 * 4))
            }
            JournalEditor(
                draft: today, model: model, editor: editor, placeholder: "What happened today?",
                focusOnOpen: showing == nil && place.isToday && !showsMonth && !showsMenu && !model.isJournalSample,
                onDayEnd: { Task { await nextDay() } }, showsBar: false
            ).id(today.id)
        }
    }

    /// One earlier day on its own, read-only.
    private func dayPage(_ day: String) -> some View {
        let dayEntry = entry(on: day)
        return ScrollView {
            JournalDayPage(
                day: day, entry: dayEntry, notes: model.journal.notes[day] ?? [], texts: texts,
                unreadable: ([dayEntry].compactMap { $0 } + (model.journal.notes[day] ?? [])).contains { unreadable.contains($0.id) },
                onRetry: { Task { await loadTexts() } },
                onAddNote: { addNote(under: day) },
                onEditNote: { note in noteFor = NoteDraft(item: note) },
                canAppend: day < (todayDay ?? "")
            )
            .padding(.horizontal, Space.s4)
            .padding(.top, Space.s2)
        }
        .background(Backdrop())
        .id(day)
    }

    private var searchPage: some View {
        var all = texts
        var entries = model.journal.entries
        if let today, editor.phase == .ready {
            all[today.id] = editor.text
            if !entries.contains(where: { $0.id == today.id }) { entries.append(today) }
        }
        let hits = JournalSearch.hits(query, entries: entries, notes: model.journal.notes, texts: all)
        return JournalSearchPage(
            model: model, query: $query, hits: hits, today: todayDay, loading: loadingTexts, missesSome: !unreadable.isEmpty,
            onRetry: { Task { await loadTexts() } }
        ) { day in
            withMotion(Motion.smooth) { place.open(day, today: todayDay) }
        }
        .background(Backdrop())
    }

    private var visibleDayEntryID: UUID? {
        if showsMonth { return nil }
        if place.isToday { return today?.id }
        return place.day.flatMap { entry(on: $0)?.id ?? model.journal.notes[$0]?.first?.id }
    }

    private func entry(on day: String) -> ReaderItem? {
        model.journal.entries.first { $0.journal?.day == day }
    }

    private func open(retry: Bool = false) async {
        failed = false
        #if DEBUG
        if let sample = model.journalSample, !retry {
            if sample.state == "loading" { return }
            if sample.state == "failed" { failed = true; return }
            switch sample.route {
            case "jsearch": query = "snow"; place.search()
            case "jday": place.open("2026-12-22", today: nil)
            case "jmonth": showsMonth = true
            case "m-jrn": showsMenu = true
            default: break
            }
        }
        #endif
        do {
            await model.loadJournal()
            guard model.journalLoaded == true else { failed = true; return }
            today = try await model.journalToday()
            if let requested = model.requestedJournalDay {
                model.requestedJournalDay = nil
                place.open(requested, today: todayDay)
            } else if let showing {
                place.open(showing, today: todayDay)
            }
            if let action = model.journalAction {
                model.journalAction = nil
                perform(action)
            }
            await loadTexts()
        } catch {
            failed = true
        }
    }

    /// Earlier days' words, for opening a day and for the search. A closed day's can't change, so it's
    /// read once. Notes and open days are read again.
    private func loadTexts() async {
        let generation = UUID()
        readGeneration = generation
        loadingTexts = true
        defer { if generation == readGeneration { loadingTexts = false } }
        for item in model.journal.entries + model.journal.notes.values.joined() where item.id != today?.id {
            guard readGeneration == generation else { return }
            let closed = item.journal?.isClosed(at: Date()) == true
            if closed, texts[item.id] != nil, item.journal?.about == nil { continue }
            do {
                texts[item.id] = try await model.journalText(of: item.id)
                unreadable.remove(item.id)
            } catch {
                // Not kept as empty, which would look like nothing was written.
                texts[item.id] = nil
                unreadable.insert(item.id)
            }
        }
    }

    /// At 4 a.m. today locks and a fresh entry opens.
    private func nextDay() async {
        await model.loadJournal()
        editor = WritingEditorController()
        today = try? await model.journalToday()
        failed = today == nil
        await loadTexts()
    }

    private func addNote(under day: String) {
        Task {
            do {
                noteFor = NoteDraft(item: try await model.journalNote(under: day))
            } catch {
                model.notice = "A note couldn't be added here."
            }
        }
    }
}

struct JournalActions: View {
    let perform: (JournalAction) -> Void

    var body: some View {
        ForEach(JournalAction.allCases, id: \.self) { action in
            Button { perform(action) } label: { Label(action.rawValue, systemImage: action.icon) }
        }
    }
}

private struct JournalHeader: View {
    let place: JournalPlace
    let day: String?
    let month: Bool
    let onBack: () -> Void
    let onToday: () -> Void
    let onCalendar: () -> Void
    let onMenu: () -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Space.s2) { back; Spacer(minLength: 0); title.fixedSize(); Spacer(minLength: 0); buttons }
            VStack {
                HStack { back; Spacer(); buttons }
                title
            }
        }
        .padding(.horizontal, Space.s4)
        .padding(.vertical, Space.s2)
        .foregroundStyle(Theme.current.textPrimary.color)
    }

    private var back: some View {
        HeaderButton(month ? "Back" : place.backLabel, systemImage: "chevron.left", action: onBack)
    }

    @ViewBuilder private var title: some View {
        if month || day == nil { Text("Journal").font(Typeface.screenTitle) }
        else if place.searching && place.day == nil { Text("Search journal").font(Typeface.callout.bold()) }
        else if let day {
            VStack(spacing: 0) {
                Text(JournalClock.label(day, weekday: true)).font(Typeface.callout.bold())
                Button { showsPrivacy = true } label: {
                    Text(place.isToday ? "Locks at 4 AM" : "Locked")
                        .font(Typeface.caption).foregroundStyle(Theme.current.textSecondary.color)
                }
                .accessibilityHint("How your journal is protected")
                .alert("Private journal", isPresented: $showsPrivacy) {
                    Button("OK") {}
                } message: { Text("Your journal is sealed on this device before it syncs. Each day locks at 4 AM. You can add dated notes afterward.") }
            }
        }
    }

    @State private var showsPrivacy = false

    @ViewBuilder private var buttons: some View {
        if place.isToday && !month && day != nil {
            HeaderButton("Calendar", systemImage: "calendar", action: onCalendar)
            HeaderButton("More", systemImage: "ellipsis", action: onMenu)
        } else if place.day != nil && !month {
            HeaderMenu("More", systemImage: "ellipsis") {
                Button("Today", action: onToday)
                Button("Calendar", action: onCalendar)
                Button("Journal menu", action: onMenu)
            }
        } else {
            back.hidden()
        }
    }
}

/// An earlier day opened on its own: the day in a card, or word that nothing was written, and a way back.
struct JournalDayPage: View {
    let day: String
    let entry: ReaderItem?
    let notes: [ReaderItem]
    let texts: [UUID: String]
    /// Something written that day couldn't be opened.
    var unreadable = false
    var onRetry: () -> Void = {}
    let onAddNote: () -> Void
    let onEditNote: (ReaderItem) -> Void
    let canAppend: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s4) {
            if entry == nil && notes.isEmpty {
                ReaderMessage(
                    systemImage: "calendar", title: "Nothing written that day"
                )
                if canAppend {
                    HeaderPill("Add a note", action: onAddNote)
                }
            } else {
                if unreadable { JournalUnreadable(onRetry: onRetry) }
                JournalPastDay(
                    day: day, entry: entry, notes: notes, texts: texts,
                    onAddNote: onAddNote, onEditNote: onEditNote
                )
            }
        }
    }
}

/// Writing that's there but wouldn't open, so a day or a search never looks emptier than it is.
struct JournalUnreadable: View {
    let onRetry: () -> Void

    var body: some View {
        EmptyCard("Some writing didn't open", systemImage: "lock.slash") {
            HeaderPill("Try again", action: onRetry)
        }
    }
}

/// The journal's own search: a box, then each day that matches with its date and the words around it.
struct JournalSearchPage: View {
    let model: ReaderModel
    @Binding var query: String
    let hits: [JournalHit]
    let today: String?
    let loading: Bool
    /// Some writing didn't open, so it wasn't searched.
    var missesSome = false
    var onRetry: () -> Void = {}
    let onOpen: (String) -> Void

    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s4) {
            SearchBox("Search your journal", text: $query)
                .focused($focused)
            PageScroll {
                if missesSome { JournalUnreadable(onRetry: onRetry).padding(.bottom, Space.s4) }
                VStack(alignment: .leading, spacing: Space.s3) {
                    if loading {
                        LoadingCard("Journal", status: "Searching on this device")
                    } else {
                        JournalSearchResults(query: query, hits: hits, today: today, onOpen: onOpen)
                    }
                    GlassGroup {
                        Toggle("Show in the main search", isOn: Binding(
                            get: { model.journalInHome },
                            set: { value in Task { await model.setJournalInHome(value) } }
                        )).font(Typeface.callout).padding(.vertical, Space.s1)
                    }
                    Text("Search stays on this device. Your journal is sealed here before it syncs.")
                        .font(Typeface.caption).foregroundStyle(Theme.current.textSecondary.color)
                }.padding(.bottom, Space.s4)
            }
        }
        .padding(.horizontal, Space.s4)
        .padding(.top, Space.s2)
        .onAppear { focused = !model.isJournalSample }
    }
}

/// What the journal's search found, or why there's nothing to show.
struct JournalSearchResults: View {
    let query: String
    let hits: [JournalHit]
    let today: String?
    let onOpen: (String) -> Void

    var body: some View {
        let theme = Theme.current
        LazyVStack(alignment: .leading, spacing: 0) {
            if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && hits.isEmpty {
                ReaderMessage(systemImage: "magnifyingglass", title: "Nothing matches")
            }
            ForEach(hits) { hit in
                Button { onOpen(hit.day) } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: Space.s1) {
                            Text(JournalClock.label(hit.day)).font(Typeface.callout)
                            Text(hit.snippet).font(Typeface.caption)
                                .foregroundStyle(theme.textSecondary.color).lineLimit(2)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(Typeface.caption)
                    }
                    .multilineTextAlignment(.leading)
                    .padding(.vertical, Space.s3)
                    .contentShape(Rectangle())
                }
                .buttonStyle(SoftPress())
                .foregroundStyle(theme.textPrimary.color)
                .overlay(alignment: .bottom) { if hit.id != hits.last?.id { Divider() } }
                .padding(.horizontal, Space.s4)

            }
        }
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
    }
}

/// An earlier day: quieter, locked, and read-only. Listen and copy still work.
struct JournalPastDay: View {
    let day: String
    let entry: ReaderItem?
    let notes: [ReaderItem]
    let texts: [UUID: String]
    let onAddNote: () -> Void
    let onEditNote: (ReaderItem) -> Void

    var body: some View {
        let theme = Theme.current
        VStack(alignment: .leading, spacing: Space.s4) {
            if let entry {
                JournalWords(text: texts[entry.id] ?? "").padding(.bottom, Space.s4)
            }
            ForEach(notes) { note in
                JournalNoteBlock(note: note, text: texts[note.id] ?? "") { onEditNote(note) }
            }
            Button(action: onAddNote) {
                Label("Add a note", systemImage: "plus")
                    .font(Typeface.callout.bold())
                    .foregroundStyle(theme.accent.color)
                    .frame(maxWidth: .infinity, minHeight: Space.s7)
                    .neumorphic(.raised, in: Capsule())
            }.buttonStyle(SoftPress())
        }
    }
}

/// A note added under a day: indented, and labelled with the day it was added.
struct JournalNoteBlock: View {
    let note: ReaderItem
    let text: String
    let onEdit: () -> Void

    var body: some View {
        let theme = Theme.current
        GlassGroup {
            HStack(spacing: Space.s3) {
                Image(systemName: "note.text").foregroundStyle(theme.plum.color)
                VStack(alignment: .leading, spacing: Space.s1) {
                    Text(label).font(Typeface.callout).foregroundStyle(theme.textPrimary.color)
                    Text(text).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                        .contextMenu { Button("Copy") { Clipboard.copy(text) } }
                }
                Spacer()
                if note.journal?.isClosed(at: Date()) == false {
                    HeaderPill("Edit", action: onEdit)
                }
            }.padding(.vertical, Space.s2)
        }.accessibilityHint(note.journal.map { JournalClock.heading($0.day) } ?? "")
    }

    private var label: String {
        let added = note.journal.map { stamp in
            guard let about = stamp.about, let week = JournalClock.day(about, adding: 7),
                  stamp.day < week, let date = JournalClock.noon(of: stamp.day, zone: .current)
            else { return JournalClock.heading(stamp.day) }
            return date.formatted(.dateTime.weekday(.wide))
        } ?? ""
        return note.title == "Conflict copy" ? "Kept from another device, \(added)" : "Added \(added)"
    }
}

/// A day's words, read-only, in the quieter colour. They can be selected and copied.
private struct JournalWords: View {
    let text: String

    var body: some View {
        let theme = Theme.current
        VStack(alignment: .leading, spacing: Space.s2) {
            ForEach(Array(MarkdownText.blocks(text).enumerated()), id: \.offset) { _, block in
                switch block {
                case .heading(_, let words):
                    Text(words).font(Typeface.headline)
                case .paragraph(let words):
                    Text(words).font(Typeface.title).lineSpacing(Space.s1)
                case .item(let words):
                    Text("• \(words)").font(Typeface.body)
                case .code(let words):
                    Text(words).font(Typeface.code)
                }
            }
        }
        .foregroundStyle(theme.textPrimary.color)
        .contextMenu { Button("Copy") { Clipboard.copy(text) } }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The writing page for today's entry or a note. It saves after a pause and when it goes away, and a day
/// that ends while it's open is refused by the vault however the page feels about it.
struct JournalEditor: View {
    let draft: ReaderItem
    let model: ReaderModel
    let editor: WritingEditorController
    let placeholder: String
    let focusOnOpen: Bool
    /// The entry's day has ended. Anything typed before then is saved first.
    var onDayEnd: () -> Void = {}
    /// Today's page puts the format bar above the keyboard itself, so the editor leaves it out.
    var showsBar = true

    private static let savePause = Duration.milliseconds(600)

    @State private var current: ReaderItem?
    @State private var savedRevision: Int?
    /// The words at `savedRevision`, so a merge knows what was typed since.
    @State private var savedText = ""
    @State private var isSaving = false
    @State private var saveFailed = false
    @Environment(\.scenePhase) private var scenePhase
    @State private var failed = false

    var body: some View {
        VStack(spacing: 0) {
            if failed {
                JournalUnreadable { Task { await open() } }
            } else if case .failed(let reason) = editor.phase {
                ProblemCard("The writing page didn’t start", systemImage: "exclamationmark.triangle", detail: reason) {
                    HeaderPill("Try again") { Task { await editor.retry() } }
                }
            } else {
                if saveFailed {
                    ProblemCard("Writing hasn’t saved", systemImage: "lock.slash", detail: "Your draft is still here.") {
                        HeaderPill("Try again") { Task { await editor.flush(); await save() } }
                    }.padding(.horizontal, Space.s4)
                }
                WritingEditorView(controller: editor, webView: editor.webView)
                    .overlay {
                        if savedRevision == nil || editor.phase == .starting {
                            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                if showsBar { WritingBar(controller: editor, journal: true) }
            }
        }
        .task(id: draft.id) { await open() }
        .onChange(of: scenePhase) {
            if scenePhase != .active { Task { await editor.flush(); await save() } }
        }
        .task(id: current?.journal?.locksAt) { await waitForDayEnd() }
        .onChange(of: editor.phase) { if editor.phase == .ready, focusOnOpen { editor.focus() } }
        .task(id: editor.revision) {
            try? await Task.sleep(for: Self.savePause)
            guard !Task.isCancelled else { return }
            await save()
        }
        .onChange(of: model.journal) {
            // Another device wrote here. With nothing unsaved, the page catches up.
            guard savedRevision == editor.revision, let current, let latest = model.journalItem(current.id),
                  latest.updatedAt != current.updatedAt
            else { return }
            Task { await open() }
        }
        .onDisappear {
            Task { await saveUntilKept() }
        }
    }

    /// The page is going away, so a save that fails is tried again until it lands.
    private func saveUntilKept() async {
        await editor.flush()
        for pause in LeavingSave.pauses {
            if await save() { return }
            try? await Task.sleep(for: pause)
        }
        await save()
    }

    private func open() async {
        failed = false
        editor.privateJournal = true
        await editor.start()
        do {
            let before = editor.revision
            let pending = model.journalDrafts[draft.id]
            let item = pending?.item ?? model.journalItem(draft.id) ?? draft
            let text: String
            if let pending { text = pending.text }
            else { text = try await model.journalText(of: draft.id) }
            guard editor.revision == before, !editor.hasPendingTyping else { return }
            current = item
            // The cursor waits at the end, where today's writing goes on.
            editor.startPlace = (cursor: text.utf16.count, scroll: 1)
            editor.load(text, placeholder: placeholder, settings: WritingSettings(serif: true))
            savedRevision = editor.revision - (pending == nil ? 0 : 1)
            savedText = pending?.base ?? text
            saveFailed = pending != nil
        } catch {
            failed = true
        }
    }

    /// Saves what's there a moment before the day locks, then hands over.
    private func waitForDayEnd() async {
        guard !model.isJournalSample, let locksAt = current?.journal?.locksAt else { return }
        let wait = locksAt.timeIntervalSinceNow - 2
        if wait > 0 {
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled else { return }
        }
        await editor.flush()
        await save()
        try? await Task.sleep(for: .seconds(max(0, locksAt.timeIntervalSinceNow) + 1))
        guard !Task.isCancelled else { return }
        await editor.flush()
        // Anything typed in the last moment is refused by the vault, and kept as a note under the day. The
        // page only turns once that's kept.
        while await !save() {
            // The day is locked, so words cleared in its last moment stay. There's nothing to keep.
            if editor.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { break }
            try? await Task.sleep(for: Self.dayEndRetry)
            guard !Task.isCancelled else { return }
        }
        onDayEnd()
    }

    private static let dayEndRetry: Duration = .seconds(15)

    /// True once everything typed is kept.
    @discardableResult
    private func save() async -> Bool {
        guard !isSaving else { return false }
        isSaving = true
        defer { isSaving = false }
        while let saved = savedRevision, let item = current, editor.revision != saved {
            let revision = editor.revision
            let text = editor.text
            saveFailed = false
            switch await model.saveJournal(item, text: text, basedOn: item.updatedAt, baseText: savedText) {
            case .saved(let kept):
                current = kept
                savedRevision = revision
                savedText = text
            case .merged(let merged, _):
                await editor.flush()
                savedRevision = revision
                savedText = text
                // Typed more while it merged: the old version stays, so the next turn merges those words in too.
                guard editor.revision == revision else { continue }
                current = merged
                await open()
                return true
            case .keptAsCopy:
                await editor.flush()
                savedRevision = revision
                savedText = text
                guard editor.revision == revision else { continue }
                // What was typed is safe in a note. The page reads the entry as it is now.
                await open()
                return true
            case nil:
                saveFailed = true
                return false
            }
        }
        return true
    }
}

/// Writing a note under an earlier day, in its own sheet.
private struct JournalNoteSheet: View {
    let draft: ReaderItem
    let model: ReaderModel

    @State private var editor = WritingEditorController()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            JournalEditor(
                draft: draft, model: model, editor: editor, placeholder: "Add to this day", focusOnOpen: true,
                onDayEnd: { dismiss() }
            )
                .padding(Space.s4)
                .background(Backdrop())
                // The page saves as it goes away.
                .sheetHeader(draft.journal?.about.map { "Note on \(JournalClock.short($0))" } ?? "Note", close: "Done", onClose: { dismiss() })
        }
    }
}

/// A month at a time, with a dot under each day that has writing. Choosing a day goes to it.
private struct JournalMonthSheet: View {
    let days: Set<String>
    let today: String?
    /// The day open when the sheet was asked for, so a November entry opens on November.
    var showing: String? = nil

    @State private var month = JournalMonth(day: nil)
    let onSearch: () -> Void
    let onPick: (String) -> Void


    var body: some View {
        let theme = Theme.current
        PageScroll {
            VStack(spacing: Space.s4) {
                SearchBoxButton("Search your journal", action: onSearch)
                GlassGroup {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Space.s1), count: 7), spacing: Space.s1) {
                        // One ForEach with distinct ids: separate ForEach blocks reusing 0…6 made the lazy grid
                        // drop the 1st to the 6th (walkthrough 2026-12-13).
                        ForEach(cells, id: \.self) { cell in
                            switch cell {
                            case .weekday(let index):
                                Text(month.weekdays[index]).font(Typeface.micro).foregroundStyle(theme.textTertiary.color)
                            case .blank:
                                Color.clear.frame(height: Space.s6)
                            case .day(let number):
                                dayCell(number)
                            }
                        }
                    }
                }
                HStack(spacing: Space.s2) {
                    HeaderButton("Earlier month", systemImage: "chevron.left") { month.step(-1) }
                    Menu {
                        Button("Earlier year") { month.step(-12) }
                        Button("Later year") { month.step(12) }
                    } label: { Text(month.first.formatted(.dateTime.month(.wide).year())).font(Typeface.callout) }
                    Spacer(minLength: 0)
                    if let today { HeaderPill("Today") { onPick(today) } }
                    HeaderButton("Later month", systemImage: "chevron.right") { month.step(1) }
                }.foregroundStyle(theme.textPrimary.color)
            }
            .padding(.horizontal, Space.s4)
            .padding(.vertical, Space.s2)
        }
        .onAppear {
            #if os(iOS)
            // The day's page keeps its keyboard up behind the sheet otherwise, covering the month.
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            #endif
            month = JournalMonth(day: showing ?? today)
        }
    }

    private func dayCell(_ number: Int) -> some View {
        let theme = Theme.current
        let key = month.key(number)
        let written = days.contains(key)
        return Button { onPick(key) } label: {
            VStack(spacing: Space.s1) {
                Text("\(number)")
                    .font(Typeface.body)
                    .minimumScaleFactor(0.5).lineLimit(1)
                    .foregroundStyle(key == today ? theme.accentOn.color : theme.textPrimary.color)
                Circle()
                    .fill(key == today ? theme.accentOn.color : theme.gold.color)
                    .opacity(written ? 1 : 0)
                    .frame(width: Space.s1, height: Space.s1)
            }
            .frame(maxWidth: .infinity, minHeight: Metric.headerButton)
            .background(theme.accent.color.opacity(key == today ? 1 : 0), in: Capsule())
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(key == today ? .isSelected : [])
        .accessibilityLabel(written ? "\(JournalClock.heading(key)), written" : JournalClock.heading(key))
    }

    private enum Cell: Hashable {
        case weekday(Int)
        case blank(Int)
        case day(Int)
    }

    private var cells: [Cell] {
        (0..<7).map(Cell.weekday) + (0..<month.leadingBlanks).map(Cell.blank) + (1...month.dayCount).map(Cell.day)
    }

}
