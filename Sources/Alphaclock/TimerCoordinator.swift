import AppKit
import ClockCore
import Darwin
import UserNotifications

protocol TimerNotificationScheduling: AnyObject {
    func configure(store: ClockTimerStore, timers: [ClockTimer])
    func beginRecovery()
    func schedule(_ timer: ClockTimer, completion: @escaping (String?) -> Void)
    func cancel(_ id: UUID)
    func endRecovery()
    func preserveDueNotification(_ timer: ClockTimer)
    func prepareForTermination(_ completion: @escaping () -> Void) -> Bool
}

extension TimerNotificationScheduling {
    func configure(store: ClockTimerStore, timers: [ClockTimer]) {}
    func beginRecovery() {}
    func endRecovery() {}
    func preserveDueNotification(_ timer: ClockTimer) {}
    func prepareForTermination(_ completion: @escaping () -> Void) -> Bool { false }
}

protocol TimerNotificationCenter: AnyObject {
    func pending(_ completion: @escaping ([UNNotificationRequest]) -> Void)
    func delivered(_ completion: @escaping ([UNNotificationRequest]) -> Void)
    func authorize(_ completion: @escaping (Bool, Error?) -> Void)
    func add(_ request: UNNotificationRequest, completion: @escaping (Error?) -> Void)
    func removePending(_ identifiers: [String])
    func removeDelivered(_ identifiers: [String])
}

private final class SystemTimerNotificationCenter: TimerNotificationCenter {
    let center = UNUserNotificationCenter.current()
    func pending(_ completion: @escaping ([UNNotificationRequest]) -> Void) { center.getPendingNotificationRequests(completionHandler: completion) }
    func delivered(_ completion: @escaping ([UNNotificationRequest]) -> Void) { center.getDeliveredNotifications { completion($0.map(\.request)) } }
    func authorize(_ completion: @escaping (Bool, Error?) -> Void) { center.requestAuthorization(options: [.alert, .sound], completionHandler: completion) }
    func add(_ request: UNNotificationRequest, completion: @escaping (Error?) -> Void) { center.add(request, withCompletionHandler: completion) }
    func removePending(_ identifiers: [String]) { center.removePendingNotificationRequests(withIdentifiers: identifiers) }
    func removeDelivered(_ identifiers: [String]) { center.removeDeliveredNotifications(withIdentifiers: identifiers) }
}

private enum TimerNotificationRequest {
    private static let prefix = "FloatingClock.timer."
    private static let deadlineKey = "FloatingClock.deadline.v1"
    private static let kindKey = "FloatingClock.kind.v1"
    private static let occurrenceKey = "FloatingClock.occurrence.v1"
    private static let deadlineTolerance: TimeInterval = 0.001

    static func identifier(_ id: UUID, generation: UUID) -> String {
        "\(prefix)\(id.uuidString).\(generation.uuidString)"
    }

    static func timerID(_ identifier: String) -> UUID? {
        guard identifier.hasPrefix(prefix) else { return nil }
        let parts = identifier.dropFirst(prefix.count).split(separator: ".")
        guard parts.count == 2, let id = UUID(uuidString: String(parts[0])), UUID(uuidString: String(parts[1])) != nil else { return nil }
        return id
    }

    static func userInfo(for timer: ClockTimer, deadline: Date, occurrence: UUID) -> [String: Any] {
        [deadlineKey: deadline.timeIntervalSince1970, kindKey: timer.inputKind.rawValue, occurrenceKey: occurrence.uuidString]
    }

    static func canReusePending(_ request: UNNotificationRequest, timer: ClockTimer, deadline: Date, occurrence: UUID) -> Bool {
        let metadata = request.content.userInfo
        guard matchesOccurrence(request, timerID: timer.id, occurrence: occurrence),
              metadata[kindKey] as? String == timer.inputKind.rawValue,
              request.content.body == body(for: timer, deadline: deadline) else { return false }
        if timer.inputKind == .targetTime {
            guard let stored = metadata[deadlineKey] as? Double,
                  abs(stored - deadline.timeIntervalSince1970) < deadlineTolerance else { return false }
            return request.trigger is UNCalendarNotificationTrigger
        }
        return request.trigger is UNTimeIntervalNotificationTrigger
    }

