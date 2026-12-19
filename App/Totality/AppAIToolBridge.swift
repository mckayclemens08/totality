import Foundation
import TotalityAI
import TotalityCalendar
import TotalityContacts
import TotalityCore
import TotalityWeb
import TotalitySocial
import TotalityPhotos
import TotalityNews
import TotalityClock
import TotalityGroups
import TotalityHealth
import TotalityHiking
import TotalityMail
import TotalityMessages
import TotalityMusic
import TotalityReader
import TotalityTasks
import TotalityWeather

/// App-level bridge handed to `TotalityAI` so modules remain strictly isolated from each other.
/// Only invoked for modules with Read access, for one explicitly allowed item, or for proposals explicitly approved by the user.
@MainActor
final class AppAIToolBridge: AISourceBridge {
    private let busySources: [any BusyTimeSource]
    private let calendar: CalendarModel
    private let mail: MailAccountModel
    private let tasks: TasksModel
    private let reader: ReaderModel
    private let weather: WeatherModel
    private let messages: MessagesModel
    private let contacts: ContactsModel
    private let hiking: HikingModel
    private let health: HealthModel
    private let music: MusicModel
    private let web: WebModel
    private let clock: ClockModel
    private let news: NewsModel
    private let photos: @MainActor () -> PhotosModel
    private let social: @MainActor () -> SocialModel?
    private let groups: @MainActor () -> GroupsModel?

    init(
        busySources: [any BusyTimeSource] = [], calendar: CalendarModel,
        mail: MailAccountModel,
        tasks: TasksModel,
        reader: ReaderModel,
        weather: WeatherModel,
        messages: MessagesModel,
        contacts: ContactsModel,
        hiking: HikingModel,
        health: HealthModel,
        music: MusicModel,
        web: WebModel, clock: ClockModel, news: NewsModel,
        photos: @escaping @MainActor () -> PhotosModel, social: @escaping @MainActor () -> SocialModel?,
        groups: @escaping @MainActor () -> GroupsModel? = { nil }
    ) {
        self.busySources = busySources
        self.groups = groups
        self.calendar = calendar
        self.mail = mail
        self.tasks = tasks
        self.reader = reader
        self.weather = weather
        self.messages = messages
        self.contacts = contacts
        self.hiking = hiking
        self.health = health
        self.music = music
        self.web = web
        self.clock = clock
        self.news = news
        self.photos = photos
        self.social = social
    }

    var groupSharing: [AIGroupSharing] {
        groups()?.agentGrants.map { AIGroupSharing(id: $0.group, name: $0.groupName, since: $0.since) } ?? []
    }

    func revokeGroupSharing(_ id: String) {
        groups()?.revokeGrant(id)
    }

    var outsideMailboxes: [AIOutsideMailbox] {
        mail.current.mailbox.outsideAccounts.map {
            AIOutsideMailbox(id: $0.id, label: "\($0.provider.name) · \($0.address)")
        }
    }

