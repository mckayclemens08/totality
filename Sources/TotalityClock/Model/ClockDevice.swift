import Foundation
import TotalityCore

/// Which sound an alarm or timer rings with.
public enum ClockSound: Codable, Hashable, Sendable {
    /// iOS's own alarm sound.
    case standard
    /// One of the tones Totality makes on the device, so there's nobody's music to license.
    case tone(ClockTone)
    /// A sound the person added, by its ID in `ClockDevice.sounds`.
    case own(UUID)
}

/// The tones that come with Totality. Each is drawn from sine waves on the device the first time it's
/// needed, so they are royalty free by construction.
public enum ClockTone: String, Codable, CaseIterable, Hashable, Sendable {
    case chime, pulse, rise

    public var name: String {
        switch self {
        case .chime: "Chime"
        case .pulse: "Pulse"
        case .rise: "Rise"
        }
    }
}

/// A sound the person added. The file sits in the app's Library/Sounds folder unencrypted, because iOS
/// plays it from there; only its name is kept in the sealed record.
public struct OwnSound: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    /// The file's name in Library/Sounds.
    public var fileName: String

    public init(id: UUID = UUID(), name: String, fileName: String) {
        self.id = id
        self.name = name
        self.fileName = fileName
    }
}

/// One alarm. Weekdays use `Calendar`'s numbers: 1 is Sunday, 7 is Saturday.
public struct ClockAlarm: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var hour: Int
    public var minute: Int
    /// iOS shows this on the Lock Screen when the alarm rings.
    public var label: String
    /// Empty means it rings once, at the next `hour:minute`, or at `date` when that's set.
    public var weekdays: Set<Int>
    /// A one-time alarm on a set day, like one made from a Calendar event.
    public var date: Date?
    public var snoozes: Bool
    public var isOn: Bool
    public var sound: ClockSound
    /// What it was made from, like the Calendar event it wakes you for.
    public var source: TaskSource?
    /// Last edit time for sealed sync (CLK-02). Optional for alarms saved before sync.
    public var updatedAt: Date?
    /// True when this alarm arrived from another device and hasn't been turned on here yet.
    public var fromOtherDevice: Bool?

    public init(
        id: UUID = UUID(), hour: Int, minute: Int, label: String = "", weekdays: Set<Int> = [], date: Date? = nil,
        snoozes: Bool = true, isOn: Bool = true, sound: ClockSound = .standard, source: TaskSource? = nil,
        updatedAt: Date? = nil, fromOtherDevice: Bool? = nil
    ) {
        self.id = id
        self.hour = hour
        self.minute = minute
        self.label = label
        self.weekdays = weekdays
        self.date = date
        self.snoozes = snoozes
        self.isOn = isOn
        self.sound = sound
        self.source = source
        self.updatedAt = updatedAt
        self.fromOtherDevice = fromOtherDevice
    }

    public var repeats: Bool { !weekdays.isEmpty }

    /// Whether an edit changed anything from what was saved. A dated alarm saved in another time zone reads
    /// its hour from the date here, which alone is no change.
    public func isEdited(from saved: ClockAlarm, in calendar: Calendar) -> Bool {
        self != saved.date.map { saved.retimed(to: $0, in: calendar) } ?? saved
    }

    /// The alarm at another time. It stays on or off as it was.
    public func retimed(to time: Date, in calendar: Calendar) -> ClockAlarm {
        var result = self
        let parts = calendar.dateComponents([.hour, .minute], from: time)
        result.hour = parts.hour ?? hour
        result.minute = parts.minute ?? minute
        if result.date != nil { result.date = time }
        return result
    }
}

/// Bedtime and wake-up: a wake alarm on chosen days, and a reminder a little before bed.
public struct SleepSchedule: Codable, Hashable, Sendable {
    public var bedHour: Int
    public var bedMinute: Int
    public var wakeHour: Int
    public var wakeMinute: Int
    public var weekdays: Set<Int>
    /// How long before bedtime the reminder comes. Zero means at bedtime.
    public var remindMinutes: Int
    public var isOn: Bool
    public var sound: ClockSound
    public var updatedAt: Date?
    /// Was on where it came from, and hasn't been turned on here yet.
    public var fromOtherDevice: Bool?

    public init(
        bedHour: Int = 22, bedMinute: Int = 30, wakeHour: Int = 6, wakeMinute: Int = 30,
        weekdays: Set<Int> = [2, 3, 4, 5, 6], remindMinutes: Int = 15, isOn: Bool = false, sound: ClockSound = .standard,
        updatedAt: Date? = nil
    ) {
        self.bedHour = bedHour
        self.bedMinute = bedMinute
        self.wakeHour = wakeHour
        self.wakeMinute = wakeMinute
        self.weekdays = weekdays
        self.remindMinutes = remindMinutes
        self.isOn = isOn
        self.sound = sound
        self.updatedAt = updatedAt
    }

