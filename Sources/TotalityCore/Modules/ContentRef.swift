import Foundation

public enum Visibility: String, Codable, Sendable, CaseIterable {
    case `private`, contacts, `public`
}

public enum ContentKind: String, Codable, Sendable, CaseIterable {
    case file, note, doc, photo, video, audio, post, event, transaction
    case aiMemory = "ai_memory"
    case bookmark
    /// One message's marks, and one account's mail settings. Mail itself comes from the mail server.
    case mailMarks = "mail_marks"
    case mailSettings = "mail_settings"
    /// The public keys one account has pinned for the people it mails. Kept apart from the settings so a
    /// pin is never lost to a settings conflict, a rollback, or a delete.
    case mailKeys = "mail_keys"
    /// A draft being written: its words in the sealed metadata, its files in the sealed body.
    case mailDraft = "mail_draft"
    /// One outside mail account (iCloud or Gmail) added beside the Totality address: which provider, the
    /// address, the Send switch, and its app password, all sealed, so the server holds only ciphertext.
    case mailOutside = "mail_outside"
    /// A photo album: its name, sealed. Which photos are in it is in each photo's sealed details.
    case photoAlbum = "photo_album"
    /// The Reader's linked Google Drive folders and the Drive files opened from them, as one sealed record
    /// per person. Listings, downloaded files and Google sign-ins stay on each device.
    case readerDrive = "reader_drive"
    /// Where the person stopped in each Reader file, as one sealed record per person, so a file opens there on
    /// every device. Which items, and where in them, stay inside the seal.
    case readerPlaces = "reader_places"
    /// One task: its title, notes, dates, checklist and tags, all sealed in the metadata (issue 123).
    case task
    /// One list of tasks, such as a project or an area: its name and settings, sealed (issue 123).
    case taskList = "task_list"
    /// Which modules the person removed from Home, as one sealed record per person, so the choice follows
    /// them to each device. The tiles' sizes and places stay on each device.
    case homeLayout = "home_layout"
    /// The places saved in Weather, names and coordinates, as one sealed record per person (issue 203).
    case weatherPlaces = "weather_places"
    /// The Clock's world cities, timer presets and stopwatch laps, as one sealed record per person (issue
    /// 204).
    case clockItems = "clock_items"
    /// The Clock's alarms and bedtime schedule, synced sealed per person. Alarms arriving on a new device
    /// start turned off until the person enables them there.
    case clockAlarms = "clock_alarms"
    /// One card in Contacts: names, numbers, addresses, birthday, notes, labels, photo and any @username
    /// link, all sealed in the metadata (issue 205). Not the server's `contacts` table, which is the
    /// account graph and is left alone.
    case contact
    /// People's call history, synced sealed as one record per person.
    case callLog = "call_log"
    /// One hike recorded in Hiking: its track and stats, sealed and synced across devices.
    case hike
    /// A trail saved for offline use, sealed and synced.
    case hikeTrail = "hike_trail"
    /// Trail groups saved in Hiking, sealed and synced as one record.
    case hikeGroups = "hike_groups"
    /// A reusable trip template in Hiking, sealed and synced.
    case hikeTemplate = "hike_template"
    /// One earlier version of a Reader doc, sealed with its body in storage.
    case docVersion = "doc_version"
    /// The list of earlier versions for a Reader doc, sealed and synced.
    case docVersions = "doc_versions"
    /// Alerts set on Google Calendar events, sealed and synced per person (never sent to Google).
    case calendarAlerts = "calendar_alerts"
    /// Sealed Music library catalog, playlists, and OpenSubsonic server metadata.
    case musicCatalog = "music_catalog"
    /// Followed News publishers and saved stories, sealed and synced as one record per person.
    case newsLibrary = "news_library"
    /// Database automation rule definitions, sealed and synced as one record per person.
    case dbRules = "db_rules"
    /// A device-only reference to a publisher URL. It never enters the content_objects enum.
    case newsArticle = "news_article"
    /// One of Health's own things: a workout, a routine, a day's food, a saved food or exercise, or the goals
    /// (issue 304). One kind for all of them, so the server can't tell a meal from a workout. Everything is in
    /// the sealed metadata; Apple Health's own numbers never become a row.
    case healthItem = "health_item"
}

public enum ModuleID: String, Codable, Sendable, CaseIterable {
    case reader, calendar, mail, player, photos, money, ai, messages, calls, social, web, tasks, weather, clock, contacts, hiking, news, health, groups
}

/// Where an object's key lives, matching `content_objects.key_ref`.
public enum KeyRef: Hashable, Sendable {
    case crk(objectID: UUID)
    case room(roomID: String, eventID: String)
    case plain
}

extension KeyRef: RawRepresentable, Codable {
    public init?(rawValue: String) {
        let parts = rawValue.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        switch parts.first {
        case "plain" where parts.count == 2 && parts[1].isEmpty:
            self = .plain
        case "crk":
            guard parts.count == 2, let id = UUID(uuidString: parts[1]) else { return nil }
            self = .crk(objectID: id)
        case "mxroom":
            // Matrix room and event IDs can contain colons, but event IDs always start with $.
            guard parts.count == 2, let split = parts[1].range(of: ":$") else { return nil }
            let room = String(parts[1][..<split.lowerBound])
            let event = String(parts[1][parts[1].index(after: split.lowerBound)...])
            guard !room.isEmpty else { return nil }
            self = .room(roomID: room, eventID: event)
        default:
            return nil
        }
    }

    public var rawValue: String {
        switch self {
        case .crk(let id): "crk:\(id.uuidString.lowercased())"
        case .room(let room, let event): "mxroom:\(room):\(event)"
        case .plain: "plain:"
        }
    }
}

/// The only type modules use to refer to each other's content. The preview is enough to draw a
/// chip for content the rendering module does not understand.
public struct ContentRef: Codable, Hashable, Sendable {
    public struct Preview: Codable, Hashable, Sendable {
        public let title: String
        public let thumbnailKey: String?

        public init(title: String, thumbnailKey: String? = nil) {
            self.title = title
            self.thumbnailKey = thumbnailKey
        }
    }

    public let module: ModuleID
    public let kind: ContentKind
    public let id: UUID
    public let keyRef: KeyRef
    public let preview: Preview

    public init(module: ModuleID, kind: ContentKind, id: UUID, keyRef: KeyRef, preview: Preview) {
        self.module = module
        self.kind = kind
        self.id = id
        self.keyRef = keyRef
        self.preview = preview
    }
}