    func fetchItem(_ target: AIAskContext, access: AIReadAccess) async throws -> AIContextItem? {
        guard access.allowsItem(target), !Task.isCancelled else { return nil }
        let module = target.module
        let id = target.id
        let uuid = UUID(uuidString: id)
        switch module {
        case .calendar:
            guard let entry = calendar.entryForAsk(id), entry.isAvailableToAsk else { return nil }
            let start = entry.start.formatted(date: .abbreviated, time: entry.isAllDay ? .omitted : .shortened)
            let end = entry.end.formatted(date: .abbreviated, time: entry.isAllDay ? .omitted : .shortened)
            let details = [entry.isAllDay ? "All day" : "", "\(start) – \(end)", entry.location, entry.notes]
            // Ask may only move or delete the person's own single events; others are marked fixed.
            var metadata = ["repeats": "1"]
            if case .own(let occurrence) = entry.source, occurrence.event.repeatRule == nil {
                metadata = ["eventID": occurrence.event.id.uuidString, "end": String(entry.end.timeIntervalSince1970)]
            }
            return selection(id, module, entry.title, body: details.filter { !$0.isEmpty }.joined(separator: "\n"), date: entry.start,
                             metadata: metadata,
                             reference: SearchHit(module: module, itemID: id, title: entry.title, date: entry.start))
        case .mail:
            let mailbox = mail.current
            guard mailbox.phase == .ready else { return nil }
            let allowedAccounts = allowedOutsideAccounts(access)
            if let reference = MailMessageReference(itemID: id) {
                guard let message = mailbox.messageForAsk(reference), allowsMail(message, accounts: allowedAccounts) else { return nil }
                guard !message.isUnreadable else { throw AISourceBridgeError.unreadable }
                return mailSelection(message, id: id, title: message.subject, messages: [message])
            }
            guard access.allowsListing(.mail), let uuid,
                  let thread = scopedMailbox(allowedAccounts).searchableConversations().first(where: { $0.id == uuid }) else { return nil }
            return mailSelection(thread.latest, id: id, title: thread.subject, messages: thread.messages)
        case .tasks:
            let linkedMailboxes = taskMailboxes(access)
            guard let uuid, let task = tasks.tasks.first(where: { $0.id == uuid }),
                  allowsTask(task, access: access, linkedMailboxes: linkedMailboxes) else { return nil }
            let details = [
                task.deadline.map { "Due \($0.month)/\($0.day)" },
                task.when.map { "Scheduled \($0.month)/\($0.day)" },
                task.completedAt == nil ? "Open" : "Completed",
                task.notes
            ].compactMap { $0 }.filter { !$0.isEmpty }
            return selection(id, module, task.title, body: details.joined(separator: "\n"),
                             reference: SearchHit(module: module, itemID: id, title: task.title))
        case .reader:
            guard let uuid else { return nil }
            if let item = reader.items.first(where: { $0.id == uuid && $0.journal == nil && $0.kind != .journal }) {
                guard item.kind == .file || item.kind == .note else { throw AISourceBridgeError.notSupported }
                let text: String
                do { text = try await reader.askExcerpt(of: item) }
                catch { throw AISourceBridgeError.unreadable }
                return selection(id, module, item.displayTitle, detail: item.typeName, body: text, date: item.updatedAt,
                                 reference: SearchHit(module: module, itemID: id, title: item.displayTitle))
            }
            guard access.allows(.journal),
                  let item = reader.journal.entries.first(where: { $0.id == uuid })
                    ?? reader.journal.notes.values.joined().first(where: { $0.id == uuid }) else { return nil }
            let text: String
            do { text = try await reader.journalText(of: item.id) }
            catch { throw AISourceBridgeError.unreadable }
            return selection(id, module, item.displayTitle, detail: item.typeName, body: text, date: item.updatedAt)
        case .health:
            if id == Self.appleHealthToday { return try await appleHealthSelection(access) }
            return healthItems(id: id, limit: 1).first
        case .weather:
            guard let shown = weather.shown.first(where: { $0.key == id }) else { return nil }
            guard let item = forecastSelection(shown) else {
                throw AISourceBridgeError.unavailable("The forecast for \(shown.name) hasn't loaded yet.")
            }
            return item
        case .messages:
            guard let chat = messages.chatForAsk(id), let message = chat.messageForAsk(id) else { return nil }
            guard message.decrypted else { throw AISourceBridgeError.unreadable }
            guard !message.viewOnce, !message.isOnceNotice, let body = message.copyableText else { throw AISourceBridgeError.notSupported }
            return selection(id, module, chat.title, detail: messages.people.name(ofMatrixID: message.sender),
                             body: body, date: message.time,
                             reference: SearchHit(module: module, itemID: chat.chatID, title: chat.title))
        case .contacts:
            guard let uuid, let card = contacts.cards.first(where: { $0.id == uuid }) else { return nil }
            return contactSelection(card)
        case .photos:
            let model = photos()
            guard model.phase == .ready, let item = model.items(in: .library).first(where: { $0.id == uuid }) else { return nil }
            return photoSelection(item, in: model)
        case .hiking:
            if let trail = hiking.trail(id) { return trailSelection(trail) }
            guard let uuid, let hike = hiking.hikes.first(where: { $0.id == uuid }) else { return nil }
            return hikeSelection(hike)
        case .player:
            guard let uuid, let track = music.catalog.tracks.first(where: { $0.id == uuid })
                ?? music.player.currentTrack.flatMap({ $0.id == uuid ? $0 : nil }) else { return nil }
            return trackSelection(track)
        case .news:
            guard let uuid, let article = news.articleForAsk(uuid) else { return nil }
            return newsSelection(article, id: id)
        case .social:
            guard let uuid, let model = social(), let post = model.postForAsk(uuid) else { return nil }
            let replies = access.allowsListing(.social) ? try await model.repliesForAsk(post) : []
            guard model.postForAsk(uuid) == post else { return nil }
            return postSelection(post, replies: replies)
        case .web:
            guard let uuid, let page = try await web.pageForAsk(uuid, inPrivateTab: target.isEphemeral) else { return nil }
            return selection(id, module, page.title.isEmpty ? "Web page" : page.title, body: page.body,
                             metadata: target.isEphemeral ? [:] : ["url": web.current.page?.url?.absoluteString ?? ""])
        default:
            throw AISourceBridgeError.notSupported
        }
    }

    private func selection(_ id: String, _ module: ModuleID, _ title: String, detail: String = "",
                           body: String, date: Date? = nil, metadata: [String: String] = [:],
                           reference: SearchHit? = nil) -> AIContextItem {
        AIContextItem(id: id, module: module, title: title, detail: detail,
                      body: String(body.trimmingCharacters(in: .whitespacesAndNewlines).prefix(module == .reader || module == .weather ? 6000 : 4000)),
                      date: date, metadata: metadata, reference: reference)
    }

    private func allowedOutsideAccounts(_ access: AIReadAccess) -> Set<UUID> {
        Set(mail.current.mailbox.outsideAccounts.map(\.id).filter { access.allows(.outsideMailbox($0)) })
    }