    static func matchesOccurrence(_ request: UNNotificationRequest, timerID id: UUID, occurrence: UUID) -> Bool {
        timerID(request.identifier) == id && request.content.userInfo[occurrenceKey] as? String == occurrence.uuidString
    }

    static func body(for timer: ClockTimer, deadline: Date) -> String {
        guard timer.inputKind == .targetTime else {
            return "\(TimerDisplayFormat.hoursMinutes.string(seconds: timer.duration, countingDown: true)) 的倒计时已结束。"
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        let fire = Date(timeIntervalSince1970: ceil(deadline.timeIntervalSince1970))
        let seconds = Calendar.current.component(.second, from: fire)
        formatter.dateFormat = seconds == 0 ? "yyyy-MM-dd HH:mm" : "yyyy-MM-dd HH:mm:ss"
        return "已到达设定时间 \(formatter.string(from: fire))。"
    }
}

final class TimerNotifications: NSObject, TimerNotificationScheduling, UNUserNotificationCenterDelegate {
    private struct Schedule {
        let timer: ClockTimer
        let deadline: Date
        let occurrence: UUID
        let completion: (String?) -> Void
        let remaining: TimeInterval
        let scheduledAt: TimeInterval
        let isRecovery: Bool
    }

    private let center: TimerNotificationCenter
    private let now: () -> Date
    private let continuousTime: () -> TimeInterval
    private var generations: [UUID: UUID] = [:]
    private var known: [UUID: Set<String>] = [:]
    private var inFlight: [UUID: Set<String>] = [:]
    private var occurrenceIDs: [UUID: UUID] = [:]
    private var indexStore: ClockTimerStore?
    private var requestIndex: [String: [String: [String]]] = [:]
    private var pendingUserSubmissions: Set<UUID> = []
    private var canceledInFlight: Set<String> = []
    private let terminationTimeout: TimeInterval
    private var terminationDeadline: DispatchWorkItem?
    private var terminationWaiters: [() -> Void] = []
    private enum RecoveryPhase { case idle, collecting, awaitingSnapshot }
    private var recoveryPhase = RecoveryPhase.idle
    private var dueOccurrences: [UUID: UUID] = [:]
    private var recoverySchedules: [UUID: Schedule] = [:]
    private var recoveryCancellations: Set<UUID> = []
    private var protectedRecoveryRequests: [UUID: Set<String>] = [:]

    override convenience init() {
        let system = SystemTimerNotificationCenter()
        self.init(center: system)
        system.center.delegate = self
    }

    init(center: TimerNotificationCenter, now: @escaping () -> Date = Date.init,
         continuousTime: @escaping () -> TimeInterval = TimerNotifications.systemContinuousTime,
         terminationTimeout: TimeInterval = 5) {
        self.terminationTimeout = terminationTimeout
        self.center = center
        self.now = now
        self.continuousTime = continuousTime
        super.init()
    }

    private static func systemContinuousTime() -> TimeInterval {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return Double(mach_continuous_time()) * Double(info.numer) / Double(info.denom) / 1_000_000_000
    }

    func configure(store: ClockTimerStore, timers: [ClockTimer]) {
        indexStore = store
        let loaded = store.loadNotificationRequestIndex()
        let active = Set(timers.map { $0.id.uuidString })
        for (timerKey, occurrences) in loaded {
            guard let id = UUID(uuidString: timerKey) else { continue }
            for (occurrence, identifiers) in occurrences where UUID(uuidString: occurrence) != nil {
                let valid = identifiers.filter { TimerNotificationRequest.timerID($0) == id }
                if active.contains(timerKey) {
                    if !valid.isEmpty { requestIndex[timerKey, default: [:]][occurrence] = Array(Set(valid)) }
                } else {
                    center.removePending(valid)
                }
            }
        }
        if requestIndex != loaded { persistIndex() }
        timers.forEach { track($0) }
    }

