import Foundation
import Darwin

public enum TimerDisplayFormat: String, Codable, CaseIterable {
    case totalMinutes, hoursMinutes

    public var menuTitle: String {
        switch self {
        case .totalMinutes: return "总分钟 · 90分00秒"
        case .hoursMinutes: return "小时 / 分钟 · 1时30分00秒"
        }
    }

    public func string(seconds: TimeInterval, countingDown: Bool) -> String {
        let safe = seconds.isFinite ? max(0, min(seconds, Double(Int.max / 4))) : 0
        let value = Int(countingDown ? ceil(safe) : floor(safe))
        let secondsText = String(format: "%02d", value % 60)
        if self == .hoursMinutes, value >= 3600 {
            return "\(value / 3600)时\(String(format: "%02d", value / 60 % 60))分\(secondsText)秒"
        }
        return "\(String(format: "%02d", value / 60))分\(secondsText)秒"
    }
}

public enum ClockTimerMode: String, Codable { case countdown, elapsed }
public enum ClockTimerInput: String, Codable { case duration, targetTime }
public enum ClockTimerState: String, Codable { case idle, running, paused }

public enum TimerInputError: Error, LocalizedError {
    case invalidDuration, invalidTarget, zeroCountdown

    public var errorDescription: String? {
        switch self {
        case .invalidDuration: return "请输入有效的小时和分钟"
        case .invalidTarget: return "请输入有效的 24 小时制时间"
        case .zeroCountdown: return "倒计时必须大于 0；从零计时请切换为 −"
        }
    }
}

public enum TimerInputParser {
    public static let maximumDurationFieldValue = 9_999
    private static let maximumDuration = maximumDurationFieldValue * (3600 + 60)

    public static func duration(_ input: String) throws -> TimeInterval {
        if input.hasSuffix("秒") {
            let seconds = input.dropLast()
            let digits = seconds.hasSuffix(".0") ? seconds.dropLast(2) : seconds
            guard let value = unsignedInteger(digits), value <= maximumDuration else {
                throw TimerInputError.invalidDuration
            }
            return TimeInterval(value)
        }
        guard let minutes = unsignedInteger(input[...]), minutes <= maximumDuration / 60 else {
            throw TimerInputError.invalidDuration
        }
        return TimeInterval(minutes * 60)
    }

    public static func targetTime(_ input: String) throws -> (hour: Int, minute: Int) {
        let parts = input.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0].count == 2, parts[1].count == 2,
              let hour = unsignedInteger(parts[0]), hour <= 23,
              let minute = unsignedInteger(parts[1]), minute <= 59 else {
            throw TimerInputError.invalidTarget
        }
        return (hour, minute)
    }

    public static func targetDate(_ input: String, now: Date, calendar: Calendar = .current) throws -> Date {
        let (hour, minute) = try targetTime(input)
        let components = DateComponents(hour: hour, minute: minute, second: 0)
        guard let date = calendar.nextDate(after: now, matching: components, matchingPolicy: .nextTime) else {
            throw TimerInputError.invalidTarget
        }
        return date
    }

    private static func unsignedInteger(_ text: Substring) -> Int? {
        guard text.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return Int(text)
    }
}

public struct TimerInstant: Codable, Equatable {
    public let uptime: TimeInterval
    public let bootID: String

    public init(uptime: TimeInterval, bootID: String) {
        self.uptime = uptime
        self.bootID = bootID
    }

    private static let bootID: String = {
        var size: size_t = 0
        guard sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0, size > 0 else {
            return UUID().uuidString
        }
        var bytes = [CChar](repeating: 0, count: size)
        guard sysctlbyname("kern.bootsessionuuid", &bytes, &size, nil, 0) == 0 else {
            return UUID().uuidString
        }
        return String(cString: bytes)
    }()

    public static func current() -> TimerInstant {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        let seconds = Double(mach_continuous_time()) * Double(info.numer) / Double(info.denom) / 1_000_000_000
        return TimerInstant(uptime: seconds, bootID: bootID)
    }
}

public struct ClockTimer: Codable, Equatable, Identifiable {
    private static let maximumRecordedDuration: TimeInterval = 999_999 * 60