    private func allowsMail(_ message: MailMessage, accounts: Set<UUID>) -> Bool {
        guard let account = message.outsideAccount else { return true }
        return accounts.contains(account.id)
    }

    private func allowsTask(_ task: TaskItem, access: AIReadAccess, linkedMailboxes: Set<UUID>) -> Bool {
        task.isAvailableToAsk && access.allowsTaskMailOrigins(task.mailOrigins, linkedMailboxes: linkedMailboxes)
    }

    private func taskMailboxes(_ access: AIReadAccess) -> Set<UUID> {
        guard access.canReadMailLinkedTasks else { return [] }
        return Set(mail.current.mailbox.outsideAccounts.map(\.id))
    }

    private func scopedMailbox(_ accounts: Set<UUID>) -> Mailbox {
        var mailbox = mail.current.mailbox
        // Filter before grouping and search, including older messages in an otherwise allowed thread.
        mailbox.messages = mailbox.messages.filter { allowsMail($0, accounts: accounts) }
        return mailbox
    }

    private static let appleHealthToday = "apple-health-today"

    private func appleHealthSelection(_ access: AIReadAccess) async throws -> AIContextItem? {
        guard access.allows(.appleHealth), let day = try await health.appleHealthDayForAsk() else { return nil }
        try Task.checkCancellation()
        let chosen = health.chosen
        var metrics: [String] = []
        if chosen.contains(.steps), let steps = day.steps { metrics.append("Steps today: \(steps.formatted())") }
        if chosen.contains(.activeEnergy), let energy = day.activeKilocalories {
            metrics.append("Active energy today: \(energy.formatted(.number.precision(.fractionLength(0)))) kcal")
        }
        if chosen.contains(.sleep), let sleep = day.sleep {
            metrics.append("Last night's sleep: \((sleep.asleep / 3600).formatted(.number.precision(.fractionLength(1)))) hours")
        }
        if chosen.contains(.restingHeartRate), let rate = day.restingHeartRate { metrics.append("Resting heart rate: \(rate) bpm") }
        if chosen.contains(.bodyWeight), let weight = day.kilograms {
            metrics.append("Latest body weight: \(weight.formatted(.number.precision(.fractionLength(1)))) kg")
        }
        guard !metrics.isEmpty else { return nil }
        return AIContextItem(id: Self.appleHealthToday, module: .health, title: "Apple Health",
                             body: metrics.joined(separator: "\n"), date: day.date, isEphemeral: true)
    }

    private func forecastSelection(_ shown: WeatherModel.Shown) -> AIContextItem? {
        guard let forecast = weather.forecast(for: shown) else { return nil }
        let units = weather.units
        let now = forecast.now
        let observed = forecast.fetchedAt.formatted(date: .abbreviated, time: .shortened)
        let symbol = units.temperature.symbol
        let body = "\(now.condition.name), \(units.degrees(now.temperature))\(symbol), feels like \(units.degrees(now.feelsLike))\(symbol). "
            + "Wind \(units.wind(now.windSpeed, from: now.windDirection)), humidity \(now.humidity.formatted())%. "
            + "Forecast fetched \(observed). Place time zone \(forecast.timeZone)."
        let day = Date.FormatStyle(date: .abbreviated, time: .omitted, timeZone: forecast.zone)
        let hour = Date.FormatStyle(date: .abbreviated, time: .shortened, timeZone: forecast.zone)
        let alerts = forecast.alerts.map { "Alert: \($0.event) · \($0.headline) · \($0.details.prefix(300))" }
        let days = forecast.days.prefix(10).map {
            "\($0.date.formatted(day)) \($0.condition.name) \(units.temp($0.low))–\(units.temp($0.high)) rain \($0.chance.formatted())%"
        }
        let hours = forecast.hours.filter { $0.time >= forecast.fetchedAt }.prefix(48).map {
            "\($0.time.formatted(hour)) \($0.condition.name) \(units.temp($0.temperature)) rain \($0.chance.formatted())%"
        }
        return selection(shown.key, .weather, shown.name, body: ([body] + alerts + days + hours).joined(separator: "\n"), date: forecast.fetchedAt,
                         reference: shown.place.map { SearchHit(module: .weather, itemID: $0.id.uuidString, title: shown.name) })
    }

    private func hikeSelection(_ hike: Hike) -> AIContextItem {
        let body = "\(hiking.units.distance(hike.metres)) walked · \(hiking.units.climb(hike.climb)) of climb · \(HikeUnits.shortDuration(hike.seconds)) moving"
        return selection(hike.id.uuidString, .hiking, hike.title, body: body, date: hike.startedAt)
    }

    private func trackSelection(_ track: MusicTrack) -> AIContextItem {
        let duration = track.duration > 0 ? "Duration \(track.formattedDuration)" : ""
        let body = [track.title, track.artist, track.album, duration].filter { !$0.isEmpty }.joined(separator: " · ")
        return selection(track.id.uuidString, .player, track.title, body: body, date: track.addedAt)
    }

    private func newsSelection(_ article: NewsArticle, id: String) -> AIContextItem {
        selection(id, .news, article.title, detail: article.source,
                  body: article.summary.isEmpty ? "Published by \(article.source)." : article.summary, date: article.date)
    }