    private func track(_ timer: ClockTimer) {
        occurrenceIDs[timer.id] = timer.notificationOccurrenceID
        guard let occurrences = requestIndex[timer.id.uuidString] else { return }
        let current = timer.notificationOccurrenceID?.uuidString
        let stale = Set(occurrences.filter { $0.key != current }.flatMap { $0.value })
        if !stale.isEmpty {
            center.removePending(Array(stale))
            forget(stale, timerID: timer.id)
        }
    }

    private func persistIndex() { indexStore?.saveNotificationRequestIndex(requestIndex) }

    private func remember(_ identifiers: [String], timerID id: UUID) {
        guard let occurrence = occurrenceIDs[id] else { return }
        let stableID = TimerNotificationRequest.identifier(id, generation: occurrence)
        let extra = identifiers.filter { TimerNotificationRequest.timerID($0) == id && $0 != stableID }
        guard !extra.isEmpty else { return }
        let timerKey = id.uuidString, occurrenceKey = occurrence.uuidString
        let previous = Set(requestIndex[timerKey]?[occurrenceKey] ?? [])
        let updated = previous.union(extra)
        guard updated != previous else { return }
        requestIndex[timerKey, default: [:]][occurrenceKey] = Array(updated)
        persistIndex()
    }

    private func forget(_ identifiers: Set<String>, timerID id: UUID) {
        guard var occurrences = requestIndex[id.uuidString] else { return }
        for (occurrence, indexed) in occurrences {
            let remaining = indexed.filter { !identifiers.contains($0) }
            if remaining.isEmpty { occurrences.removeValue(forKey: occurrence) }
            else { occurrences[occurrence] = remaining }
        }
        if occurrences.isEmpty { requestIndex.removeValue(forKey: id.uuidString) }
        else { requestIndex[id.uuidString] = occurrences }
        persistIndex()
    }

    func beginRecovery() {
        recoveryPhase = .collecting
        protectedRecoveryRequests.removeAll()
    }

    func preserveDueNotification(_ timer: ClockTimer) {
        occurrenceIDs[timer.id] = timer.notificationOccurrenceID
        dueOccurrences[timer.id] = timer.notificationOccurrenceID
    }

    func endRecovery() {
        recoveryPhase = .awaitingSnapshot
        center.pending { [weak self] requests in
            DispatchQueue.main.async {
                guard let self else { return }
                for request in requests {
                    if let id = TimerNotificationRequest.timerID(request.identifier) { self.known[id, default: []].insert(request.identifier) }
                }
                for id in self.recoveryCancellations { self.removeKnown(id) }
                for id in self.recoverySchedules.keys where !self.recoveryCancellations.contains(id) {
                    self.remember(Array(self.known[id] ?? []), timerID: id)
                }
                self.center.delivered { [weak self] delivered in
                    DispatchQueue.main.async {
                        guard let self else { return }
                        self.finishRecovery(requests: requests, delivered: delivered)
                    }
                }
            }
        }
    }