    /// The wake-up as an alarm, under one fixed ID so it's replaced, never doubled.
    public var wakeAlarm: ClockAlarm {
        ClockAlarm(
            id: Self.wakeID, hour: wakeHour, minute: wakeMinute, label: "Wake up", weekdays: weekdays,
            snoozes: true, isOn: isOn, sound: sound
        )
    }

    /// How long in bed, in minutes.
    public var sleepMinutes: Int {
        let bed = bedHour * 60 + bedMinute
        let wake = wakeHour * 60 + wakeMinute
        return (wake - bed + 24 * 60) % (24 * 60)
    }

    public static let wakeID = UUID(uuidString: "C10C0000-0000-4000-8000-00000000BED0")!
}

/// Where a running count started on this iPhone's own steady clock, which counts through sleep and never
/// moves when the date or time is changed. It means nothing after a restart, which `boot` tells.
public struct ClockAnchor: Codable, Hashable, Sendable {
    public var boot: String
    /// The steady clock's reading at the start.
    public var ticks: TimeInterval
    /// The wall-clock start it belongs to.
    public var start: Date

    /// Where the start really is on today's wall clock, if the clock was changed since. Nil when it holds.
    public func corrected(boot: String, ticks now: TimeInterval, wall: Date, start current: Date) -> Date? {
        guard self.boot == boot, start == current else { return nil }
        let expected = wall.addingTimeInterval(-(now - ticks))
        return abs(expected.timeIntervalSince(current)) > 2 ? expected : nil
    }
}

/// A timer that's running or paused. It's a start time and a length, so it keeps counting with the app
/// closed.
public struct RunningTimer: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var label: String
    public var seconds: Int
    /// When the current run started. Nil while paused.
    public var startedAt: Date?
    /// Time counted before `startedAt`.
    public var banked: TimeInterval
    public var sound: ClockSound
    /// Kept so a change of clocks doesn't change what's left.
    public var anchor: ClockAnchor?

    public init(id: UUID = UUID(), label: String, seconds: Int, startedAt: Date?, banked: TimeInterval = 0, sound: ClockSound = .standard) {
        self.id = id
        self.label = label
        self.seconds = seconds
        self.startedAt = startedAt
        self.banked = banked
        self.sound = sound
    }

    public var isPaused: Bool { startedAt == nil }

    public func elapsed(at now: Date) -> TimeInterval {
        min(TimeInterval(seconds), banked + (startedAt.map { max(0, now.timeIntervalSince($0)) } ?? 0))
    }

    public func remaining(at now: Date) -> TimeInterval {
        max(0, TimeInterval(seconds) - elapsed(at: now))
    }

    public func progress(at now: Date) -> Double {
        seconds > 0 ? elapsed(at: now) / TimeInterval(seconds) : 1
    }

    /// When it rings, while it's running.
    public var endsAt: Date? {
        startedAt.map { $0.addingTimeInterval(TimeInterval(seconds) - banked) }
    }

    public func isFinished(at now: Date) -> Bool { remaining(at: now) <= 0 }

    public mutating func pause(at now: Date) {
        guard startedAt != nil else { return }
        banked = elapsed(at: now)
        startedAt = nil
    }

    public mutating func resume(at now: Date) {
        guard startedAt == nil else { return }
        startedAt = now
    }
}

/// What the Clock keeps locally per device (timers, custom sound files, and each device's own on/off
/// state for alarms and bedtime).
public struct ClockDevice: Codable, Equatable, Sendable {
    public var alarms: [ClockAlarm]
    public var sleep: SleepSchedule
    public var timers: [RunningTimer]
    public var sounds: [OwnSound]
    public var updatedAt: Date
    /// The stopwatch's anchor on this iPhone. The stopwatch itself syncs; this never does.
    public var stopwatchAnchor: ClockAnchor?
    /// The iPhone these on and off switches were set on. A backup put on another iPhone carries this
    /// record with it, and that's how it's known. Nil in records kept before this.
    public var hardwareID: String?

    public init(alarms: [ClockAlarm] = [], sleep: SleepSchedule = SleepSchedule(), timers: [RunningTimer] = [], sounds: [OwnSound] = [], updatedAt: Date = .distantPast) {
        self.alarms = alarms
        self.sleep = sleep
        self.timers = timers
        self.sounds = sounds
        self.updatedAt = updatedAt
    }

    /// Belongs to `hardware` from now on. If it was another iPhone's, everything that rings goes off here
    /// until the person turns it on, so two phones never ring for one choice.
    public func moved(to hardware: String) -> ClockDevice {
        var result = self
        result.hardwareID = hardware
        guard let hardwareID, hardwareID != hardware else { return result }
        for index in result.alarms.indices where result.alarms[index].isOn {
            result.alarms[index].isOn = false
            result.alarms[index].fromOtherDevice = true
        }
        if result.sleep.isOn {
            result.sleep.isOn = false
            result.sleep.fromOtherDevice = true
        }
        for index in result.timers.indices { result.timers[index].pause(at: result.updatedAt) }
        return result
    }
}