    private func postSelection(_ post: SocialPost, replies: [SocialComment] = []) -> AIContextItem {
        let thread = replies.prefix(30).map { "@\($0.author): \($0.body.prefix(400))" }
        let text = post.body.isEmpty ? post.headline : post.body
        return selection(post.id.uuidString, .social, String(post.headline.prefix(120)),
                         detail: [post.displayName, social()?.feedsForAsk(post) ?? ""].joined(separator: " · "),
                         body: ([text] + thread).joined(separator: "\n"), date: post.date)
    }

    private func mailSelection(_ message: MailMessage, id: String, title: String, messages: [MailMessage]) -> AIContextItem {
        let account = message.outsideAccount?.address ?? mail.current.mailbox.address
        let reply = MailDraft.reply(to: message, me: account)
        let email = reply.to.count == 1 ? reply.to[0].address : ""
        let unread = messages.filter { $0.marks.isUnread }.count
        let lines = messages.reversed().prefix(12).map { item in
            let files = item.attachments.map { "\($0.name) (\($0.mimeType), \($0.size) bytes)" }
            let header = "\(item.marks.isUnread ? "Unread" : "Read") · \(item.from.displayName) <\(item.from.address)> · \(item.date.formatted())"
            let text = item.isUnreadable ? "" : String(item.body.text.prefix(messages.count == 1 ? 3500 : 700))
            return ([header] + files + [text]).joined(separator: "\n")
        }
        let metadata = ["sender": message.from.displayName, "email": email, "mailbox": account,
                        "accountID": message.outsideAccount?.id.uuidString ?? "totality",
                        "messageID": message.id.uuidString, "threadID": message.conversationID.uuidString,
                        "unread": String(unread), "subject": reply.subject]
        return selection(id, .mail, title, detail: "\(message.from.displayName) · \(account) · \(unread) unread",
                         body: lines.joined(separator: "\n\n"), date: message.date, metadata: metadata,
                         reference: SearchHit(module: .mail, itemID: id, title: title))
    }

    private func contactSelection(_ card: ContactCard) -> AIContextItem {
        let birthday = card.birthday.map { "\($0.month)/\($0.day)" + ($0.year.map { "/\($0)" } ?? "") }
        var lines = [card.company, card.nickname, card.handle ?? "", birthday.map { "Birthday \($0)" } ?? ""]
        lines += (card.emails + card.phones).map { "\($0.label) \($0.value)" }
        lines += card.addresses.map { "\($0.label) \($0.oneLine)" }
        lines.append(card.notes)
        return selection(card.id.uuidString, .contacts, card.shownName,
                         detail: card.emails.first?.value ?? card.phones.first?.value ?? "",
                         body: lines.filter { !$0.isEmpty }.joined(separator: "\n"),
                         reference: SearchHit(module: .contacts, itemID: card.id.uuidString, title: card.shownName))
    }

    private func photoSelection(_ item: PhotoItem, in model: PhotosModel) -> AIContextItem {
        let photo = item.details
        let albums = model.albums.filter { photo.albumIDs.contains($0.id) }.map(\.name)
        let kind = photo.isVideo ? "Video" : photo.isLive ? "Live Photo" : "Photo"
        let title = photo.caption?.isEmpty == false ? photo.caption ?? kind : kind
        let detail = "\(kind) · \(photo.date.formatted()) · \(albums.joined(separator: ", "))"
        return selection(item.id.uuidString, .photos, title, detail: detail,
                         body: "\(detail) · \(photo.type) · \(photo.width) × \(photo.height)", date: photo.date,
                         reference: SearchHit(module: .photos, itemID: item.id.uuidString, title: title))
    }

    private func trailSelection(_ trail: Trail) -> AIContextItem {
        let points = trail.points
        let route = [points.first, points.last].compactMap { $0 }.map { "\($0.latitude), \($0.longitude)" }
        let details = [hiking.isSaved(trail) ? "Saved" : "Nearby", trail.kind, trail.difficulty.name,
                       hiking.units.distance(trail.metres), trail.climb.map { hiking.units.climb($0) + " climb" },
                       trail.surface, route.joined(separator: " → ")].compactMap { $0 }
        return selection(trail.id, .hiking, trail.name, body: details.joined(separator: " · "), date: trail.savedAt)
    }