    public let id: UUID
    public var mode: ClockTimerMode = .countdown
    public var inputKind: ClockTimerInput = .duration
    public var input = "5"
    public private(set) var state: ClockTimerState = .idle
    public private(set) var duration: TimeInterval = 0
    public private(set) var accumulated: TimeInterval = 0
    public private(set) var startedAt: Date?
    private var overtime: Bool?
    private var continuousStart: TimerInstant?
    public private(set) var notificationOccurrenceID: UUID?
    public var isOvertime: Bool { overtime == true }
    public var countsDown: Bool { mode == .countdown && !isOvertime }

    public init(id: UUID = UUID()) { self.id = id }

    public var isValid: Bool {
        (mode == .countdown || inputKind == .duration) &&
        duration.isFinite && accumulated.isFinite && duration >= 0 &&
        (accumulated >= 0 || (inputKind == .targetTime && mode == .countdown &&
                              (state == .running || state == .paused))) &&
        (duration - accumulated).isFinite &&
        (inputKind == .targetTime || duration <= Self.maximumRecordedDuration) &&
        (state != .running || startedAt?.timeIntervalSince1970.isFinite == true) &&
        (state == .idle || mode == .elapsed || notificationOccurrenceID != nil) &&
        (continuousStart.map { $0.uptime.isFinite && $0.uptime >= 0 && !$0.bootID.isEmpty } ?? true)
    }

    public func elapsed(at date: Date, instant: TimerInstant? = nil) -> TimeInterval {
        guard state == .running else { return accumulated }
        if inputKind == .duration, let start = continuousStart, let instant,
           start.bootID == instant.bootID, start.uptime.isFinite, instant.uptime.isFinite,
           instant.uptime >= start.uptime {
            return accumulated + instant.uptime - start.uptime
        }
        let delta = date.timeIntervalSince(startedAt ?? date)
        return accumulated + (inputKind == .targetTime ? delta : max(0, delta))
    }

    public func seconds(at date: Date, instant: TimerInstant? = nil) -> TimeInterval {
        let elapsed = elapsed(at: date, instant: instant)
        if mode == .countdown {
            return isOvertime ? max(0, elapsed - duration) : max(0, duration - elapsed)
        }
        return elapsed
    }

    public mutating func reanchor(at date: Date, instant: TimerInstant?) {
        guard state == .running, inputKind == .duration else { return }
        accumulated = elapsed(at: date, instant: instant)
        startedAt = date
        continuousStart = instant
    }

    public var deadline: Date? {
        guard countsDown, state == .running, let startedAt else { return nil }
        return startedAt.addingTimeInterval(duration - accumulated)
    }

    public mutating func start(at date: Date, calendar: Calendar = .current, instant: TimerInstant? = nil) throws {
        let value: TimeInterval
        if inputKind == .targetTime {
            guard mode == .countdown else { throw TimerInputError.invalidTarget }
            value = try TimerInputParser.targetDate(input, now: date, calendar: calendar).timeIntervalSince(date)
        } else {
            value = try TimerInputParser.duration(input)
        }
        guard mode == .elapsed || value > 0 else { throw TimerInputError.zeroCountdown }
        duration = value
        accumulated = mode == .elapsed ? value : 0
        startedAt = date
        continuousStart = inputKind == .duration ? instant : nil
        overtime = nil
        state = .running
        notificationOccurrenceID = countsDown ? UUID() : nil
    }

    public mutating func toggleMode() {
        let wasCountingDown = countsDown
        reset()
        mode = wasCountingDown ? .elapsed : .countdown
        if mode == .elapsed {
            inputKind = .duration
            input = "0"
        }
    }

    public mutating func pause(at date: Date, instant: TimerInstant? = nil) {
        guard state == .running else { return }
        finishIfNeeded(at: date, instant: instant)
        accumulated = elapsed(at: date, instant: instant)
        if inputKind == .targetTime && isOvertime { accumulated = max(duration, accumulated) }
        startedAt = nil
        continuousStart = nil
        state = .paused
    }