/// Alarms and bedtime synced sealed across devices (CLK-02, GAP-38).
/// A new phone receives alarms turned off until the person chooses to turn them on there.
public struct ClockAlarmsRecord: Codable, Equatable, Sendable, MergedRecord {
    public var alarms: [ClockAlarm]
    public var removedAlarms: [UUID: Date]
    public var sleep: SleepSchedule?
    public var sleepUpdatedAt: Date

    public init(
        alarms: [ClockAlarm] = [],
        removedAlarms: [UUID: Date] = [:],
        sleep: SleepSchedule? = nil,
        sleepUpdatedAt: Date = .distantPast
    ) {
        self.alarms = alarms
        self.removedAlarms = removedAlarms
        self.sleep = sleep
        self.sleepUpdatedAt = sleepUpdatedAt
    }

    public static func merged(_ one: ClockAlarmsRecord, _ other: ClockAlarmsRecord) -> ClockAlarmsRecord {
        let removed = one.removedAlarms.merging(other.removedAlarms, uniquingKeysWith: max)
        var byID: [UUID: ClockAlarm] = [:]
        for alarm in one.alarms + other.alarms {
            let stamp = alarm.updatedAt ?? .distantPast
            if let gone = removed[alarm.id], gone >= stamp { continue }
            if let existing = byID[alarm.id], (existing.updatedAt ?? .distantPast) > stamp { continue }
            byID[alarm.id] = alarm
        }
        let (sleep, sleepAt) = other.sleepUpdatedAt > one.sleepUpdatedAt
            ? (other.sleep, other.sleepUpdatedAt)
            : (one.sleep, one.sleepUpdatedAt)
        return ClockAlarmsRecord(
            alarms: byID.values.sorted { ($0.hour, $0.minute, $0.id.uuidString) < ($1.hour, $1.minute, $1.id.uuidString) },
            removedAlarms: removed,
            sleep: sleep,
            sleepUpdatedAt: sleepAt
        )
    }

    /// Combines synced alarms into this device's local `ClockDevice`.
    /// Any alarm that wasn't already on this device arrives switched OFF (`isOn = false`, `fromOtherDevice = true`),
    /// and a local device's own on/off switch and custom sound files are always preserved.
    public func applied(to local: ClockDevice) -> ClockDevice {
        var result = local
        var localByID = Dictionary(uniqueKeysWithValues: local.alarms.map { ($0.id, $0) })
        let localSoundIDs = Set(local.sounds.map(\.id))

        for (goneID, goneAt) in removedAlarms {
            if let mine = localByID[goneID], goneAt >= (mine.updatedAt ?? .distantPast) {
                localByID[goneID] = nil
            }
        }
        for remote in alarms {
            let sanitizedSound: ClockSound
            if case .own(let sid) = remote.sound, !localSoundIDs.contains(sid) {
                sanitizedSound = .standard
            } else {
                sanitizedSound = remote.sound
            }
            if let mine = localByID[remote.id] {
                if (remote.updatedAt ?? .distantPast) > (mine.updatedAt ?? .distantPast) {
                    var updated = remote
                    updated.isOn = mine.isOn
                    updated.fromOtherDevice = mine.fromOtherDevice
                    updated.sound = sanitizedSound
                    localByID[remote.id] = updated
                }
            } else {
                var incoming = remote
                incoming.isOn = false
                incoming.fromOtherDevice = true
                incoming.sound = sanitizedSound
                localByID[remote.id] = incoming
            }
        }
        result.alarms = localByID.values.sorted { ($0.hour, $0.minute, $0.id.uuidString) < ($1.hour, $1.minute, $1.id.uuidString) }

        if let remoteSleep = sleep, sleepUpdatedAt > (local.sleep.updatedAt ?? .distantPast) {
            var next = remoteSleep
            // Never turn bedtime on automatically on another device.
            next.isOn = local.sleep.isOn
            next.fromOtherDevice = remoteSleep.isOn && !next.isOn ? true : nil
            if case .own(let sid) = next.sound, !localSoundIDs.contains(sid) { next.sound = .standard }
            next.updatedAt = sleepUpdatedAt
            result.sleep = next
        }
        return result
    }
}

/// It never syncs, but a key move can leave two copies on the device. The later one is kept whole.
extension ClockDevice: MergedRecord {
    public static func merged(_ one: ClockDevice, _ other: ClockDevice) -> ClockDevice {
        LaterWins.pick(one, other, updated: \.updatedAt)
    }
}