    private func healthItems(id: String? = nil, limit: Int) -> [AIContextItem] {
        guard health.phase == .ready else { return [] }
        var items: [AIContextItem] = []
        func include(_ key: String) -> Bool { items.count < limit && (id == nil || id == key) }
        if include("goals") {
            let goals = health.goals
            let intake = health.intake
            items.append(selection("goals", .health, "Daily goals and food progress",
                body: "Today \(intake.kilocalories)/\(goals.kilocalories) kcal, protein \(intake.protein)/\(goals.protein) g, carbs \(intake.carbs)/\(goals.carbs) g, fat \(intake.fat)/\(goals.fat) g. Step goal \(goals.steps)."))
        }
        let routines = health.routines
        let workouts = health.contents.workouts
        let foods = health.contents.days.values.flatMap(\.entries).sorted { $0.loggedAt > $1.loggedAt }
        for index in 0..<max(routines.count, workouts.count, foods.count) {
            if items.count >= limit { break }
            if routines.indices.contains(index), include(routines[index].id.uuidString) {
                let routine = routines[index]
                items.append(selection(routine.id.uuidString, .health, routine.name, detail: "Routine",
                                       body: routine.exerciseIDs.map { health.exerciseName($0) }.joined(separator: ", "), date: routine.updatedAt))
            }
            if workouts.indices.contains(index), include(workouts[index].id.uuidString) {
                let workout = workouts[index]
                items.append(selection(workout.id.uuidString, .health, workout.title, detail: "Workout",
                                       body: health.summary(of: workout), date: workout.startedAt))
            }
            if foods.indices.contains(index), include(foods[index].id.uuidString) {
                let food = foods[index]
                items.append(selection(food.id.uuidString, .health, food.food.name, detail: food.meal.name,
                                       body: "\(food.amountText) · \(food.nutrients.kilocalories) kcal · \(food.nutrients.protein) g protein", date: food.loggedAt))
            }
        }
        return items
    }

    func calendarEvents(in window: DateInterval, access: AIReadAccess) async throws -> [AIContextItem] {
        guard access.allowsListing(.calendar), !busySources.isEmpty else { throw AISourceBridgeError.notSupported }
        var result: [AIContextItem] = []
        for source in busySources {
            guard let times = await source.busyTimes(from: window.start, to: window.end) else {
                throw AISourceBridgeError.unavailable("Calendar couldn’t check the whole window.")
            }
            try Task.checkCancellation()
            for time in times {
                result.append(AIContextItem(id: "busy-\(result.count)", module: .calendar, title: "Busy", date: time.start,
                                            metadata: ["end": String(time.end.timeIntervalSince1970)]))
            }
        }
        return result
    }