    public mutating func resume(at date: Date, instant: TimerInstant? = nil) {
        guard state == .paused else { return }
        startedAt = date
        continuousStart = inputKind == .duration ? instant : nil
        state = .running
        if countsDown { notificationOccurrenceID = UUID() }
    }

    @discardableResult public mutating func finishIfNeeded(at date: Date, instant: TimerInstant? = nil) -> Bool {
        guard state == .running, countsDown, seconds(at: date, instant: instant) <= 0 else { return false }
        overtime = true
        return true
    }

    public mutating func reset() {
        state = .idle
        duration = 0
        accumulated = 0
        startedAt = nil
        continuousStart = nil
        overtime = nil
        notificationOccurrenceID = nil
    }
}

public final class ClockTimerStore {
    private let defaults: UserDefaults
    private let key = "FloatingClock.timers.v1"
    private let recoveryKey = "FloatingClock.timers.v1.recovered"
    private let lastGoodKey = "FloatingClock.timers.v1.recovered.lastGood"
    private var usesRecoverySnapshot: Bool?
    private var damagedSnapshot: Any?
    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    public func load() -> [ClockTimer] {
        let lastGood = defaults.object(forKey: lastGoodKey)
        let snapshot = defaults.object(forKey: recoveryKey) ?? lastGood
        guard let archive = snapshot ?? defaults.object(forKey: key) else {
            usesRecoverySnapshot = false
            damagedSnapshot = nil
            return []
        }
        let decoded = (archive as? Data).flatMap { try? JSONDecoder().decode(TimerArchive.self, from: $0) }
        var ids = Set<UUID>()
        let uniqueTimers = (decoded?.timers ?? []).filter { ids.insert($0.id).inserted }
        let damaged = decoded == nil || decoded?.hasInvalidRecords == true ||
            uniqueTimers.count != decoded?.timers.count || uniqueTimers.count > 3
        usesRecoverySnapshot = snapshot != nil || damaged
        // Preserve a damaged recovery snapshot too, before a subsequent save replaces it.
        damagedSnapshot = snapshot != nil && damaged ? archive : nil
        if damagedSnapshot != nil, uniqueTimers.isEmpty,
           let fallback = (lastGood ?? defaults.object(forKey: key)) as? Data,
           let timers = try? JSONDecoder().decode([ClockTimer].self, from: fallback),
           timers.count <= 3, timers.allSatisfy(\.isValid), Set(timers.map(\.id)).count == timers.count {
            return timers
        }
        return Array(uniqueTimers.prefix(3))
    }

    public func loadNotificationRequestIndex() -> [String: [String: [String]]] {
        defaults.dictionary(forKey: "FloatingClock.notificationRequestIndex.v1") as? [String: [String: [String]]] ?? [:]
    }

    public func saveNotificationRequestIndex(_ index: [String: [String: [String]]]) {
        let key = "FloatingClock.notificationRequestIndex.v1"
        if index.isEmpty { defaults.removeObject(forKey: key) } else { defaults.set(index, forKey: key) }
        defaults.synchronize()
    }

    public func save(_ timers: [ClockTimer]) {
        if usesRecoverySnapshot == nil { _ = load() }
        guard let data = try? JSONEncoder().encode(Array(timers.prefix(3))) else { return }
        if usesRecoverySnapshot == true {
            if let damagedSnapshot {
                defaults.set(damagedSnapshot, forKey: "\(recoveryKey).backup.\(UUID().uuidString)")
                self.damagedSnapshot = nil
            }
            defaults.set(data, forKey: recoveryKey)
            defaults.set(data, forKey: lastGoodKey)
        } else {
            defaults.set(data, forKey: key)
        }
    }
}

private struct TimerArchive: Decodable {
    let timers: [ClockTimer]
    let hasInvalidRecords: Bool

    init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        var timers: [ClockTimer] = []
        var hasInvalidRecords = false
        while !container.isAtEnd {
            let record = try container.superDecoder()
            if let timer = try? ClockTimer(from: record), timer.isValid {
                timers.append(timer)
            } else {
                hasInvalidRecords = true
            }
        }
        self.timers = timers
        self.hasInvalidRecords = hasInvalidRecords
    }
}
