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
import UIKit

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

    var defaultMailbox: String? {
        mail.current.phase == .ready ? mail.current.mailbox.address : nil
    }

    var outsideMailboxes: [AIOutsideMailbox] {
        mail.current.mailbox.outsideAccounts.map {
            AIOutsideMailbox(id: $0.id, label: "\($0.provider.name) · \($0.address)")
        }
    }

    func canOpen(_ hit: SearchHit, access: AIReadAccess) -> Bool {
        guard access.allowsListing(hit.module) else { return false }
        let id = UUID(uuidString: hit.itemID)
        switch hit.module {
        case .messages: return messages.phase == .ready && messages.chats.contains { !$0.isRequest && $0.id == hit.itemID }
        case .contacts: return contacts.phase == .ready && contacts.cards.contains { $0.id == id }
        case .tasks:
            guard let task = tasks.tasks.first(where: { $0.id == id }) else { return false }
            return allowsTask(task, access: access, linkedMailboxes: taskMailboxes(access))
        case .mail:
            guard mail.current.phase == .ready else { return false }
            let accounts = allowedOutsideAccounts(access)
            if let ref = MailMessageReference(itemID: hit.itemID), let message = mail.current.messageForAsk(ref) {
                return allowsMail(message, accounts: accounts) && !message.isUnreadable
            }
            return scopedMailbox(accounts).searchableConversations().contains { $0.id == id }
        case .calendar:
            guard let entry = calendar.entryForAsk(hit.itemID) else { return false }
            return entry.isAvailableToAsk && allowsOnCalendar(entry)
        case .reader: return reader.items.contains { $0.id == id && $0.journal == nil && $0.kind != .journal }
        case .photos: return photos().items(in: .library).contains { $0.id == id }
        case .weather: return weather.shown.contains { $0.place?.id == id }
        default: return false
        }
    }

    func fetchItem(_ target: AIAskContext, access: AIReadAccess) async throws -> AIContextItem? {
        guard access.allowsItem(target), !Task.isCancelled else { return nil }
        let module = target.module
        let id = target.id
        let uuid = UUID(uuidString: id)
        switch module {
        case .calendar:
            guard let entry = calendar.entryForAsk(id), entry.isAvailableToAsk, allowsOnCalendar(entry) else { return nil }
            let start = entry.start.formatted(date: .abbreviated, time: entry.isAllDay ? .omitted : .shortened)
            let end = entry.end.formatted(date: .abbreviated, time: entry.isAllDay ? .omitted : .shortened)
            let details = [entry.isAllDay ? "All day" : "", "\(start) – \(end)", entry.location, entry.notes]
            // Ask may only move or delete the person's own single events; others are marked fixed.
            var metadata = ["repeats": "1"]
            if case .own(let occurrence) = entry.source, occurrence.event.repeatRule == nil {
                metadata = ["eventID": occurrence.event.id.uuidString, "end": String(entry.end.timeIntervalSince1970),
                            "revision": String(occurrence.event.updatedAt.timeIntervalSince1970)]
                if occurrence.event.hasGuests { metadata["guests"] = "1" }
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
                return mailSelection(message, id: id, title: message.subject, messages: [message], access: access)
            }
            guard access.allowsListing(.mail), let uuid,
                  let thread = scopedMailbox(allowedAccounts).searchableConversations().first(where: { $0.id == uuid }) else { return nil }
            return mailSelection(thread.latest, id: id, title: thread.subject, messages: thread.messages, access: access)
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
            return selection(id, module, task.title, body: details.joined(separator: "\n"), metadata: taskSources(task),
                             reference: SearchHit(module: module, itemID: id, title: task.title))
        case .reader:
            if ReaderModel.isPassage(id) {
                // Picked words are all that goes. Once read, there is nothing here, never the whole file.
                guard let picked = reader.takePassage(id),
                      let item = reader.items.first(where: { $0.id == picked.item && $0.journal == nil && $0.kind != .journal })
                else { return nil }
                return selection(id, module, item.displayTitle, detail: item.typeName, body: picked.text, date: item.updatedAt,
                                 reference: SearchHit(module: module, itemID: item.id.uuidString, title: item.displayTitle))
            }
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
            return selection(id, module, item.displayTitle, detail: item.typeName, body: text, date: item.updatedAt, metadata: ["journal": "1"])
        case .health:
            if id == Self.appleHealthToday { return try await appleHealthSelection(access) }
            return healthItems(id: id, limit: 1).first
        case .weather:
            guard let shown = weather.shown.first(where: { $0.key == id }) else { return nil }
            guard let item = forecastSelection(shown, access: access) else {
                throw AISourceBridgeError.unavailable("The forecast for \(shown.name) hasn't loaded yet.")
            }
            return item
        case .messages:
            guard let chat = messages.chatForAsk(id), let message = chat.messageForAsk(id) else { return nil }
            guard message.decrypted else { throw AISourceBridgeError.unreadable }
            guard !message.viewOnce, !message.isOnceNotice, let body = message.copyableText else { throw AISourceBridgeError.notSupported }
            return selection(id, module, chat.title, detail: messages.people.name(ofMatrixID: message.sender),
                             body: body, date: message.time, metadata: ["chat": chat.chatID],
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
            var meta: [String: String] = [:]
            if !target.isEphemeral, !web.current.isPrivate,
               let address = (web.current.page?.url ?? web.current.address)?.absoluteString {
                meta["url"] = address
            }
            return selection(id, module, page.title.isEmpty ? "Web page" : page.title, body: page.body, metadata: meta)
        default:
            throw AISourceBridgeError.notSupported
        }
    }

    private func selection(_ id: String, _ module: ModuleID, _ title: String, detail: String = "",
                           body: String, date: Date? = nil, metadata: [String: String] = [:],
                           reference: SearchHit? = nil) -> AIContextItem {
        let limit = module == .reader || module == .weather ? 6000 : 4000
        var metadata = metadata
        if body.count > limit { metadata["partial"] = "1" }
        return AIContextItem(id: id, module: module, title: title, detail: detail,
                      body: String(body.trimmingCharacters(in: .whitespacesAndNewlines).prefix(limit)),
                      date: date, metadata: metadata, reference: reference)
    }

    private func allowedOutsideAccounts(_ access: AIReadAccess) -> Set<UUID> {
        Set(mail.current.mailbox.outsideAccounts.map(\.id).filter { access.allows(.outsideMailbox($0)) })
    }

    private func allowsMail(_ message: MailMessage, accounts: Set<UUID>) -> Bool {
        guard let account = message.outsideAccount else { return true }
        return accounts.contains(account.id)
    }

    /// A task shown on the calendar keeps its own rules: one copied from mail stays behind Mail's switches.
    private func allowsOnCalendar(_ entry: CalendarEntry) -> Bool {
        guard case .linked(let item) = entry.source, item.module == .tasks else { return true }
        guard let task = tasks.tasks.first(where: { $0.id.uuidString == item.id }) else { return false }
        return task.isAvailableToAsk && task.mailOrigins.isEmpty
    }

    private func taskSources(_ task: TaskItem) -> [String: String] {
        guard !task.mailOrigins.isEmpty else { return [:] }
        let accounts = task.mailOrigins.map { origin in
            if case .outsideMailbox(let id) = origin { return id.uuidString }
            return "totality"
        }
        return ["sourceAccounts": accounts.sorted().joined(separator: ",")]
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

    private func forecastSelection(_ shown: WeatherModel.Shown, access: AIReadAccess) -> AIContextItem? {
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
        let requested = access.requestedDay(now: Date(), calendar: forecast.calendar)
        let selected = forecast.days.prefix(10).first { candidate in
            requested.map { forecast.calendar.isDate(candidate.date, inSameDayAs: $0) } ?? false
        }
        let days = (selected.map { [$0] } ?? Array(forecast.days.prefix(10))).map {
            "\($0.date.formatted(day)) \($0.condition.name) \(units.temp($0.low))–\(units.temp($0.high)) rain \($0.chance.formatted())%"
        }
        let hourly = selected.map { forecast.hours(on: $0) } ?? forecast.hours.filter { $0.time >= forecast.fetchedAt }
        let hours = hourly.prefix(48).map {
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
                         detail: [post.byline, social()?.feedsForAsk(post) ?? ""].joined(separator: " · "),
                         body: ([text] + thread).joined(separator: "\n"), date: post.date, metadata: postFacts(post))
    }

    /// Who wrote a post and whether anyone can read it, so a reply names both truthfully.
    private func postFacts(_ post: SocialPost) -> [String: String] {
        ["author": post.author, "name": post.displayName, "public": post.audience == .everyone || post.bluesky != nil ? "1" : "0"]
    }

    private func mailSelection(_ message: MailMessage, id: String, title: String, messages: [MailMessage], access: AIReadAccess) -> AIContextItem {
        let account = message.outsideAccount?.address ?? mail.current.mailbox.address
        let reply = MailDraft.reply(to: message, me: account)
        let email = reply.to.count == 1 ? reply.to[0].address : ""
        let unread = messages.filter { $0.marks.isUnread }.count
        let ranked = access.ranked(Array(messages.reversed()), limit: messages.count) { item in
            item.attachments.map(\.name).joined(separator: " ") + " " + (item.isUnreadable ? "" : item.body.text)
        }
        let filesOnly = access.question.localizedCaseInsensitiveContains("attachment")
        let ordered = filesOnly ? ranked.filter { !$0.attachments.isEmpty } + ranked.filter { $0.attachments.isEmpty } : ranked
        let lines = ordered.prefix(12).map { item in
            let files = item.attachments.map { "\($0.name) (\($0.mimeType), \($0.size) bytes)" }
            let header = "\(item.marks.isUnread ? "Unread" : "Read") · \(item.from.displayName) <\(item.from.address)> · \(item.date.formatted())"
            let text = item.isUnreadable ? "" : String(item.body.text.prefix(messages.count == 1 ? 3500 : 700))
            return ([header] + files + [text]).joined(separator: "\n")
        }
        let accounts = Set(messages.map { $0.outsideAccount?.id.uuidString ?? "totality" })
        var metadata = ["sourceAccounts": accounts.sorted().joined(separator: ","), "sender": message.from.displayName, "senderEmail": message.from.address, "email": email, "mailbox": account,
                        "accountID": message.outsideAccount?.id.uuidString ?? "totality",
                        "messageID": message.id.uuidString, "threadID": message.conversationID.uuidString,
                        "unread": String(unread), "subject": reply.subject]
        if messages.count > 12 || messages.contains(where: { !$0.isUnreadable && $0.body.text.count > (messages.count == 1 ? 3500 : 700) }) {
            metadata["partial"] = "1"
        }
        return selection(id, .mail, title, detail: "\(message.from.displayName) · \(account) · \(unread) unread",
                         body: lines.joined(separator: "\n\n"), date: message.date, metadata: metadata,
                         reference: SearchHit(module: .mail, itemID: id, title: title))
    }

    private func phoneLines(_ card: ContactCard) -> String {
        card.phones.map { "\($0.label)\t\($0.value)" }.joined(separator: "\n")
    }

    private func contactSelection(_ card: ContactCard) -> AIContextItem {
        let birthday = card.birthday.map { "\($0.month)/\($0.day)" + ($0.year.map { "/\($0)" } ?? "") }
        var lines = [card.company, card.nickname, card.handle ?? "", birthday.map { "Birthday \($0)" } ?? ""]
        lines += (card.emails + card.phones).map { "\($0.label) \($0.value)" }
        lines += card.addresses.map { "\($0.label) \($0.oneLine)" }
        lines.append(card.notes)
        return selection(card.id.uuidString, .contacts, card.shownName,
                         detail: card.emails.first?.value ?? card.phones.first?.value ?? "",
                         body: lines.filter { !$0.isEmpty }.joined(separator: "\n"), metadata: ["phones": phoneLines(card)],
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
        guard calendar.phase == .ready else { throw AISourceBridgeError.unreadable }
        // CalendarModule supplies account and device busy times. Include the group overlay too,
        // without reading its titles, members or notes into Ask.
        var day = CalendarDay(window.start, in: calendar.display)
        while day.start(in: calendar.display) < window.end {
            for entry in calendar.entries(on: day) where !entry.isAllDay && entry.end > entry.start {
                guard case .linked = entry.source else { continue }
                result.append(AIContextItem(id: "busy-\(result.count)", module: .calendar, title: "Busy", date: entry.start,
                                            metadata: ["end": String(entry.end.timeIntervalSince1970)]))
            }
            day = day.adding(days: 1, in: calendar.display)
        }
        return result
    }

    func fetchItems(for module: ModuleID, limit: Int, access: AIReadAccess) async throws -> [AIContextItem] {
        guard access.allowsListing(module), !Task.isCancelled, limit > 0 else { return [] }
        let direct = access.directTools
        if !direct.isEmpty, let items = try directItems(for: module, tools: direct, access: access) { return items }
        switch module {
        case .calendar:
            guard calendar.phase == .ready else { throw AISourceBridgeError.unreadable }
            // Every calendar the person sees (Totality, Google and device), today and the next two weeks.
            // Before 2026-12-13 this read only Totality's own events, so Ask found nothing to summarize.
            let display = calendar.display
            var seen = Set<String>()
            var entries: [CalendarEntry] = []
            let now = Date()
            let requested = access.requestedDay(now: now, calendar: display)
            let week = access.question.localizedCaseInsensitiveContains("week")
            let weekStart = week ? display.dateInterval(of: .weekOfYear, for: requested ?? now)?.start : nil
            let firstDay = CalendarDay(weekStart ?? requested ?? now, in: display)
            let count = week ? 7 : requested == nil ? 14 : 1
            for offset in 0..<count {
                for entry in calendar.entries(on: firstDay.adding(days: offset, in: display)) {
                    if case .linked = entry.source { continue }
                    // Finished events don't take a place from the days ahead.
                    if requested == nil, !week, !entry.isAllDay, entry.end < now { continue }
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
                    metadata["revision"] = String(occurrence.event.updatedAt.timeIntervalSince1970)
                } else {
                    metadata["repeats"] = "1"
                }
                // Only a travel time the event's page already asked for. Nothing is asked from here.
                if !entry.isAllDay, !entry.location.isEmpty, let travel = MapTravelTime.shared.known(to: entry.location) {
                    metadata["travelSeconds"] = String(travel)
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
            guard mail.current.phase == .ready else { throw AISourceBridgeError.unreadable }
            let mailbox = scopedMailbox(allowedOutsideAccounts(access))
            let unread = access.question.localizedCaseInsensitiveContains("unread")
            let files = access.question.localizedCaseInsensitiveContains("attachment")
            // A follow-up deadline names the review, not the date of the email.
            let lower = access.question.lowercased()
            let day = lower.contains("repl") || lower.contains("remind") ? nil : access.requestedPastDay(now: Date(), calendar: .current)
            let threads = mailbox.searchableConversations().filter { thread in
                thread.messages.contains { message in
                    (!unread || message.marks.isUnread) && (!files || !message.attachments.isEmpty) &&
                        (day.map { Calendar.current.isDate(message.date, inSameDayAs: $0) } ?? true)
                }
            }
            return access.ranked(threads, limit: limit) { thread in
                thread.subject + " " + thread.messages.map { item in
                    let names = item.attachments.map(\.name).joined(separator: " ")
                    return "\(item.from.displayName) \(item.from.address) \(item.date.formatted()) \(names) \(item.isUnreadable ? "" : item.body.text)"
                }.joined(separator: " ")
            }.map { mailSelection($0.latest, id: $0.id.uuidString, title: $0.subject, messages: $0.messages, access: access) }
        case .tasks:
            let linkedMailboxes = taskMailboxes(access)
            guard tasks.phase == .ready else { throw AISourceBridgeError.unreadable }
            let eligible = tasks.tasks.filter {
                $0.completedAt == nil && self.allowsTask($0, access: access, linkedMailboxes: linkedMailboxes)
            }
            return access.ranked(eligible, limit: limit) { $0.title }.map { task in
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
                    metadata: taskSources(task),
                    reference: SearchHit(module: .tasks, itemID: task.id.uuidString, title: task.title)
                )
            }
        case .reader:
            guard reader.phase == .ready else { throw AISourceBridgeError.unreadable }
            var items = reader.items.filter { ($0.kind == .file || $0.kind == .note) && $0.journal == nil }
            if access.allows(.journal) {
                items.append(contentsOf: reader.journal.entries)
                items.append(contentsOf: reader.journal.notes.values.joined())
                items.sort { $0.updatedAt > $1.updatedAt }
            }
            let hasQuery = ReaderModel.askSearchQuery(access.question) != nil
            let hits = try await reader.askSearch(access.question, includeJournal: access.allows(.journal))
            let snippets = Dictionary(hits.map { ($0.id, $0.snippet ?? "") }, uniquingKeysWith: { first, _ in first })
            if hasQuery || !hits.isEmpty { items = items.filter { snippets[$0.id] != nil } }
            var result: [AIContextItem] = []
            for item in access.ranked(items, limit: limit, text: { $0.displayTitle }) {
                try Task.checkCancellation()
                let id = item.id.uuidString
                // A note written inside the journal is journal too, whatever kind it is.
                if item.kind == .journal || item.journal != nil {
                    guard access.allows(.journal),
                          let body = try? await reader.journalText(of: item.id), !body.isEmpty else { continue }
                    result.append(selection(id, module, item.displayTitle, detail: item.typeName, body: body, date: item.updatedAt, metadata: ["journal": "1"]))
                } else {
                    let passage = (try? await reader.askExcerpt(of: item)) ?? ""
                    let excerpt = [snippets[item.id] ?? "", passage].filter { !$0.isEmpty }.joined(separator: "\n")
                    result.append(selection(id, module, item.displayTitle, detail: item.typeName, body: excerpt, date: item.updatedAt,
                                            reference: SearchHit(module: module, itemID: id, title: item.displayTitle)))
                }
            }
            return access.ranked(result, limit: limit) { $0.title + " " + $0.body }
        case .health:
            guard health.phase == .ready else { throw AISourceBridgeError.unreadable }
            var result = healthItems(limit: limit)
            let nativeOnly = access.question.lowercased().firstMatch(of: /\b(workouts?|routines?|food|meals?|goals?|protein|calories)\b/) != nil
            if !nativeOnly || access.question.localizedCaseInsensitiveContains("Apple Health"),
               let apple = try await appleHealthSelection(access) { result.insert(apple, at: 0) }
            return access.ranked(result, limit: limit) { $0.title + " " + $0.detail + " " + $0.body }
        case .weather:
            let places = access.ranked(weather.shown, limit: limit) { $0.name }
            let forecasts = places.compactMap { forecastSelection($0, access: access) }
            if forecasts.isEmpty && !weather.shown.isEmpty { throw AISourceBridgeError.unreadable }
            return Array(forecasts.prefix(limit))
        case .messages:
            guard messages.phase == .ready else { throw AISourceBridgeError.unreadable }
            let unread = access.question.localizedCaseInsensitiveContains("unread")
            let chats = messages.chats.filter { !unread || $0.unread > 0 }
            return access.ranked(chats, limit: limit) { $0.title }.map { chat in
                let history = messages.recentForAsk(chat, unreadOnly: unread)
                let lines = history.reversed().map { message in
                    "\(message.time.formatted()) · \(messages.people.name(ofMatrixID: message.sender)): \((message.copyableText ?? "").prefix(600))"
                }
                let preview = unread ? "" : (MessagesModel.askPreview(chat) ?? "")
                let detail = unread && history.isEmpty ? "\(chat.unread) unread · Text unavailable" : "\(chat.unread) unread"
                return selection(chat.id, .messages, chat.title, detail: detail,
                                 body: lines.isEmpty ? preview : lines.joined(separator: "\n"), date: chat.lastActivity,
                                 metadata: ["unread": String(chat.unread)],
                                 reference: SearchHit(module: .messages, itemID: chat.id, title: chat.title))
            }
        case .contacts:
            return access.ranked(contacts.cards, limit: limit) { $0.shownName }.map(contactSelection)
        case .hiking:
            let saved = Set(hiking.saved.map(\.id))
            let available = hiking.saved + hiking.nearby.filter { !saved.contains($0.id) }
            let trails = access.ranked(available, limit: limit) { $0.name + (saved.contains($0.id) ? " saved" : " nearby") }
            var items: [AIContextItem] = []
            for index in 0..<max(hiking.hikes.count, trails.count) {
                if items.count >= limit { break }
                if hiking.hikes.indices.contains(index) { items.append(hikeSelection(hiking.hikes[index])) }
                if items.count < limit, trails.indices.contains(index) { items.append(trailSelection(trails[index])) }
            }
            return items
        case .player:
            return access.ranked(music.catalog.tracks, limit: limit) { $0.title + " " + $0.artist }.map(trackSelection)
        case .news:
            return news.headlinesForAsk(limit: limit).map { newsSelection($0, id: news.reference($0).id.uuidString) }
        case .social:
            guard let model = social() else { throw AISourceBridgeError.unreadable }
            return model.headlinesForAsk(limit: limit, question: access.question).map { postSelection($0) }
        case .web:
            guard !web.current.isPrivate else { return [] }
            return web.bookmarks.prefix(limit).map {
                selection($0.id.uuidString, .web, $0.displayTitle, detail: $0.url.host() ?? "", body: "")
            }
        case .clock:
            guard clock.phase == .ready else { throw AISourceBridgeError.unreadable }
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
            guard model.phase == .ready else { throw AISourceBridgeError.unreadable }
            let day = access.requestedPastDay(now: Date(), calendar: .current)
            let candidates = model.items(in: .library).filter { item in
                day.map { Calendar.current.isDate(item.date, inSameDayAs: $0) } ?? true
            }.map { photoSelection($0, in: model) }
            return access.ranked(candidates, limit: limit) { $0.title + " " + $0.body }
        case .calls:
            guard contacts.phase == .ready else { throw AISourceBridgeError.unreadable }
            let calls = contacts.calls.sorted { $0.startedAt > $1.startedAt }
            return access.ranked(calls, limit: limit) { $0.name }.map { call in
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

    func performGroupOrBookmark(_ action: AIProposedAction, editedBody: String?) async throws -> AIExecution {
        let body = (editedBody ?? action.body).trimmingCharacters(in: .whitespacesAndNewlines)
        guard action.status == .pending, action.isValid(body: body) else { throw AISourceBridgeError.notSupported }
        let group = action.metadata["group"] ?? ""
        let opened: Bool
        switch action.kind {
        case .findGroupTime:
            opened = groups()?.findGroupTime(group: group, people: action.metadata["people"] ?? "", when: body) == true
        case .requestGroupUpdate:
            opened = groups()?.requestGroupUpdate(group: group, person: action.metadata["person"] ?? "", text: body) == true
        case .askGroupSources:
            opened = groups()?.askGroupSources(group: group, question: body) == true
        case .saveBookmark:
            guard let url = action.metadata["url"].flatMap(URL.init(string:)),
                  let saved = try await web.saveBookmarkForAsk(title: body, url: url) else {
                throw AISourceBridgeError.failed("Check Web for an existing bookmark or a private tab.")
            }
            let snapshot = try JSONEncoder().encode(saved).base64EncodedString()
            let folder = saved.folder.isEmpty ? "Bookmarks" : saved.folder
            return AIExecution(result: "Approved · bookmarked in \(folder)", undo: ["bookmark": snapshot])
        default: throw AISourceBridgeError.notSupported
        }
        guard opened else { throw AISourceBridgeError.failed("Check the group name, members and Ask access in Groups.") }
        return AIExecution(result: "Opened for review in Groups")
    }

    func perform(_ action: AIProposedAction, editedBody: String?) async throws -> AIExecution {
        let body = (editedBody ?? action.body).trimmingCharacters(in: .whitespacesAndNewlines)
        guard action.status == .pending, action.isValid(body: body) else {
            throw AISourceBridgeError.failed("This draft is incomplete or has an invalid destination.")
        }
        switch action.kind {
        case .findGroupTime, .requestGroupUpdate, .askGroupSources, .saveBookmark:
            return try await performGroupOrBookmark(action, editedBody: body)
        case .replyEmail, .newEmail:
            let recipient = action.recipientEmail
            let subject = action.metadata["subject"] ?? action.subtitle ?? "Reply"
            if action.kind == .newEmail {
                guard let mailbox = defaultMailbox, !mailbox.isEmpty, mailbox == action.metadata["mailbox"] else {
                    throw AISourceBridgeError.failed("The sending mailbox changed. Review the draft again.")
                }
            }
            var draft = MailDraft(to: [MailAddress(address: recipient)], subject: subject, body: body)
            if action.kind == .replyEmail {
                guard let id = action.metadata["messageID"].flatMap(UUID.init),
                      let original = mail.current.messageForAsk(MailMessageReference(id: id)),
                      !original.isUnreadable, original.conversationID.uuidString == action.metadata["threadID"],
                      (original.outsideAccount?.id.uuidString ?? "totality") == action.metadata["accountID"],
                      let address = action.metadata["mailbox"],
                      address == (original.outsideAccount?.address ?? mail.current.mailbox.address),
                      original.outsideAccount.map({ account in
                          mail.current.mailbox.outsideAccounts.contains { $0.id == account.id && $0.address == address }
                      }) ?? true else { throw AISourceBridgeError.failed("Reopen the email and review the reply again.") }
                draft = MailDraft.reply(to: original, me: address)
                guard draft.to.count == 1, draft.to[0].address == recipient, draft.subject == subject else {
                    throw AISourceBridgeError.failed("The reply destination changed. Review the email again.")
                }
                draft.from = original.outsideAccount?.id
                draft.body = body
            }
            // "Sent" only when Mail took it. It answers, rather than throws, for an address it couldn't send to.
            let sent = try await mail.current.send(draft)
            return try AskSendReport.mail(sent.recipients.map { person -> (address: String, arrival: AskSendReport.Arrival) in
                let arrival: AskSendReport.Arrival = switch person.outcome {
                case .mayHaveSent: .maybe
                case .offline: .offline
                default: person.outcome.left ? .reached : .missed
                }
                return (person.address.address, arrival)
            })
        case .sendMessage:
            switch await messages.sendForAsk(body, to: action.metadata["chat"] ?? "") {
            case .sent: return AskSendReport.message(mayHaveSent: false)
            case .mayHaveSent: return AskSendReport.message(mayHaveSent: true)
            case .queued: return AIExecution(result: AskSendReport.waiting)
            case .failed(let problem): throw AISourceBridgeError.failed(problem)
            }
        case .moveTasks, .shareDoc, .sendPhotos, .replyPost, .playNow, .toggleAlarm, .callPerson, .logFood, .setHealthGoal:
            return try await performDirect(action, body: body)
        case .createTask:
            let scheduled = action.metadata["when"].flatMap(Double.init).map { TaskDay(Date(timeIntervalSince1970: $0), in: .current) }
            var list: TaskList?
            if let id = action.metadata["listID"] {
                list = tasks.lists.first { $0.id.uuidString == id }
                guard list != nil else { throw AISourceBridgeError.failed("That list isn't in Tasks anymore.") }
            }
            guard let task = await tasks.addTask(title: body, list: list?.id, scheduled: scheduled) else {
                throw AISourceBridgeError.failed("Tasks couldn't add that right now.")
            }
            return AIExecution(result: "Approved · added", undo: ["created": task.id.uuidString])
        case .completeTask, .rescheduleTask:
            guard let id = action.metadata["itemID"].flatMap(UUID.init),
                  let task = tasks.tasks.first(where: { $0.id == id }), task.isAvailableToAsk else {
                throw AISourceBridgeError.failed("That task isn't available anymore.")
            }
            guard task.title == body else { throw AISourceBridgeError.failed("That task changed. Ask again.") }
            if action.kind == .completeTask {
                guard task.completedAt == nil else { throw AISourceBridgeError.failed("That task is already done.") }
                guard await tasks.completeForAsk(id) else { throw AISourceBridgeError.failed("Tasks couldn’t save that change.") }
                return AIExecution(result: "Approved · done", undo: ["completed": id.uuidString])
            }
            guard let when = action.metadata["when"].flatMap(Double.init) else {
                throw AISourceBridgeError.failed("This draft is incomplete.")
            }
            let snapshot = (try? JSONEncoder().encode(task)).flatMap { String(data: $0, encoding: .utf8) }
            guard await tasks.scheduleForAsk(id, .day(TaskDay(Date(timeIntervalSince1970: when), in: .current), evening: false)) else {
                throw AISourceBridgeError.failed("Tasks couldn’t save that change.")
            }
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
            guard let event = calendar.events.first(where: { $0.id == id }),
                  event.title == body, action.metadata["from"] == String(event.start.timeIntervalSince1970),
                  action.metadata["end"] == String(event.end.timeIntervalSince1970),
                  action.metadata["revision"] == String(event.updatedAt.timeIntervalSince1970),
                  let old = await calendar.moveForAsk(id, to: Date(timeIntervalSince1970: when), expecting: expected) else {
                throw AISourceBridgeError.failed("That event changed or can't be moved here. Repeating events and invites change in Calendar.")
            }
            return AIExecution(result: "Approved · moved",
                               undo: ["event": id.uuidString, "from": String(old.timeIntervalSince1970), "to": String(when)])
        case .deleteCalendarEvent:
            guard let id = action.metadata["itemID"].flatMap(UUID.init),
                  let event = calendar.events.first(where: { $0.id == id }),
                  event.title == body, action.metadata["from"] == String(event.start.timeIntervalSince1970),
                  action.metadata["end"] == String(event.end.timeIntervalSince1970),
                  action.metadata["revision"] == String(event.updatedAt.timeIntervalSince1970),
                  await calendar.deleteForAsk(id) else {
                throw AISourceBridgeError.failed("The event changed or is unavailable. Open it and review the deletion again.")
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
            guard let id = action.metadata["itemID"].flatMap(UUID.init), let info = music.playNextForAsk(id) else {
                throw AISourceBridgeError.failed("That track isn't in your Music library anymore.")
            }
            return AIExecution(result: "Approved · playing next", undo: info)
        case .draftPost:
            guard let audience = action.metadata["audience"].flatMap(Audience.init(rawValue:)), let social = social() else {
                throw AISourceBridgeError.failed("Social isn't available right now.")
            }
            social.composeForAsk(body, audience: audience)
            return AIExecution(result: AskSendReport.openedInSocial, opens: .social)
        case .scheduleReview, .watchReply:
            // Ask keeps these itself; they never reach a module.
            throw AISourceBridgeError.notSupported
        }
    }

    func overlapping(_ action: AIProposedAction, access: AIReadAccess) -> String? {
        guard calendar.phase == .ready, let when = action.metadata["when"].flatMap(Double.init) else { return nil }
        let start = Date(timeIntervalSince1970: when)
        let moved = action.metadata["itemID"].flatMap(UUID.init)
        let length = moved.flatMap { id in calendar.events.first { $0.id == id } }.map { $0.end.timeIntervalSince($0.start) } ?? 3600
        let end = start.addingTimeInterval(max(length, 60))
        let names = calendar.entries(on: CalendarDay(start, in: calendar.display)).filter { entry in
            if case .own(let occurrence) = entry.source, occurrence.event.id == moved { return false }
            if case .linked = entry.source { return false }
            return !entry.isAllDay && entry.start < end && entry.end > start && entry.isAvailableToAsk && allowsOnCalendar(entry)
        }.map(\.title)
        guard let first = names.first else { return nil }
        return names.count == 1 ? "Overlaps with \(first)" : "Overlaps with \(first) and \(names.count - 1) more"
    }

    func webSearch(_ query: String) async throws -> [AIContextItem] {
        do {
            return try await web.searchForAsk(query).prefix(6).map { result in
                AIContextItem(id: result.url.absoluteString, module: .web, title: result.title, detail: result.site,
                              body: result.snippet, metadata: ["url": result.url.absoluteString])
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as WebSearchError {
            let problem: AIWebSearchProblem = switch error {
            case .offline: .offline
            case .signedOut: .signedOut
            case .limitReached: .limitReached
            case .unavailable: .down
            }
            throw problem
        } catch {
            throw AIWebSearchProblem.down
        }
    }

    func replied(inThread threadID: String, from email: String, since: Date, access: AIReadAccess) async -> Bool? {
        guard access.allowsListing(.mail), mail.current.phase == .ready, let id = UUID(uuidString: threadID) else { return nil }
        let mailbox = scopedMailbox(allowedOutsideAccounts(access))
        guard let thread = mailbox.searchableConversations().first(where: { $0.id == id }) else { return nil }
        let sender = email.lowercased()
        let later = thread.messages.filter { $0.date > since }
        if later.contains(where: { !$0.isUnreadable && $0.from.address.lowercased() == sender }) { return true }
        return later.contains(where: \.isUnreadable) ? nil : false
    }

    func undo(_ action: AIProposedAction, info: [String: String]) async throws {
        switch action.kind {
        case .createTask:
            guard let id = info["created"].flatMap(UUID.init) else { throw AISourceBridgeError.notSupported }
            await tasks.delete(id)
            guard !tasks.tasks.contains(where: { $0.id == id }) else { throw AISourceBridgeError.failed("Couldn’t undo that change.") }
        case .completeTask:
            guard let id = info["completed"].flatMap(UUID.init) else { throw AISourceBridgeError.notSupported }
            if tasks.tasks.first(where: { $0.id == id })?.isCompleted == true { await tasks.toggle(id) }
            guard tasks.tasks.first(where: { $0.id == id })?.isCompleted == false else { throw AISourceBridgeError.failed("Tasks couldn’t undo completion.") }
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
            guard !reader.items.contains(where: { $0.id == id }) else { throw AISourceBridgeError.failed("Couldn’t undo that change.") }
        case .setAlarm:
            guard let id = info["alarm"].flatMap(UUID.init) else { throw AISourceBridgeError.notSupported }
            await clock.deleteAlarm(id)
            guard !clock.alarms.contains(where: { $0.id == id }) else { throw AISourceBridgeError.failed("Couldn’t undo that change.") }
        case .startTimer:
            guard let id = info["timer"].flatMap(UUID.init) else { throw AISourceBridgeError.notSupported }
            await clock.cancel(id)
            guard !clock.timers.contains(where: { $0.id == id }) else { throw AISourceBridgeError.failed("Couldn’t undo that change.") }
        case .queueTrack:
            guard let id = action.metadata["itemID"].flatMap(UUID.init), music.unqueueForAsk(id, info: info) else {
                throw AISourceBridgeError.failed("The queue changed or the track is already playing.")
            }
        case .saveBookmark:
            guard let encoded = info["bookmark"], let data = Data(base64Encoded: encoded),
                  let saved = try? JSONDecoder().decode(WebBookmark.self, from: data),
                  saved.url.absoluteString == action.metadata["url"], try await web.undoBookmarkForAsk(saved) else {
                throw AISourceBridgeError.failed("That bookmark changed or is no longer available.")
            }
        case .moveTasks, .playNow, .toggleAlarm, .logFood, .setHealthGoal:
            try await undoDirect(action, info: info)
        case .findGroupTime, .requestGroupUpdate, .askGroupSources, .shareDoc, .sendPhotos, .replyPost, .callPerson,
             .replyEmail, .newEmail, .sendMessage, .deleteCalendarEvent, .draftPost, .scheduleReview, .watchReply:
            throw AISourceBridgeError.notSupported
        }
    }
}

// MARK: - Steps recognised in the person's own words

extension AppAIToolBridge {
    /// Everything a direct step may name, such as every list or alarm rather than the closest few. `nil` leaves
    /// the module to be read as usual. Nothing here reaches the model.
    private func directItems(for module: ModuleID, tools: Set<String>, access: AIReadAccess) throws -> [AIContextItem]? {
        switch module {
        case .tasks where !tools.isDisjoint(with: ["add_to_list", "move_tasks"]):
            guard tasks.phase == .ready else { throw AISourceBridgeError.unreadable }
            let linked = taskMailboxes(access)
            let lists = tasks.lists.filter { $0.kind != .smart }
            let names = Dictionary(lists.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
            let items = tasks.tasks.filter { allowsTask($0, access: access, linkedMailboxes: linked) }.map { task in
                var metadata = taskSources(task)
                metadata["completed"] = task.isCompleted ? "1" : "0"
                metadata["list"] = task.listID.flatMap { names[$0] } ?? "Inbox"
                return selection(task.id.uuidString, .tasks, task.title, body: "", metadata: metadata)
            }
            return items + lists.map { selection($0.id.uuidString, .tasks, $0.name, detail: "List", body: "", metadata: ["isList": "1"]) }
        case .reader where tools.contains("share_doc"):
            guard reader.phase == .ready else { throw AISourceBridgeError.unreadable }
            return reader.items.filter { ($0.kind == .note || $0.kind == .file) && $0.journal == nil }
                .map { selection($0.id.uuidString, .reader, $0.displayTitle, body: "", date: $0.updatedAt, metadata: $0.kind == .file ? ["file": "1"] : [:]) }
        case .photos where tools.contains("send_photos"):
            let model = photos()
            guard model.phase == .ready else { throw AISourceBridgeError.unreadable }
            let day = access.requestedPastDay(now: Date(), calendar: .current)
            let wantsVideo = access.question.localizedCaseInsensitiveContains("video")
            let found = model.items(in: .library).filter { item in
                (wantsVideo || !item.details.isVideo) && (day.map { Calendar.current.isDate(item.date, inSameDayAs: $0) } ?? true)
            }.sorted { $0.date > $1.date }.map { photoSelection($0, in: model) }
            return access.ranked(found, limit: 25) { $0.title + " " + $0.body }
        case .messages where !tools.isDisjoint(with: ["send_photos", "share_doc"]):
            guard messages.phase == .ready else { throw AISourceBridgeError.unreadable }
            // Names only: this finds who the person means, and reads no message.
            return messages.chats.filter { !$0.isGroup && !$0.isRequest }.compactMap { chat in
                guard let person = chat.otherPerson, let handle = MessagesPeople.handle(of: person) else { return nil }
                return selection(chat.id, .messages, messages.people.title(of: chat), body: "", metadata: ["handle": handle])
            }
        case .social where tools.contains("reply_post"):
            guard let model = social() else { throw AISourceBridgeError.unreadable }
            return model.headlinesForAsk(limit: 60).map { post in
                selection(post.id.uuidString, .social, String((post.body.isEmpty ? post.headline : post.body).prefix(200)),
                                 detail: post.byline, body: "", date: post.date,
                                 metadata: postFacts(post))
            }
        case .player where tools.contains("play_now"):
            let playlists = music.catalog.playlists.filter { !$0.trackIDs.isEmpty }.map { playlist in
                selection(playlist.id.uuidString, .player, playlist.name,
                          detail: "Playlist · \(playlist.trackIDs.count) \(playlist.trackIDs.count == 1 ? "track" : "tracks")",
                          body: "", metadata: ["playlist": "1"])
            }
            return playlists + music.catalog.tracks.map { track in
                selection(track.id.uuidString, .player, track.title,
                          detail: [track.artist, track.duration > 0 ? track.formattedDuration : ""].filter { !$0.isEmpty }.joined(separator: " · "),
                          body: "\(track.artist) \(track.album)")
            }
        case .clock where !tools.isDisjoint(with: ["toggle_alarm", "start_preset"]):
            guard clock.phase == .ready else { throw AISourceBridgeError.unreadable }
            let alarms = clock.alarms.map { alarm in
                let date = Calendar.current.date(bySettingHour: alarm.hour, minute: alarm.minute, second: 0, of: Date()) ?? Date()
                return selection(alarm.id.uuidString, .clock, alarm.label, detail: date.formatted(date: .omitted, time: .shortened), body: "",
                                 metadata: ["alarm": "1", "on": alarm.isOn ? "1" : "0",
                                            "time": String(format: "%d:%02d", alarm.hour, alarm.minute)])
            }
            return alarms + clock.items.shownPresets.map { preset in
                selection(preset.id.uuidString, .clock, preset.name, detail: ClockMath.duration(TimeInterval(preset.seconds)), body: "",
                          metadata: ["preset": String(preset.seconds)])
            }
        case .contacts where !tools.isDisjoint(with: ["call_person", "suggest_calls"]):
            guard contacts.phase == .ready else { throw AISourceBridgeError.unreadable }
            let days = Dictionary(Birthdays.upcoming(contacts.cards, from: Date(), within: 7, in: .current).map { ($0.card.id, $0.daysAway) },
                                  uniquingKeysWith: { first, _ in first })
            return contacts.cards.filter { !$0.isDeleted }.map { card in
                var metadata = ["phones": phoneLines(card)]
                if let away = days[card.id] { metadata["birthdayIn"] = String(away) }
                return selection(card.id.uuidString, .contacts, card.shownName, body: "", metadata: metadata)
            }
        case .health where !tools.isDisjoint(with: ["log_food", "set_goal"]):
            guard health.phase == .ready else { throw AISourceBridgeError.unreadable }
            let goals = health.goals
            return [selection("goals", .health, "Daily goals", body: "", metadata: [
                "protein": String(goals.protein), "carbs": String(goals.carbs), "fat": String(goals.fat),
                "kcal": String(goals.kilocalories), "steps": String(goals.steps),
            ])]
        default:
            return nil
        }
    }

    private func performDirect(_ action: AIProposedAction, body: String) async throws -> AIExecution {
        let itemID = action.metadata["itemID"].flatMap(UUID.init)
        switch action.kind {
        case .moveTasks:
            let ids = action.itemIDs.compactMap(UUID.init)
            let old = ids.compactMap { id in tasks.tasks.first { $0.id == id && $0.isAvailableToAsk } }
            guard old.count == ids.count else { throw AISourceBridgeError.failed("Some of those tasks aren't available anymore.") }
            let target = action.metadata["listID"] ?? ""
            let destination: TaskDestination
            if target == "inbox" {
                destination = .bucket(.inbox)
            } else if let list = tasks.lists.first(where: { $0.id.uuidString == target }) {
                destination = .list(list.id)
            } else {
                throw AISourceBridgeError.failed("That list isn't in Tasks anymore.")
            }
            let snapshot = try JSONEncoder().encode(old).base64EncodedString()
            await tasks.move(ids, to: destination)
            let wanted = target == "inbox" ? nil : UUID(uuidString: target)
            guard ids.allSatisfy({ id in tasks.tasks.first { $0.id == id }?.listID == wanted }) else {
                // All or none: the ones that moved go back.
                let missed = await putBack(old, moved: ids.compactMap { id in tasks.tasks.first { $0.id == id } })
                throw AISourceBridgeError.failed(missed == 0 ? "Tasks couldn’t move them, so nothing was moved."
                                                 : "Tasks couldn’t move them all, and \(missed) of \(old.count) couldn't be put back.")
            }
            let moved = try JSONEncoder().encode(tasks.tasks.filter { ids.contains($0.id) }).base64EncodedString()
            return AIExecution(result: "Approved · moved", undo: ["tasks": snapshot, "moved": moved])
        case .shareDoc:
            guard let itemID, let item = reader.items.first(where: { $0.id == itemID && $0.kind == .note && $0.journal == nil }),
                  item.displayTitle == body, let handle = action.metadata["handle"] else {
                throw AISourceBridgeError.failed("That doc changed or isn't here anymore.")
            }
            let role: SharedRole = action.metadata["role"] == "edit" ? .editor : .viewer
            guard await reader.share(item, with: [handle: role]) != nil else {
                let problem = reader.notice
                reader.notice = nil
                throw AISourceBridgeError.failed(problem ?? "Reader couldn't share that doc.")
            }
            return AIExecution(result: "Approved · shared")
        case .sendPhotos:
            let model = photos()
            let wanted = action.itemIDs.compactMap(UUID.init)
            let library = model.items(in: .library)
            let chosen = wanted.compactMap { id in library.first { $0.id == id } }
            guard chosen.count == wanted.count, let handle = action.metadata["handle"] else {
                throw AISourceBridgeError.failed("Some of those photos aren't here anymore.")
            }
            let problem = await model.share(chosen, to: handle)
            return try AskSendReport.photos(sent: model.lastShareSent, unconfirmed: model.lastShareUnconfirmed,
                                            of: chosen.count, problem: problem)
        case .replyPost:
            // Nothing is posted here: the post opens with the words in its reply field.
            guard let itemID, let model = social(), let post = model.postForAsk(itemID),
                  (post.audience == .everyone || post.bluesky != nil) == (action.metadata["public"] == "1") else {
                throw AISourceBridgeError.failed("That post isn't available anymore.")
            }
            model.replyForAsk(body, to: post.id)
            return AIExecution(result: AskSendReport.openedInSocial, opens: .social)
        case .playNow:
            guard let itemID, let info = await music.playForAsk(itemID, isPlaylist: action.metadata["playlist"] == "1") else {
                throw AISourceBridgeError.failed("That isn't in your Music library anymore.")
            }
            if let problem = info["problem"] { throw AISourceBridgeError.failed(problem) }
            return AIExecution(result: "Approved · playing", undo: info)
        case .toggleAlarm:
            let on = action.metadata["on"] == "1"
            guard let itemID, clock.alarms.contains(where: { alarm in
                alarm.id == itemID && alarm.isOn != on
                    && action.metadata["time"].map { $0 == String(format: "%d:%02d", alarm.hour, alarm.minute) } ?? true
            }) else {
                throw AISourceBridgeError.failed("That alarm changed. Check it in Clock.")
            }
            await clock.setOn(itemID, on)
            guard clock.alarms.first(where: { $0.id == itemID })?.isOn == on else {
                throw AISourceBridgeError.failed("Clock couldn’t change that alarm.")
            }
            return AIExecution(result: on ? "Approved · on" : "Approved · off", undo: ["alarm": itemID.uuidString, "on": on ? "0" : "1"])
        case .callPerson:
            guard let itemID, let card = contacts.cards.first(where: { $0.id == itemID }), card.phones.contains(where: { $0.value == body }),
                  action.recipientOrTarget.map({ $0 == card.shownName }) ?? true else {
                throw AISourceBridgeError.failed("That number isn't on their card anymore.")
            }
            let plus = body.trimmingCharacters(in: .whitespaces).hasPrefix("+") ? "+" : ""
            // An extension is dialled after a pause, never as more digits of the number.
            let parts = body.split(maxSplits: 1) { "xe#".contains($0.lowercased()) }
            let digits = ([parts.first.map { ContactSearch.digits(String($0)) }] + [parts.dropFirst().first.map { ContactSearch.digits(String($0)) }])
                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ",")
            guard let url = URL(string: "tel:\(plus)\(digits)"), await UIApplication.shared.open(url) else {
                throw AISourceBridgeError.failed("This device can't make phone calls.")
            }
            return AIExecution(result: "Approved · call opened")
        case .logFood:
            guard let kilocalories = action.metadata["kcal"].flatMap(Double.init) else {
                throw AISourceBridgeError.failed("This entry is incomplete.")
            }
            let date = Date()
            let meal = action.metadata["meal"].flatMap(Meal.init(rawValue:)) ?? .around(date)
            let serving = Serving(name: "serving", grams: 100)
            let food = FoodItem.custom(
                name: body, per100g: Nutrients(kilocalories: kilocalories, protein: action.metadata["protein"].flatMap(Double.init) ?? 0),
                servings: [serving])
            let before = Set(health.foodDay(for: date).entries.map(\.id))
            await health.addFood(food, grams: 100, serving: serving, count: 1, meal: meal, on: date)
            guard let entry = health.foodDay(for: date).entries.first(where: { !before.contains($0.id) }) else {
                throw AISourceBridgeError.failed("Health couldn't save that.")
            }
            return AIExecution(result: "Approved · logged", undo: ["food": entry.id.uuidString, "day": String(date.timeIntervalSince1970)])
        case .setHealthGoal:
            guard let value = action.metadata["value"].flatMap(Double.init), let key = action.metadata["goal"] else {
                throw AISourceBridgeError.failed("This goal is incomplete.")
            }
            let old = goal(key)
            // The card showed the old number when it knew it; then it must still be that.
            if let shown = action.metadata["from"].flatMap(Double.init), shown != old {
                throw AISourceBridgeError.failed("That goal changed. Ask again.")
            }
            try await setGoal(key, to: value)
            return AIExecution(result: "Approved · saved", undo: ["goal": key, "from": String(old), "to": String(goal(key))])
        default:
            throw AISourceBridgeError.notSupported
        }
    }

    private func undoDirect(_ action: AIProposedAction, info: [String: String]) async throws {
        switch action.kind {
        case .moveTasks:
            guard let data = info["tasks"].flatMap({ Data(base64Encoded: $0) }), let old = try? JSONDecoder().decode([TaskItem].self, from: data) else {
                throw AISourceBridgeError.notSupported
            }
            let moved = info["moved"].flatMap { Data(base64Encoded: $0) }.flatMap { try? JSONDecoder().decode([TaskItem].self, from: $0) }
            let missed = await putBack(old, moved: moved ?? [])
            guard missed == 0 else { throw AISourceBridgeError.failed("\(missed) of \(old.count) couldn't be put back.") }
        case .playNow:
            guard music.undoPlayForAsk(info) else { throw AISourceBridgeError.failed("The queue changed, so it was left alone.") }
        case .toggleAlarm:
            guard let id = info["alarm"].flatMap(UUID.init) else { throw AISourceBridgeError.notSupported }
            let on = info["on"] == "1"
            await clock.setOn(id, on)
            guard clock.alarms.first(where: { $0.id == id })?.isOn == on else { throw AISourceBridgeError.failed("Couldn’t undo that change.") }
        case .logFood:
            guard let id = info["food"].flatMap(UUID.init), let day = info["day"].flatMap(Double.init).map({ Date(timeIntervalSince1970: $0) }),
                  let entry = health.foodDay(for: day).entries.first(where: { $0.id == id }) else {
                throw AISourceBridgeError.failed("That entry isn't in Health anymore.")
            }
            await health.removeFood(entry, on: day)
            guard !health.foodDay(for: day).entries.contains(where: { $0.id == id }) else { throw AISourceBridgeError.failed("Couldn’t undo that change.") }
        case .setHealthGoal:
            guard let key = info["goal"], let from = info["from"].flatMap(Double.init), info["to"].flatMap(Double.init) == goal(key) else {
                throw AISourceBridgeError.failed("That goal changed since, so it was left alone.")
            }
            try await setGoal(key, to: from)
        default:
            throw AISourceBridgeError.notSupported
        }
    }

    /// Puts tasks back where they were, and says how many couldn't be. Only what the move changed goes back, and
    /// only where it hasn't been changed again since.
    private func putBack(_ old: [TaskItem], moved: [TaskItem]) async -> Int {
        var missed = 0
        for task in old {
            guard let after = moved.first(where: { $0.id == task.id }) else { missed += 1; continue }
            let done = await tasks.change(task.id) { now in
                func restore<Value: Equatable>(_ field: WritableKeyPath<TaskItem, Value>) {
                    if now[keyPath: field] == after[keyPath: field] { now[keyPath: field] = task[keyPath: field] }
                }
                restore(\.listID)
                restore(\.headingID)
                restore(\.place)
                restore(\.when)
                restore(\.isEvening)
                restore(\.time)
            }
            if !done { missed += 1 }
        }
        return missed
    }

    private func goal(_ key: String) -> Double {
        let goals = health.goals
        return switch key {
        case "protein": goals.protein
        case "carbs": goals.carbs
        case "fat": goals.fat
        case "steps": Double(goals.steps)
        default: goals.kilocalories
        }
    }

    private func setGoal(_ key: String, to value: Double) async throws {
        var goals = health.goals
        switch key {
        case "protein": goals.protein = value
        case "carbs": goals.carbs = value
        case "fat": goals.fat = value
        case "steps": goals.steps = Int(value)
        default: goals.kilocalories = value
        }
        await health.setGoals(goals)
        guard health.goals == goals.clamped else { throw AISourceBridgeError.failed("Health couldn’t save that goal.") }
    }
}