    func fetchItems(for module: ModuleID, limit: Int, access: AIReadAccess) async throws -> [AIContextItem] {
        guard access.allowsListing(module), !Task.isCancelled, limit > 0 else { return [] }
        switch module {
        case .calendar:
            // Every calendar the person sees (Totality, Google and device), today and the next two weeks.
            // Before 2026-12-13 this read only Totality's own events, so Ask found nothing to summarize.
            let display = calendar.display
            var seen = Set<String>()
            var entries: [CalendarEntry] = []
            let now = Date()
            for offset in 0..<14 {
                for entry in calendar.entries(on: calendar.today.adding(days: offset, in: display)) {
                    if case .linked = entry.source { continue }
                    // Finished events don't take a place from the days ahead.
                    if !entry.isAllDay, entry.end < now { continue }
                    guard entry.isAvailableToAsk, seen.insert(entry.id).inserted else { continue }
                    entries.append(entry)
                }
                if entries.count >= limit { break }
            }
            return entries.prefix(limit).map { entry in
                let style = Date.FormatStyle(date: .abbreviated, time: entry.isAllDay ? .omitted : .shortened,
                                             calendar: display, timeZone: display.timeZone).weekday(.abbreviated)
                // An all-day Google event starts at midnight UTC, which reads as the day before here.
                let first = entry.dayBounds(in: display).first.start(in: display)
                let when = entry.isAllDay ? "\(first.formatted(style)) · All day" : entry.start.formatted(style)
                var metadata = ["end": String(entry.end.timeIntervalSince1970)]
                // Only the person's own single events can be moved or deleted by Ask; the rest are fixed.
                if case .own(let occurrence) = entry.source, occurrence.event.repeatRule == nil {
                    metadata["eventID"] = occurrence.event.id.uuidString
                } else {
                    metadata["repeats"] = "1"
                }
                return AIContextItem(
                    id: entry.id,
                    module: .calendar,
                    title: entry.title,
                    detail: entry.location.isEmpty ? when : "\(when) · \(entry.location)",
                    body: entry.notes,
                    date: entry.isAllDay ? first : entry.start,
                    metadata: metadata
                )
            }
        case .mail:
            guard mail.current.phase == .ready else { return [] }
            let mailbox = scopedMailbox(allowedOutsideAccounts(access))
            return mailbox.searchableConversations().prefix(limit).map {
                mailSelection($0.latest, id: $0.id.uuidString, title: $0.subject, messages: $0.messages)
            }
        case .tasks:
            let linkedMailboxes = taskMailboxes(access)
            return tasks.tasks.lazy.filter {
                $0.completedAt == nil && self.allowsTask($0, access: access, linkedMailboxes: linkedMailboxes)
            }.prefix(limit).map { task in
                let whenText = task.deadline.map { "\($0.month)/\($0.day)" }
                    ?? task.when.map { "\($0.month)/\($0.day)" }
                    ?? "Open"
                return AIContextItem(
                    id: task.id.uuidString,
                    module: .tasks,
                    title: task.title,
                    detail: whenText,
                    body: task.notes,
                    date: (task.deadline ?? task.when)?.start(in: .current),
                    reference: SearchHit(module: .tasks, itemID: task.id.uuidString, title: task.title)
                )
            }
        case .reader:
            var items = reader.items.filter { ($0.kind == .file || $0.kind == .note) && $0.journal == nil }
            if access.allows(.journal) {
                items.append(contentsOf: reader.journal.entries)
                items.append(contentsOf: reader.journal.notes.values.joined())
                items.sort { $0.updatedAt > $1.updatedAt }
            }
            var result: [AIContextItem] = []
            for item in items.prefix(limit) {
                try Task.checkCancellation()
                let id = item.id.uuidString
                if item.kind == .journal {
                    guard access.allows(.journal),
                          let body = try? await reader.journalText(of: item.id), !body.isEmpty else { continue }
                    result.append(selection(id, module, item.displayTitle, detail: item.typeName, body: body, date: item.updatedAt))
                } else {
                    let excerpt = (try? await reader.askExcerpt(of: item)) ?? ""
                    result.append(selection(id, module, item.displayTitle, detail: item.typeName, body: excerpt, date: item.updatedAt,
                                            reference: SearchHit(module: module, itemID: id, title: item.displayTitle)))
                }
            }
            return result
        case .health:
            var result = healthItems(limit: limit)
            if let apple = try? await appleHealthSelection(access) { result.insert(apple, at: 0) }
            return Array(result.prefix(limit))
        case .weather:
            return weather.shown.prefix(limit).compactMap(forecastSelection)
        case .messages:
            guard messages.phase == .ready else { return [] }
            return messages.chats.prefix(limit).map { chat in
                let lines = messages.recentForAsk(chat).reversed().map { message in
                    "\(message.time.formatted()) · \(messages.people.name(ofMatrixID: message.sender)): \((message.copyableText ?? "").prefix(600))"
                }
                let preview = chat.lastOnce == nil ? chat.lastMessage ?? "" : ""
                return selection(chat.id, .messages, chat.title, detail: "\(chat.unread) unread",
                                 body: lines.isEmpty ? preview : lines.joined(separator: "\n"), date: chat.lastActivity,
                                 metadata: ["unread": String(chat.unread)],
                                 reference: SearchHit(module: .messages, itemID: chat.id, title: chat.title))
            }
        case .contacts:
            return contacts.cards.prefix(limit).map(contactSelection)
        case .hiking:
            let saved = Set(hiking.saved.map(\.id))
            let trails = hiking.saved + hiking.nearby.filter { !saved.contains($0.id) }
            var items: [AIContextItem] = []
            for index in 0..<max(hiking.hikes.count, trails.count) {
                if items.count >= limit { break }
                if hiking.hikes.indices.contains(index) { items.append(hikeSelection(hiking.hikes[index])) }
                if items.count < limit, trails.indices.contains(index) { items.append(trailSelection(trails[index])) }
            }
            return items
        case .player:
            return music.catalog.tracks.prefix(limit).map(trackSelection)
        case .news:
            return news.headlinesForAsk(limit: limit).map { newsSelection($0, id: news.reference($0).id.uuidString) }
        case .social:
            return social()?.headlinesForAsk(limit: limit).map { postSelection($0) } ?? []
        case .web:
            guard !web.current.isPrivate else { return [] }
            return web.bookmarks.prefix(limit).map {
                selection($0.id.uuidString, .web, $0.displayTitle, detail: $0.url.host() ?? "", body: "")
            }
        case .clock:
            guard clock.phase == .ready else { return [] }
            // Names, not only counts, so Ask can answer "which cities do I have?" (walkthrough 2026-12-13
            // said "no saved cities" next to Denver and New York).
            let cities = clock.items.shownCities.map(\.name)
            let alarms = clock.alarms.map { alarm in
                let time = String(format: "%d:%02d", alarm.hour, alarm.minute)
                let label = alarm.label.isEmpty ? "" : " \(alarm.label)"
                return "\(time)\(label) (\(alarm.isOn ? "on" : "off"))"
            }
            let body = [
                "World clock cities: " + (cities.isEmpty ? "none" : cities.joined(separator: ", ")),
                "Alarms: " + (alarms.isEmpty ? "none" : alarms.joined(separator: "; ")),
                "Running timers: \(clock.timers.count)",
            ].joined(separator: "\n")
            return [
                selection("clock-summary", .clock, "Clock summary",
                          detail: "\(clock.alarms.count) alarms, \(clock.timers.count) running timers, \(cities.count) world clock cities",
                          body: body)
            ]
        case .photos:
            let model = photos()
            guard model.phase == .ready else { return [] }
            return model.items(in: .library).prefix(limit).map { photoSelection($0, in: model) }
        case .calls:
            guard contacts.phase == .ready else { return [] }
            return contacts.calls.sorted { $0.startedAt > $1.startedAt }.prefix(limit).map { call in
                selection(call.id.uuidString, .calls, call.name, detail: call.direction.rawValue,
                          body: "\(call.startedAt.formatted()) · \(call.direction.rawValue)", date: call.startedAt)
            }
        default:
            return []
        }
    }