    private func finishRecovery(requests: [UNNotificationRequest], delivered: [UNNotificationRequest]) {
        let available = Set(requests.map(\.identifier) + delivered.map(\.identifier))
            .union(inFlight.values.flatMap { $0 })
        for (timerKey, occurrences) in requestIndex {
            guard let id = UUID(uuidString: timerKey) else { continue }
            let missing = Set(occurrences.values.flatMap { $0 }).subtracting(available)
            if !missing.isEmpty { forget(missing, timerID: id) }
        }
        recoveryPhase = .idle
        let schedules = recoverySchedules
        let canceled = recoveryCancellations
        recoverySchedules.removeAll()
        recoveryCancellations.removeAll()
        for id in canceled {
            removeKnown(id)
            center.removeDelivered(delivered.map(\.identifier).filter { TimerNotificationRequest.timerID($0) == id })
        }
        var deliveredIDs: [UUID: Set<String>] = [:]
        for request in delivered {
            guard let id = TimerNotificationRequest.timerID(request.identifier), !canceled.contains(id),
                  let occurrence = schedules[id]?.occurrence ?? dueOccurrences[id],
                  TimerNotificationRequest.matchesOccurrence(request, timerID: id, occurrence: occurrence) else { continue }
            deliveredIDs[id, default: []].insert(request.identifier)
        }
        for (id, identifiers) in deliveredIDs { remember(Array(identifiers), timerID: id) }
        for id in Array(known.keys) where schedules[id] == nil {
            let retained = dueOccurrences[id].flatMap { occurrence -> String? in
                guard deliveredIDs[id] == nil else { return nil }
                return requests.first {
                    TimerNotificationRequest.matchesOccurrence($0, timerID: id, occurrence: occurrence)
                }?.identifier
            }
            retainPending(retained, for: id, delivered: deliveredIDs[id] ?? [])
        }
        for (id, schedule) in schedules {
            if canceled.contains(id) {
                submit(schedule)
                continue
            }
            let candidates = requests.filter { known[id]?.contains($0.identifier) == true }
            if !candidates.isEmpty, let delivered = deliveredIDs[id] {
                retainPending(nil, for: id, delivered: delivered)
            } else if let match = candidates.first(where: {
                TimerNotificationRequest.canReusePending($0, timer: schedule.timer, deadline: schedule.deadline, occurrence: schedule.occurrence)
            }) {
                retainPending(match.identifier, for: id)
            } else {
                if let fallback = candidates.first(where: {
                    TimerNotificationRequest.matchesOccurrence($0, timerID: id, occurrence: schedule.occurrence)
                }) {
                    retainPending(fallback.identifier, for: id)
                    protectedRecoveryRequests[id] = [fallback.identifier]
                }
                submit(schedule)
                continue
            }
            pendingUserSubmissions.remove(id)
            schedule.completion(nil)
        }
        finishTerminationIfReady()
    }

    private func retainPending(_ identifier: String?, for id: UUID, delivered: Set<String> = []) {
        let retained: Set<String> = identifier.map { [$0] } ?? []
        let stale = (known[id] ?? []).subtracting(retained)
        if !stale.isEmpty {
            center.removePending(Array(stale))
            forget(stale.subtracting(delivered), timerID: id)
        }
        known[id] = retained.isEmpty ? nil : retained
    }

    func schedule(_ timer: ClockTimer, completion: @escaping (String?) -> Void) {
        guard let deadline = timer.deadline, let occurrence = timer.notificationOccurrenceID else { return }
        track(timer)
        let schedule = Schedule(timer: timer, deadline: deadline, occurrence: occurrence,
                                completion: completion, remaining: deadline.timeIntervalSince(now()),
                                scheduledAt: continuousTime(), isRecovery: recoveryPhase == .collecting && !recoveryCancellations.contains(timer.id))
        if !schedule.isRecovery { pendingUserSubmissions.insert(timer.id) }
        if recoveryPhase != .idle { recoverySchedules[timer.id] = schedule; return }
        submit(schedule)
    }

    private func submit(_ schedule: Schedule) {
        let timer = schedule.timer
        let generation = UUID()
        let busy = inFlight[timer.id] ?? []
        let stableID = TimerNotificationRequest.identifier(timer.id, generation: schedule.occurrence)
        let requestID = (known[timer.id] ?? []).first(where: { !busy.contains($0) })
            ?? (busy.contains(stableID) ? TimerNotificationRequest.identifier(timer.id, generation: generation) : stableID)
        generations[timer.id] = generation
        center.authorize { [weak self] granted, error in
            DispatchQueue.main.async {
                guard let self, self.generations[timer.id] == generation else { return }
                guard granted, error == nil else {
                    self.complete(schedule, generation: generation, message: "通知未开启，请在系统设置的「通知」中允许 Alphaclock。")
                    return
                }
                if schedule.isRecovery {
                    self.center.delivered { [weak self] delivered in
                        DispatchQueue.main.async {
                            guard let self, self.generations[timer.id] == generation else { return }
                            if delivered.contains(where: {
                                TimerNotificationRequest.matchesOccurrence($0, timerID: timer.id, occurrence: schedule.occurrence)
                            }) {
                                self.center.removePending(Array(self.known[timer.id] ?? []))
                                self.known[timer.id] = []
                                self.complete(schedule, generation: generation, message: nil)
                            } else {
                                self.add(schedule, requestID: requestID, generation: generation)
                            }
                        }
                    }
                } else {
                    self.add(schedule, requestID: requestID, generation: generation)
                }
            }
        }
    }

