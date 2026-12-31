import Foundation
import TotalityCore

/// Requests Ask recognises from the person's own words alone. The model never plans them, so its trained
/// list of tools stays as it is, and nothing read from a mail, message or page can ask for one.
enum AIDirectActions {
    static let tools: Set<String> = [
        "add_to_list", "move_tasks", "share_doc", "send_photos", "reply_post", "play_now", "toggle_alarm",
        "call_person", "suggest_calls", "start_preset", "log_food", "set_goal",
    ]

    /// Verbs that start one of these when they follow "and". They never cut words being dictated.
    static let verbs: Set<String> = ["turn", "log", "share", "call", "phone", "raise", "lower", "change", "update", "enable", "disable", "switch"]

    /// `q` is one clause, in lower case, starting at its verb.
    static func intent(_ q: String) -> String? {
        func matches(_ pattern: String) -> Bool { q.range(of: "^(?:" + pattern + ")", options: .regularExpression) != nil }
        // Only words that point at photos may stand before "photos", so "send Jules a message about the photos" stays a message.
        let some = #"(?:(?:my|the|this|these|those|last|latest|newest|recent|all|today's|today’s|yesterday's|yesterday’s|a|of|\d{1,2}|\w+day's|\w+day’s)\s+){0,4}"#
        let photos = #"(?:photos?|pictures?|pics?)\b"#
        if q.firstMatch(of: /\b(?:saying|that|social|are|is|were|was)\b/) == nil,
           matches("(?:send|share) \(some)(?:\\w+ ){0,3}\(photos)(?! to \\w+ with\\b).* (?:to|with) @?\\w") && !matches(#"send \S+ (?:a|an) (?:message|text|email|note)"#)
            || matches("send @?\\w+ \(some)\(photos)") { return "send_photos" }
        if matches(#"share\b.+\bwith @?\w+"#),
           q.firstMatch(of: /\b(?:free.?busy|posts?|events?|tasks?|trails?|links?|songs?|tracks?|articles?|contacts?|location)\b/) == nil { return "share_doc" }
        // Only the words before what to say: "reply to Sam saying I'll post it" is still an email.
        let head = q.replacing(/(?:\s(?:saying|say|says|that)\b|[:“"])[\s\S]*$/, with: "")
        if matches(#"(reply|respond)\b"#), head.firstMatch(of: /\b(?:post|on social)\b/) != nil, head.firstMatch(of: /\b(?:email|mail|message)\b/) == nil { return "reply_post" }
        if matches(#"play "#), !q.contains(" next"), !q.contains("queue") { return "play_now" }
        if matches(#"(turn (on|off)|enable|disable|switch (on|off))\b.*\balarms?\b"#) || matches(#"turn\b.*\balarm (on|off)\b"#) { return "toggle_alarm" }
        if matches(#"who should i (call|ring|phone)\b"#) { return "suggest_calls" }
        if matches(#"(call|phone|ring) (?!me\b|it\b)\S"#) { return "call_person" }
        if matches(#"start (my |the |a )?.+ timer$"#), q.firstMatch(of: /\d|\b(?:one|two|three|four|five|ten|fifteen|twenty|thirty|forty|sixty|half|hour|minute|second)/) == nil { return "start_preset" }
        if matches(#"log\b.*\d+ ?(kcal|cal|cals|calories)\b"#),
           q.firstMatch(of: /\b(?:burn\w*|workouts?|runs?|ran|running|walk\w*|rides?|cycl\w*|swim\w*|swam|hik\w*|exercise\w*)\b/) == nil { return "log_food" }
        if matches(#"(raise|lower|set|change|update|make)\b.*\b(protein|carbs?|fat|calorie|calories|step|steps) (goal|target)\b.*\d"#) { return "set_goal" }
        if matches(#"move\b.*\btasks?\b.* to "#), let tail = q.range(of: " to ", options: .backwards).map({ String(q[$0.upperBound...]) }),
           !isDay(tail) { return "move_tasks" }
        if matches(#"add .+ to .+"#), !matches(#"add (a |an |new )?(tasks?|todo|to-do)\b"#), let tail = listName(q),
           tail.firstMatch(of: /^(?:tasks|(?:the )?calendar|reader|bookmarks|queue|playlist|contacts|people)\b/) == nil,
           q.firstMatch(of: /\b(?:event|bookmark|note|photo|photos|song|track|contact)\b/) == nil { return "add_to_list" }
        // "Add buy stove fuel to my tasks" has the whole task in it. "Add this to my tasks" is about what's open.
        if matches(#"add (?!(?:a |an |new )?(?:tasks?|todo|to-do)\b|(?:this|it|that|these|those)\b).+ to .+"#), let tail = listName(q), isAllTasks(tail) { return "add_to_list" }
        return nil
    }

    /// What each one has to read before it can be drafted.
    static func modules(for tool: String, _ text: String) -> [ModuleID] {
        switch tool {
        case "add_to_list", "move_tasks": [.tasks]
        case "share_doc": handle(in: text) == nil ? [.reader, .messages] : [.reader]
        case "send_photos": handle(in: text) == nil ? [.photos, .messages] : [.photos]
        case "reply_post": [.social]
        case "play_now": [.player]
        case "toggle_alarm", "start_preset": [.clock]
        case "call_person": [.contacts]
        case "suggest_calls": [.contacts, .calls]
        case "log_food", "set_goal": [.health]
        default: []
        }
    }

    /// Whether the words point at the item that's open rather than naming another one.
    private static func pointsAtOpen(_ words: String) -> Bool {
        words.firstMatch(of: /(?i)\b(?:this|it|these|that)\b/) != nil
    }

    /// The words for tasks in general rather than one list.
    private static func isAllTasks(_ name: String) -> Bool { name.lowercased().wholeMatch(of: /(?:tasks?|to-?dos?|inbox)(?: list)?/) != nil }

    private static func isDay(_ text: String) -> Bool {
        AIDateResolver.find(in: text, now: Date(), calendar: .current) != nil || AIDateResolver.needsMeridiem("at " + text)
            || text.firstMatch(of: /\b(?:today|tonight|tomorrow|week|weekend|month|later|morning|afternoon|evening|someday)\b/) != nil
    }

    /// The words after the last "to", without "my", "the" or a closing "list".
    static func listName(_ text: String) -> String? {
        guard let range = text.range(of: " to ", options: [.backwards, .caseInsensitive]) else { return nil }
        let name = text[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
            .replacing(/(?i)^(?:my|the)\s+/, with: "").replacing(/(?i)\s+(?:list|project)$/, with: "")
        return name.isEmpty ? nil : name
    }

    /// The @username the person typed, in lower case.
    static func handle(in text: String) -> String? {
        // Never part of an email address, and never the first half of "@sam.jones".
        guard let range = text.range(of: #"(?<![\w.+-])@[A-Za-z0-9_]{2,30}(?![A-Za-z0-9_]|[.-][A-Za-z0-9])"#, options: .regularExpression) else { return nil }
        return text[range].dropFirst().lowercased()
    }

    static func resolve(_ tool: String, _ text: String, about: AIContextItem?, context: [ModuleID: [AIContextItem]],
                        propose: Set<ModuleID>, now: Date, calendar: Calendar) -> AIResolution {
        let reason = "You asked: “\(text.prefix(160))”"
        var out = AIResolution()
        func note(_ words: String) -> AIResolution { AIResolution(notes: [words]) }
        // "Share this with @sam" while looking at a photo means the photo.
        let tool = tool == "share_doc" && about?.module == .photos ? "send_photos" : tool
        let kind: AIProposedActionKind = switch tool {
        case "add_to_list": .createTask
        case "move_tasks": .moveTasks
        case "share_doc": .shareDoc
        case "send_photos": .sendPhotos
        case "reply_post": .replyPost
        case "play_now": .playNow
        case "toggle_alarm": .toggleAlarm
        case "call_person", "suggest_calls": .callPerson
        case "start_preset": .startTimer
        case "log_food": .logFood
        default: .setHealthGoal
        }
        guard propose.contains(kind.module) else {
            return note(AIStepResolver.needsAct(AIAccessGrant.emptyGrants[kind.module]?.name ?? "that module"))
        }
        // With an item open, only that item was read.
        let elsewhere = "Only the open item was read. Ask from Ask Totality to use another one."
        func noList(_ name: String) -> AIResolution { note(about == nil ? "There’s no list called “\(name)”." : elsewhere) }
        func offer(_ choices: [AIProposedAction], _ prompt: String) -> AIResolution {
            if choices.count == 1 { out.proposals = choices } else { out.choices = choices; out.choicePrompt = prompt }
            return out
        }
        switch tool {
        case "add_to_list":
            guard let name = listName(text), let cut = text.range(of: " to ", options: [.backwards, .caseInsensitive]) else { return note("Which list?") }
            let title = text[..<cut.lowerBound].replacing(/(?i)^.*?\badd\s+/, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { return note("What should the task say?") }
            var lists = lists(named: name, in: context)
            if lists.isEmpty, isAllTasks(name) { lists = [AIContextItem(id: "", module: .tasks, title: "Inbox")] }
            guard !lists.isEmpty else { return noList(name) }
            guard title.firstMatch(of: /(?i)^(?:this|it|that|these)$/) == nil else { return note("What should the task say?") }
            let found = AIDateResolver.find(in: String(title), now: now, calendar: calendar)
            return offer(lists.map { list in
                var metadata = ["reason": reason]
                if !list.id.isEmpty { metadata["listID"] = list.id }
                if let found, found.hasDay { metadata["when"] = String(found.date.timeIntervalSince1970) }
                let day = metadata["when"].map { AIStepResolver.dayText($0, calendar: calendar) }
                return AIProposedAction(kind: .createTask, module: .tasks, title: "Add task?", recipientOrTarget: "Tasks",
                                        subtitle: [list.id.isEmpty ? list.title : "List: \(list.title)", day].compactMap { $0 }.joined(separator: " · "), body: title.capitalizedFirst, metadata: metadata)
            }, "Which list?")

        case "move_tasks":
            guard let name = listName(text), let cut = text.range(of: " to ", options: [.backwards, .caseInsensitive]) else { return note("Which list?") }
            let lists = name.lowercased() == "inbox" ? [AIContextItem(id: "inbox", module: .tasks, title: "Inbox")] : lists(named: name, in: context)
            guard !lists.isEmpty else { return noList(name) }
            var source = text[..<cut.lowerBound].lowercased()
            var fromList: String?
            if let match = source.firstMatch(of: /\s+(from|in)\s+(?:my\s+|the\s+)?(.+?)(?:\s+(?:list|project))?\s*$/) {
                let named = String(match.2)
                if named == "inbox" || !Self.lists(named: named, in: context).isEmpty {
                    fromList = named
                    source = String(source[..<match.range.lowerBound])
                } else if match.1 == "from" {
                    return noList(named)
                }
            }
            let wantsDone = source.contains(/\b(?:completed|finished|done)\b/)
            let words = Set(source.split { !$0.isLetter && !$0.isNumber }.map(String.init))
                .subtracting(["move", "my", "the", "all", "every", "task", "tasks", "completed", "finished", "done", "please", "from", "in", "of", "to", "a", "list", "lists", "project", "these", "those"])
            let tasks = (context[.tasks] ?? []).filter { item in
                guard item.metadata["isList"] == nil, (item.metadata["completed"] == "1") == wantsDone else { return false }
                if let fromList, (item.metadata["list"] ?? "Inbox").localizedCaseInsensitiveCompare(fromList) != .orderedSame { return false }
                if words.isEmpty { return true }
                let own = Set((item.title + " " + (item.metadata["list"] ?? "")).lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init))
                return source.contains(/\btasks\b/) ? !own.isDisjoint(with: words) : words.isSubset(of: own)
            }
            guard !tasks.isEmpty else { return note("No tasks match that.") }
            guard tasks.count <= 25 else { return note("That’s \(tasks.count) tasks. Say which ones, 25 or fewer.") }
            // What's already in that list has nowhere to go.
            let moves = lists.compactMap { list in
                let elsewhere = tasks.filter { ($0.metadata["list"] ?? "Inbox").localizedCaseInsensitiveCompare(list.title) != .orderedSame }
                return elsewhere.isEmpty ? nil : (list, elsewhere)
            }
            guard !moves.isEmpty else { return note("Already in \(lists[0].title).") }
            return offer(moves.map { list, tasks in
                let from = Set(tasks.map { $0.metadata["list"] ?? "Inbox" })
                return AIProposedAction(
                    kind: .moveTasks, module: .tasks, title: "Move \(tasks.count == 1 ? "1 task" : "\(tasks.count) tasks")?",
                    recipientOrTarget: "Tasks", subtitle: "\(from.count == 1 ? from.first! : "\(from.count) lists") → \(list.title)",
                    body: tasks.map(\.title).joined(separator: "\n"),
                    metadata: ["itemIDs": tasks.map(\.id).joined(separator: ","), "listID": list.id, "reason": reason])
            }, "Which list?")

        case "share_doc":
            let docs: [AIContextItem]
            let phrase = text.replacing(/(?i)\s+with\s+@?[\w ]+.*$/, with: "").lowercased()
            if about?.module == .reader, let about, pointsAtOpen(phrase) || phrase.contains(about.title.lowercased()) { docs = [about] }
            else if about != nil { return note(elsewhere) } else {
                let named = (context[.reader] ?? []).filter { !$0.title.isEmpty && phrase.contains($0.title.lowercased()) }
                docs = named.isEmpty ? (context[.reader] ?? []).filter { AIIntentGuard.mentions($0.title, in: phrase) } : named
            }
            guard !docs.isEmpty else { return note("Which doc should I share? Use its title.") }
            // A file goes whole in a chat. Only a doc can be worked on together.
            let files = docs.filter { $0.metadata["file"] == "1" }
            if files.count == docs.count { return note("“\(files[0].title)” is a file. Send it from the Reader or a chat’s + menu.") }
            guard let person = person(in: text, after: "with", context) else { return note("Who should I share it with? Use their @username.") }
            // Only the words after who it's for: a title can hold "to edit" too.
            let ending = text.range(of: " with ", options: [.caseInsensitive, .backwards]).map { String(text[$0.upperBound...]) } ?? ""
            let edits = ending.contains(/(?i)\b(?:as (?:an )?editor|can edit|to edit)\b/)
            return offer(docs.filter { $0.metadata["file"] != "1" }.prefix(5).map { doc in
                AIProposedAction(kind: .shareDoc, module: .reader, title: "Share document?", recipientOrTarget: "@" + person.handle,
                                 subtitle: edits ? "Can edit" : "Can view", body: doc.title,
                                 metadata: ["itemID": doc.id, "handle": person.handle, "role": edits ? "edit" : "view", "reason": reason])
            }, "Which doc?")

        case "send_photos":
            guard let person = person(in: text, after: "send", context) ?? person(in: text, after: "to", context) ?? person(in: text, after: "with", context) else {
                return note("Who should they go to? Use their @username.")
            }
            let count = text.firstMatch(of: /\b(\d{1,2})\b(?= (?:\w+ ){0,3}(?:photos|pictures|pics)\b)/).flatMap { Int($0.1) }
            let single = text.firstMatch(of: /(?i)\b(?:photo|picture|pic)\b/) != nil && count == nil
            let photos: [AIContextItem]
            if about?.module == .photos, let about, pointsAtOpen(text) || (single && text.firstMatch(of: /(?i)\b(?:last|latest|newest|recent)\b/) == nil) { photos = [about] }
            else if about != nil { return note(elsewhere) } else { photos = Array((context[.photos] ?? []).prefix(min(count ?? (single ? 1 : 10), 10))) }
            guard !photos.isEmpty else { return note("No photos match that.") }
            let days = Set(photos.compactMap { $0.date.map { $0.formatted(.dateTime.month(.abbreviated).day()) } })
            return offer([AIProposedAction(
                kind: .sendPhotos, module: .photos, title: "Send \(photos.count == 1 ? "1 photo" : "\(photos.count) photos")?",
                recipientOrTarget: "@" + person.handle, subtitle: days.count == 1 ? days.first : nil,
                body: photos.count == 1 ? "1 photo" : "\(photos.count) photos",
                metadata: ["itemIDs": photos.map(\.id).joined(separator: ","), "handle": person.handle, "reason": reason])], "")

        case "reply_post":
            let body = AIStepResolver.messageText("", question: text)
            guard !body.isEmpty else { return note("What should the reply say?") }
            let posts: [AIContextItem]
            let who = text.replacing(/(?i)(?:\s+(?:saying|say|says|that)\b|:|["“])[\s\S]*$/, with: "")
            if about?.module == .social, let about {
                let named = who.replacing(/(?i)\b(?:reply|respond|please|to|the|a|this|that|their|his|her|post|on|social)\b|['’]s\b/, with: "")
                    .trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
                let author = (about.metadata["author"] ?? "") + " " + (about.metadata["name"] ?? "")
                guard named.isEmpty || AIIntentGuard.mentionsAll(named, in: author) else { return note(elsewhere) }
                posts = [about]
            } else {
                posts = (context[.social] ?? []).filter { item in
                    let handle = item.metadata["author"] ?? ""
                    return !handle.isEmpty && (who.lowercased().contains(handle.lowercased()) || AIIntentGuard.mentions(item.metadata["name"] ?? "", in: who))
                }
            }
            guard !posts.isEmpty, posts.allSatisfy({ $0.metadata["author"]?.isEmpty == false && $0.metadata["public"] != nil }) else { return note("Open the post you want to reply to, then ask again.") }
            return offer(posts.prefix(5).map { post in
                AIProposedAction(kind: .replyPost, module: .social, title: "Reply to @\(post.metadata["author"] ?? "")?",
                                 recipientOrTarget: "@" + (post.metadata["author"] ?? ""),
                                 subtitle: post.metadata["public"] == "1" ? "Public" : "End-to-end encrypted", body: body,
                                 metadata: ["itemID": post.id, "quote": post.title, "public": post.metadata["public"] ?? "0", "reason": reason])
            }, "Which post?")

        case "play_now":
            let name = text.replacing(/(?i)^.*?\bplay\s+/, with: "").replacing(/(?i)^(?:my|the)\s+/, with: "").trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
            let wanted = name.replacing(/(?i)\s+playlist$/, with: "")
            let music = context[.player] ?? []
            let playlists = music.filter { $0.metadata["playlist"] == "1" && $0.title.localizedCaseInsensitiveCompare(wanted) == .orderedSame }
            let exact = music.filter { $0.metadata["playlist"] == nil && $0.title.localizedCaseInsensitiveCompare(name) == .orderedSame }
            let loose = music.filter { AIIntentGuard.mentionsAll($0.title, in: name) || AIIntentGuard.mentionsAll(wanted, in: $0.title + " " + $0.body) }
            let found = !playlists.isEmpty ? playlists : !exact.isEmpty ? exact : loose
            guard !found.isEmpty else { return note("Nothing in your Music is called “\(wanted)”.") }
            return offer(found.prefix(5).map { item in
                AIProposedAction(kind: .playNow, module: .player, title: "Play now?", recipientOrTarget: "Music", subtitle: item.detail.isEmpty ? nil : item.detail,
                                 body: item.title, metadata: ["itemID": item.id, "playlist": item.metadata["playlist"] ?? "0", "reason": reason])
            }, "Which one?")

        case "toggle_alarm":
            // The verb's own word, so "turn off my alarm on Monday" is off.
            let said = text.lowercased()
            let on = said.contains(/\b(?:turn|switch) off\b|\bdisable\b/) ? false
                : said.contains(/\b(?:turn|switch) on\b|\benable\b/) ? true : said.contains(/\balarms? (?:back )?on\b/)
            guard said.firstMatch(of: /\b(?:tomorrow|today|(?:mon|tues|wednes|thurs|fri|satur|sun)days?)\b/) == nil else {
                return note("Ask turns a whole alarm on or off, not one day of it. Say it without the day.")
            }
            let naming = Set(said.split { !$0.isLetter && !$0.isNumber }.map(String.init))
                .subtracting(["turn", "switch", "on", "off", "enable", "disable", "my", "the", "all", "alarm", "alarms", "please", "back"])
            let alarms = (context[.clock] ?? []).filter { $0.metadata["alarm"] == "1" }
            let clock = text.firstMatch(of: /(?i)\b(\d{1,2})(?::(\d{2}))?\s*([ap])\.?m/)
            var matching = alarms.filter { alarm in
                if let clock {
                    guard let hour = Int(clock.1) else { return false }
                    let full = hour % 12 + (clock.3.lowercased() == "p" ? 12 : 0)
                    return alarm.metadata["time"] == String(format: "%d:%02d", full, clock.2.flatMap { Int($0) } ?? 0)
                }
                return !alarm.title.isEmpty && AIIntentGuard.mentions(alarm.title, in: text)
            }
            if matching.isEmpty, clock == nil, naming.isEmpty { matching = alarms.filter { ($0.metadata["on"] == "1") != on } }
            guard !matching.isEmpty else { return note(alarms.isEmpty ? "You have no alarms." : "No alarm matches that.") }
            guard matching.contains(where: { ($0.metadata["on"] == "1") != on }) else { return note("That alarm is already \(on ? "on" : "off").") }
            return offer(matching.filter { ($0.metadata["on"] == "1") != on }.prefix(6).map { alarm in
                AIProposedAction(kind: .toggleAlarm, module: .clock, title: "Turn alarm \(on ? "on" : "off")?", recipientOrTarget: "Clock",
                                 subtitle: on ? "Off → On" : "On → Off", body: [alarm.detail, alarm.title].filter { !$0.isEmpty }.joined(separator: " · "),
                                 metadata: ["itemID": alarm.id, "on": on ? "1" : "0", "time": alarm.metadata["time"] ?? "", "reason": reason])
            }, "Which alarm?")

        case "call_person":
            let name = text.replacing(/(?i)^.*?\b(?:call|phone|ring)\s+/, with: "").replacing(/(?i)\s+(?:on|at|now|please|back)\b.*$/, with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
            let isOpenPerson = about?.module == .contacts && name.firstMatch(of: /(?i)^(?:them|him|her|this|this person)$/) != nil
            let people = isOpenPerson ? about.map { [$0] } ?? [] : (context[.contacts] ?? []).filter { AIIntentGuard.mentionsAll(name, in: $0.title) }
            guard !people.isEmpty else { return note("Nobody called “\(name)” is in People.") }
            let numbers = people.flatMap { person in
                (person.metadata["phones"] ?? "").split(separator: "\n").map { line -> AIProposedAction in
                    let parts = line.split(separator: "\t", maxSplits: 1).map(String.init)
                    return AIProposedAction(kind: .callPerson, module: .contacts, title: "Call \(person.title)?", recipientOrTarget: person.title,
                                            subtitle: parts.first, body: parts.last ?? "", metadata: ["itemID": person.id, "reason": reason])
                }
            }
            guard !numbers.isEmpty else { return note("There’s no phone number for \(people[0].title).") }
            return offer(Array(numbers.prefix(6)), "Which number?")

        case "suggest_calls":
            // People with a birthday in the next week, soonest first, with when they last spoke.
            let soon = (context[.contacts] ?? []).compactMap { person -> (item: AIContextItem, days: Int)? in
                guard let days = person.metadata["birthdayIn"].flatMap(Int.init), days <= 7, person.metadata["phones"]?.isEmpty == false else { return nil }
                return (person, days)
            }.sorted { ($0.days, $0.item.title) < ($1.days, $1.item.title) }
            guard !soon.isEmpty else { return note("Nobody with a phone number has a birthday this week.") }
            return offer(soon.prefix(5).map { person, days in
                let last = (context[.calls] ?? []).filter { $0.title == person.title }.compactMap(\.date).max()
                let ago = last.map { calendar.dateComponents([.day], from: calendar.startOfDay(for: $0), to: calendar.startOfDay(for: now)).day ?? 0 }
                let day = calendar.date(byAdding: .day, value: days, to: now) ?? now
                let line = [days == 0 ? "Birthday today" : "Birthday \(day.formatted(.dateTime.month(.abbreviated).day()))",
                            ago.map { $0 == 0 ? "Last call today" : "Last call \($0)d ago" }].compactMap { $0 }.joined(separator: " · ")
                let phone = (person.metadata["phones"] ?? "").split(separator: "\n").first.map(String.init) ?? ""
                return AIProposedAction(kind: .callPerson, module: .contacts, title: "Call \(person.title)?", recipientOrTarget: person.title,
                                        subtitle: line, body: phone.split(separator: "\t").last.map(String.init) ?? "",
                                        metadata: ["itemID": person.id, "reason": reason])
            }, "Who do you want to call?")

        case "start_preset":
            let presets = (context[.clock] ?? []).filter { $0.metadata["preset"] != nil && AIIntentGuard.mentions($0.title, in: text) }
            guard !presets.isEmpty else { return note("How long should the timer be?") }
            return offer(presets.prefix(5).map { preset in
                AIProposedAction(kind: .startTimer, module: .clock, title: "Start preset timer?", recipientOrTarget: "Clock",
                                 subtitle: preset.detail, body: preset.title, metadata: ["seconds": preset.metadata["preset"] ?? "", "reason": reason])
            }, "Which timer?")

        case "log_food":
            guard text.firstMatch(of: /(?i)\b(?:yesterday|last night|(?:mon|tues|wednes|thurs|fri|satur|sun)day)/) == nil else {
                return note("Ask logs food for today. Add other days in Health.")
            }
            guard let energy = text.firstMatch(of: /(?i)\b(\d{1,3}(?:,\d{3})+|\d{1,5})(?:\.\d+)? ?(?:kcal|calories|cals|cal)\b/),
                  let kilocalories = Double(energy.1.replacingOccurrences(of: ",", with: "")), kilocalories <= 10_000 else {
                return note("How many calories was it?")
            }
            let protein = text.firstMatch(of: /(?i)(\d{1,4}(?:\.\d)?) ?g(?:rams)?(?: of)? protein/).flatMap { Double($0.1) }
            let lower = text.lowercased()
            let meal = ["breakfast", "lunch", "dinner"].first { lower.contains($0) } ?? (lower.contains("snack") ? "snacks" : nil)
            let name = text.replacing(/(?i)^.*?\blog\s+/, with: "")
                .replacing(/(?i)\b(?:\d{1,3}(?:,\d{3})+|\d{1,5})(?:\.\d+)? ?(?:kcal|calories|cals|cal)\b/, with: "")
                .replacing(/(?i)\b\d{1,4}(?:\.\d)? ?g(?:rams)?(?: of)? protein\b/, with: "")
                .replacing(/(?i)\b(?:for |my |as )?(?:breakfast|lunch|dinner|snacks?)\b/, with: "")
                .replacing(/(?i)\b(?:with|and|at|for|of)\s*$/, with: "")
                .split(separator: " ").joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
            guard !name.isEmpty else { return note("What did you eat?") }
            var metadata = ["kcal": String(kilocalories), "reason": reason]
            if let protein { metadata["protein"] = String(protein) }
            if let meal { metadata["meal"] = meal }
            let parts = [meal?.capitalized, "\(Int(kilocalories.rounded()).formatted()) kcal", protein.map { "\($0.formatted()) g protein" }].compactMap { $0 }
            return offer([AIProposedAction(kind: .logFood, module: .health, title: "Log food?", recipientOrTarget: "Health",
                                           subtitle: parts.joined(separator: " · "), body: name.capitalizedFirst, metadata: metadata)], "")

        default:
            let lower = text.lowercased()
            let goals: [(word: String, key: String, name: String, unit: String, range: ClosedRange<Double>)] = [
                ("protein", "protein", "Protein", " g", 1...600), ("carb", "carbs", "Carbs", " g", 1...600), ("fat", "fat", "Fat", " g", 1...600),
                ("calorie", "kcal", "Calories", " kcal", 1_000...6_000), ("step", "steps", "Steps", "", 1_000...50_000),
            ]
            // The word right before "goal", and the number after "to". Any other number is about something else.
            let plain = lower.replacingOccurrences(of: ",", with: "")
            let word = lower.firstMatch(of: /\b(protein|carb|fat|calorie|step)s? (?:goal|target)\b/).map { String($0.1) }
            let numbers = plain.matches(of: /\d+(?:\.\d+)?/).compactMap { Double($0.0) }
            let after = plain.firstMatch(of: /\bto (\d+(?:\.\d+)?)/).flatMap { Double($0.1) }
            // "Raise it by 20" is a change, not a goal of 20.
            if after == nil, plain.firstMatch(of: /\b(?:by|raise|increase|up|bump|add|lower|reduce|decrease|cut|drop|more|less)\b/) != nil {
                return note("What should the goal be?")
            }
            guard let goal = goals.first(where: { $0.word == word }), let number = after ?? (numbers.count == 1 ? numbers[0] : nil) else {
                return note("What should the goal be?")
            }
            guard goal.range.contains(number) else { return note("That isn’t a goal Health can keep.") }
            let old = (context[.health] ?? []).first { $0.id == "goals" }?.metadata[goal.key]
            let new = Int(number.rounded()).formatted() + goal.unit
            return offer([AIProposedAction(kind: .setHealthGoal, module: .health, title: "Update daily goal?", recipientOrTarget: "Health",
                                           subtitle: old.flatMap(Double.init).map { "\(Int($0.rounded()).formatted())\(goal.unit) → \(new)" } ?? new,
                                           body: goal.name, metadata: ["goal": goal.key, "value": String(number.rounded()), "from": old ?? "", "reason": reason])], "")
        }
    }

    private static func lists(named name: String, in context: [ModuleID: [AIContextItem]]) -> [AIContextItem] {
        let all = (context[.tasks] ?? []).filter { $0.metadata["isList"] == "1" }
        let exact = all.filter { $0.title.localizedCaseInsensitiveCompare(name) == .orderedSame }
        return exact.isEmpty ? all.filter { AIIntentGuard.mentionsAll(name, in: $0.title) } : exact
    }

    /// Someone by the @username typed, or by the name of exactly one person you already chat with.
    private static func person(in text: String, after word: String, _ context: [ModuleID: [AIContextItem]]) -> (handle: String, name: String)? {
        // Only a handle straight after the word that says who it's for: "Notes from @alex with @jules" goes to
        // @jules. Two people there is asked about, never guessed.
        var typed: String?
        var place = text.startIndex
        while let marker = text.range(of: "\\b" + word + "\\s+(?=@)", options: [.regularExpression, .caseInsensitive], range: place..<text.endIndex) {
            typed = String(text[marker.upperBound...])
            place = marker.upperBound
        }
        if let typed, let handle = handle(in: typed), typed.lowercased().hasPrefix("@" + handle) {
            let others = typed.dropFirst(handle.count + 1).range(of: "^\\s*(?:,|and\\b|&|\\+)\\s*@", options: [.regularExpression, .caseInsensitive])
            return others == nil ? (handle, handle) : nil
        }
        guard let name = AIIntentGuard.person(after: [word + " "], in: text) else { return nil }
        let chats = (context[.messages] ?? []).filter { $0.metadata["handle"] != nil && AIIntentGuard.mentionsAll(name, in: $0.title) }
        guard chats.count == 1, let handle = chats[0].metadata["handle"] else { return nil }
        return (handle, chats[0].title)
    }
}