    func execute(_ action: AIProposedAction, editedBody: String?) async throws -> String {
        try await perform(action, editedBody: editedBody).result
    }

    func perform(_ action: AIProposedAction, editedBody: String?) async throws -> AIExecution {
        let body = (editedBody ?? action.body).trimmingCharacters(in: .whitespacesAndNewlines)
        guard action.status == .pending, action.isValid(body: body) else {
            throw AISourceBridgeError.failed("This draft is incomplete or has an invalid destination.")
        }
        switch action.kind {
        case .replyEmail, .newEmail:
            let recipient = action.recipientEmail
            let subject = action.metadata["subject"] ?? action.subtitle ?? "Reply"
            let draft = MailDraft(to: [MailAddress(address: recipient)], subject: subject, body: body)
            _ = try await mail.current.send(draft)
            return AIExecution(result: "Approved · sent")
        case .sendMessage:
            if let problem = await messages.sendForAsk(body, to: action.metadata["chat"] ?? "") {
                throw AISourceBridgeError.failed(problem)
            }
            return AIExecution(result: "Approved · sent")
        case .createTask:
            // Quick add would read words like "tomorrow" or "#tag" in the title, so the day Ask resolved is set after.
            let created = await tasks.add(body.replacingOccurrences(of: "\n", with: " "), in: .inbox)
            guard let task = created.first else { throw AISourceBridgeError.failed("Tasks couldn't add that right now.") }
            if let when = action.metadata["when"].flatMap(Double.init) {
                await tasks.schedule(task.id, .day(TaskDay(Date(timeIntervalSince1970: when), in: .current), evening: false))
            }
            return AIExecution(result: "Approved · added", undo: ["created": task.id.uuidString])
        case .completeTask, .rescheduleTask:
            guard let id = action.metadata["itemID"].flatMap(UUID.init),
                  let task = tasks.tasks.first(where: { $0.id == id }), task.isAvailableToAsk else {
                throw AISourceBridgeError.failed("That task isn't available anymore.")
            }
            if action.kind == .completeTask {
                guard task.completedAt == nil else { return AIExecution(result: "Already done") }
                await tasks.complete([id])
                return AIExecution(result: "Approved · done", undo: ["completed": id.uuidString])
            }
            guard let when = action.metadata["when"].flatMap(Double.init) else {
                throw AISourceBridgeError.failed("This draft is incomplete.")
            }
            let snapshot = (try? JSONEncoder().encode(task)).flatMap { String(data: $0, encoding: .utf8) }
            await tasks.schedule(id, .day(TaskDay(Date(timeIntervalSince1970: when), in: .current), evening: false))
            return AIExecution(result: "Approved · rescheduled", undo: snapshot.map { ["task": $0] })
        case .createCalendarEvent:
            let start = action.metadata["when"].flatMap(Double.init).map { Date(timeIntervalSince1970: $0) }
                ?? Date().addingTimeInterval(3600)
            guard let id = await calendar.createForAsk(title: body, start: start) else {
                throw AISourceBridgeError.failed("Calendar couldn't add that event right now.")
            }
            return AIExecution(result: "Approved · scheduled", undo: ["created": id.uuidString])
        case .moveCalendarEvent:
            guard let id = action.metadata["itemID"].flatMap(UUID.init),
                  let when = action.metadata["when"].flatMap(Double.init) else {
                throw AISourceBridgeError.failed("This draft is incomplete.")
            }
            let expected = action.metadata["from"].flatMap(Double.init).map { Date(timeIntervalSince1970: $0) }
            guard let old = await calendar.moveForAsk(id, to: Date(timeIntervalSince1970: when), expecting: expected) else {
                throw AISourceBridgeError.failed("That event changed or can't be moved here. Repeating events and invites change in Calendar.")
            }
            return AIExecution(result: "Approved · moved",
                               undo: ["event": id.uuidString, "from": String(old.timeIntervalSince1970), "to": String(when)])
        case .deleteCalendarEvent:
            guard let id = action.metadata["itemID"].flatMap(UUID.init), await calendar.deleteForAsk(id) else {
                throw AISourceBridgeError.failed("Calendar couldn't delete that event. Repeating events and invites change in Calendar.")
            }
            return AIExecution(result: "Approved · deleted")
        case .saveReaderNote:
            guard let note = await reader.newNote(title: action.metadata["title"] ?? "Note", body: body) else {
                throw AISourceBridgeError.failed("Reader couldn't save that note right now.")
            }
            return AIExecution(result: "Approved · saved", undo: ["created": note.id.uuidString])
        case .setAlarm:
            guard let when = action.metadata["when"].flatMap(Double.init) else {
                throw AISourceBridgeError.failed("This alarm is incomplete.")
            }
            do {
                let made = try await clock.make(AlarmDraft(label: body.isEmpty ? "Alarm" : body, fireDate: Date(timeIntervalSince1970: when)))
                return AIExecution(result: made.isRealAlarm ? "Approved · alarm set" : "Approved · set as a notification",
                                   undo: ["alarm": made.id.uuidString])
            } catch {
                throw AISourceBridgeError.failed("Clock couldn't set that alarm. Check Clock's alarm permission.")
            }
        case .startTimer:
            guard let seconds = action.metadata["seconds"].flatMap(Int.init) else {
                throw AISourceBridgeError.failed("This timer is incomplete.")
            }
            let before = Set(clock.timers.map(\.id))
            await clock.startTimer(seconds: seconds, label: body.isEmpty ? "Timer" : body)
            guard let started = clock.timers.first(where: { !before.contains($0.id) }) else {
                throw AISourceBridgeError.failed("Clock couldn't start that timer.")
            }
            return AIExecution(result: "Approved · started", undo: ["timer": started.id.uuidString])
        case .queueTrack:
            guard let id = action.metadata["itemID"].flatMap(UUID.init), music.playNextForAsk(id) else {
                throw AISourceBridgeError.failed("That track isn't in your Music library anymore.")
            }
            return AIExecution(result: "Approved · playing next", undo: ["track": id.uuidString])
        case .draftPost:
            guard let audience = action.metadata["audience"].flatMap(Audience.init(rawValue:)), let social = social() else {
                throw AISourceBridgeError.failed("Social isn't available right now.")
            }
            guard await social.publish(audience, title: "", body: body) else {
                throw AISourceBridgeError.failed(social.notice ?? "Social couldn't post that right now.")
            }
            return AIExecution(result: "Approved · posted")
        case .scheduleReview, .watchReply:
            // Ask keeps these itself; they never reach a module.
            throw AISourceBridgeError.notSupported
        }
    }