    private func add(_ schedule: Schedule, requestID: String, generation: UUID) {
        let timer = schedule.timer
        let deadline = schedule.deadline
        let delay = timer.inputKind == .targetTime ? deadline.timeIntervalSince(now()) :
            schedule.remaining - max(0, continuousTime() - schedule.scheduledAt)
        if delay <= 0, schedule.isRecovery, !(protectedRecoveryRequests[timer.id] ?? []).isEmpty {
            complete(schedule, generation: generation, message: nil)
            return
        }
        let content = UNMutableNotificationContent()
        content.title = "时间到了"
        content.body = TimerNotificationRequest.body(for: timer, deadline: deadline)
        content.sound = .default
        content.userInfo = TimerNotificationRequest.userInfo(for: timer, deadline: deadline, occurrence: schedule.occurrence)
        let trigger: UNNotificationTrigger?
        if delay <= 0 {
            trigger = nil
        } else if timer.inputKind == .targetTime {
            let fire = Date(timeIntervalSince1970: ceil(deadline.timeIntervalSince1970))
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(secondsFromGMT: 0)!
            var components = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: fire)
            components.calendar = calendar
            components.timeZone = calendar.timeZone
            trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
        } else {
            trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, delay), repeats: false)
        }
        let request = UNNotificationRequest(identifier: requestID, content: content, trigger: trigger)
        remember([requestID], timerID: timer.id)
        inFlight[timer.id, default: []].insert(requestID)
        center.add(request) { [weak self] error in
            DispatchQueue.main.async {
                guard let self else { return }
                self.inFlight[timer.id]?.remove(requestID)
                self.canceledInFlight.remove(requestID)
                guard self.generations[timer.id] == generation else {
                    if self.known[timer.id]?.contains(requestID) != true {
                        self.center.removePending([requestID])
                        self.center.removeDelivered([requestID])
                    }
                    self.finishTerminationIfReady()
                    return
                }
                if let error { self.complete(schedule, generation: generation, message: "通知安排失败：\(error.localizedDescription)"); return }
                let old = self.known[timer.id] ?? []
                self.known[timer.id] = [requestID]
                let obsolete = old.subtracting([requestID])
                self.center.removePending(Array(obsolete))
                self.forget(obsolete, timerID: timer.id)
                if schedule.isRecovery {
                    self.center.delivered { [weak self] delivered in
                        DispatchQueue.main.async {
                            guard let self, self.generations[timer.id] == generation else { return }
                            if delivered.contains(where: {
                                TimerNotificationRequest.matchesOccurrence($0, timerID: timer.id, occurrence: schedule.occurrence)
                            }) {
                                self.center.removePending([requestID])
                            }
                        }
                    }
                }
                self.complete(schedule, generation: generation, message: nil)
            }
        }
    }

    private func complete(_ schedule: Schedule, generation: UUID, message: String?) {
        guard generations[schedule.timer.id] == generation else { return }
        pendingUserSubmissions.remove(schedule.timer.id)
        schedule.completion(message)
        finishTerminationIfReady()
    }

    func cancel(_ id: UUID) {
        pendingUserSubmissions.remove(id)
        canceledInFlight.formUnion(inFlight[id] ?? [])
        if let occurrence = occurrenceIDs.removeValue(forKey: id) {
            let stableID = TimerNotificationRequest.identifier(id, generation: occurrence)
            let indexed = Set(requestIndex[id.uuidString]?[occurrence.uuidString] ?? [])
            let identifiers = indexed.union([stableID])
            center.removePending(Array(identifiers))
            center.removeDelivered(Array(identifiers))
            forget(indexed, timerID: id)
        }
        generations[id] = nil
        protectedRecoveryRequests[id] = nil
        dueOccurrences[id] = nil
        if recoveryPhase != .idle {
            recoveryCancellations.insert(id)
            recoverySchedules[id] = nil
        }
        removeKnown(id)
        finishTerminationIfReady()
    }

    private var hasPendingUserChanges: Bool {
        !pendingUserSubmissions.isEmpty || !recoveryCancellations.isEmpty || !canceledInFlight.isEmpty
    }

    func prepareForTermination(_ completion: @escaping () -> Void) -> Bool {
        guard hasPendingUserChanges else { return false }
        terminationWaiters.append(completion)
        if terminationDeadline == nil {
            let deadline = DispatchWorkItem { [weak self] in self?.finishTermination() }
            terminationDeadline = deadline
            DispatchQueue.main.asyncAfter(deadline: .now() + terminationTimeout, execute: deadline)
        }
        return true
    }

    private func finishTerminationIfReady() {
        if !hasPendingUserChanges { finishTermination() }
    }

    private func finishTermination() {
        terminationDeadline?.cancel()
        terminationDeadline = nil
        let waiters = terminationWaiters
        terminationWaiters.removeAll()
        waiters.forEach { $0() }
    }

    private func removeKnown(_ id: UUID) {
        let identifiers = (known.removeValue(forKey: id) ?? []).union(inFlight[id] ?? [])
        center.removePending(Array(identifiers))
        center.removeDelivered(Array(identifiers))
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound, .list])
    }
}

final class TimerCoordinator {
    private(set) var timers: [ClockTimer]
    private(set) var errors: [UUID: String] = [:]
    private var notificationErrors: [UUID: String] = [:]
    private var notificationGenerations: [UUID: UUID] = [:]
    var notificationMessage: String? { timers.compactMap { notificationErrors[$0.id] }.first }
    var onChange: (() -> Void)?
    var onReadoutChange: ((Date, TimerInstant?) -> Void)?
    private let store: ClockTimerStore
    private let notifications: TimerNotificationScheduling
    private var ticker: Timer?
    private let nowProvider: () -> Date
    private let instantProvider: () -> TimerInstant
    private var tickSample: (now: Date, instant: TimerInstant?)?

    init(store: ClockTimerStore = ClockTimerStore(), notifications: TimerNotificationScheduling,
         now: @escaping () -> Date = Date.init, instant: @escaping () -> TimerInstant = TimerInstant.current) {
        self.store = store
        self.notifications = notifications
        self.nowProvider = now
        self.instantProvider = instant
        timers = store.load()
        notifications.configure(store: store, timers: timers)
    }

    func restore() { restore(at: nowProvider(), instant: instantProvider()) }
    func restore(at now: Date) { restore(at: now, instant: nil) }

    private func restore(at now: Date, instant: TimerInstant?) {
        notifications.beginRecovery()
        for index in timers.indices {
            if instant != nil { timers[index].reanchor(at: now, instant: instant) }
            if timers[index].isOvertime || (timers[index].deadline.map { $0 <= now } ?? false) {
                notifications.preserveDueNotification(timers[index])
            }
            timers[index].finishIfNeeded(at: now, instant: instant)
            if timers[index].state == .running { schedule(timers[index]) }
        }
        notifications.endRecovery()
        changed()
    }

    @discardableResult func add() -> UUID? {
        guard timers.count < 3 else { return nil }
        let timer = ClockTimer()
        timers.append(timer)
        changed()
        return timer.id
    }

    func remove(_ id: UUID) {
        notifications.cancel(id)
        notificationGenerations[id] = nil
        timers.removeAll { $0.id == id }
        errors[id] = nil
        notificationErrors[id] = nil
        changed()
    }

    func editInput(_ id: UUID, text: String) {
        guard let index = editableIndex(id) else { return }
        timers[index].input = text
        errors[id] = nil
        changed()
    }

    func toggleMode(_ id: UUID) {
        guard let index = editableIndex(id) else { return }
        notifications.cancel(id)
        notificationGenerations[id] = nil
        notificationErrors[id] = nil
        timers[index].toggleMode()
        errors[id] = nil
        changed()
    }