    func webSearch(_ query: String) async throws -> [AIContextItem] {
        do {
            return try await web.searchForAsk(query).prefix(6).map { result in
                AIContextItem(id: result.url.absoluteString, module: .web, title: result.title, detail: result.site,
                              body: result.snippet, metadata: ["url": result.url.absoluteString])
            }
        } catch {
            throw AISourceBridgeError.failed("Web search isn't available right now. Nothing else was sent.")
        }
    }

    func replied(inThread threadID: String, from email: String, since: Date, access: AIReadAccess) async -> Bool? {
        guard access.allowsListing(.mail), mail.current.phase == .ready, let id = UUID(uuidString: threadID) else { return nil }
        let mailbox = scopedMailbox(allowedOutsideAccounts(access))
        guard let thread = mail.current.conversationsForAsk(in: mailbox).first(where: { $0.id == id }) else { return nil }
        let sender = email.lowercased()
        return thread.messages.contains { $0.from.address.lowercased() == sender && $0.date > since }
    }

    func undo(_ action: AIProposedAction, info: [String: String]) async throws {
        switch action.kind {
        case .createTask:
            guard let id = info["created"].flatMap(UUID.init) else { throw AISourceBridgeError.notSupported }
            await tasks.delete(id)
        case .completeTask:
            guard let id = info["completed"].flatMap(UUID.init) else { throw AISourceBridgeError.notSupported }
            if tasks.tasks.first(where: { $0.id == id })?.isCompleted == true { await tasks.toggle(id) }
        case .rescheduleTask:
            guard let data = info["task"]?.data(using: .utf8), let old = try? JSONDecoder().decode(TaskItem.self, from: data),
                  await tasks.change(old.id, { task in
                      task.when = old.when
                      task.isEvening = old.isEvening
                      task.time = old.time
                      task.place = old.place
                  }) else { throw AISourceBridgeError.failed("Tasks couldn't put that back.") }
        case .createCalendarEvent:
            guard let id = info["created"].flatMap(UUID.init), await calendar.deleteForAsk(id) else {
                throw AISourceBridgeError.failed("Calendar couldn't remove that event.")
            }
        case .moveCalendarEvent:
            guard let id = info["event"].flatMap(UUID.init), let from = info["from"].flatMap(Double.init),
                  let to = info["to"].flatMap(Double.init),
                  await calendar.moveForAsk(id, to: Date(timeIntervalSince1970: from), expecting: Date(timeIntervalSince1970: to)) != nil
            else { throw AISourceBridgeError.failed("Calendar couldn't move that event back.") }
        case .saveReaderNote:
            guard let id = info["created"].flatMap(UUID.init), let note = reader.items.first(where: { $0.id == id }) else {
                throw AISourceBridgeError.failed("Reader couldn't remove that note.")
            }
            await reader.delete(note)
        case .setAlarm:
            guard let id = info["alarm"].flatMap(UUID.init) else { throw AISourceBridgeError.notSupported }
            await clock.deleteAlarm(id)
        case .startTimer:
            guard let id = info["timer"].flatMap(UUID.init) else { throw AISourceBridgeError.notSupported }
            await clock.cancel(id)
        case .queueTrack:
            guard let id = info["track"].flatMap(UUID.init) else { throw AISourceBridgeError.notSupported }
            music.unqueueForAsk(id)
        case .replyEmail, .newEmail, .sendMessage, .deleteCalendarEvent, .draftPost, .scheduleReview, .watchReply:
            throw AISourceBridgeError.notSupported
        }
    }
}