    func setInputKind(_ id: UUID, kind: ClockTimerInput, at now: Date = Date(), calendar: Calendar = .current) {
        guard let index = editableIndex(id) else { return }
        guard timers[index].inputKind != kind else { return }
        let mode = timers[index].mode
        notifications.cancel(id)
        notificationGenerations[id] = nil
        notificationErrors[id] = nil
        timers[index].reset()
        timers[index].inputKind = kind
        if kind == .targetTime {
            timers[index].mode = .countdown
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.calendar = calendar
            formatter.timeZone = calendar.timeZone
            formatter.dateFormat = "HH:mm"
            timers[index].input = formatter.string(from: now.addingTimeInterval(60))
        } else {
            timers[index].mode = mode
            timers[index].input = mode == .elapsed ? "0" : "5"
        }
        errors[id] = nil
        changed()
    }

    func primaryAction(_ id: UUID) { primaryAction(id, at: nowProvider(), instant: instantProvider()) }
    func primaryAction(_ id: UUID, at now: Date) { primaryAction(id, at: now, instant: nil) }

    private func primaryAction(_ id: UUID, at now: Date, instant: TimerInstant?) {
        guard let index = timers.firstIndex(where: { $0.id == id }) else { return }
        errors[id] = nil
        switch timers[index].state {
        case .running:
            timers[index].pause(at: now, instant: instant)
            if !timers[index].isOvertime {
                notifications.cancel(id)
                notificationGenerations[id] = nil
                notificationErrors[id] = nil
            }
        case .paused:
            timers[index].resume(at: now, instant: instant)
            schedule(timers[index])
        case .idle:
            do {
                try timers[index].start(at: now, instant: instant)
                schedule(timers[index])
            } catch { errors[id] = error.localizedDescription }
        }
        changed()
    }

    func reset(_ id: UUID) {
        guard let index = editableIndex(id) else { return }
        notifications.cancel(id)
        notificationGenerations[id] = nil
        timers[index].reset()
        errors[id] = nil
        notificationErrors[id] = nil
        changed()
    }

    func prepareForTermination(_ completion: @escaping () -> Void) -> Bool {
        notifications.prepareForTermination(completion)
    }

    func tick() { tick(at: nowProvider(), instant: instantProvider()) }
    func tick(at now: Date) { tick(at: now, instant: nil) }

    func readoutTime() -> (now: Date, instant: TimerInstant?) {
        tickSample ?? (nowProvider(), instantProvider())
    }

    private func tick(at now: Date, instant: TimerInstant?) {
        var reanchored = false
        var finished = false
        for index in timers.indices {
            if let instant, timers[index].state == .running, timers[index].inputKind == .duration,
               abs(timers[index].elapsed(at: now, instant: instant) - timers[index].elapsed(at: now)) > 1 {
                timers[index].reanchor(at: now, instant: instant)
                reanchored = true
            }
            if timers[index].finishIfNeeded(at: now, instant: instant) { finished = true }
        }
        if finished {
            let previousSample = tickSample
            tickSample = (now, instant)
            defer { tickSample = previousSample }
            changed()
        } else {
            if reanchored { store.save(timers) }
            onReadoutChange?(now, instant)
        }
    }

    private func editableIndex(_ id: UUID) -> Int? {
        guard let index = timers.firstIndex(where: { $0.id == id }), timers[index].state != .running else { return nil }
        return index
    }

    private func schedule(_ timer: ClockTimer) {
        guard timer.deadline != nil else { return }
        let generation = UUID()
        notificationGenerations[timer.id] = generation
        notificationErrors[timer.id] = nil
        notifications.schedule(timer) { [weak self] message in
            guard let self, self.notificationGenerations[timer.id] == generation,
                  self.timers.contains(where: { $0.id == timer.id }) else { return }
            self.notificationErrors[timer.id] = message
            self.onChange?()
        }
    }

    private func changed() {
        store.save(timers)
        if timers.contains(where: { $0.state == .running }) {
            if ticker == nil {
                let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in self?.tick() }
                timer.tolerance = 0.04
                RunLoop.main.add(timer, forMode: .common)
                ticker = timer
            }
        } else {
            ticker?.invalidate()
            ticker = nil
        }
        onChange?()
    }

    deinit { ticker?.invalidate() }
}
