import XCTest
import ClockCore
@testable import Alphaclock

private final class RecoveryNotifications: TimerNotificationScheduling {
    var scheduled: [UUID] = []
    var scheduledTimers: [ClockTimer] = []
    var canceled: [UUID] = []
    func schedule(_ timer: ClockTimer, completion: @escaping (String?) -> Void) {
        scheduled.append(timer.id)
        scheduledTimers.append(timer)
        completion(nil)
    }
    func cancel(_ id: UUID) { canceled.append(id) }
}

final class TimerRecoveryTests: XCTestCase {
    private let key = "FloatingClock.timers.v1"
    private let recoveryKey = "FloatingClock.timers.v1.recovered"
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func isolatedDefaults() throws -> UserDefaults {
        let suite = "FloatingClock.recovery.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }

    func testUnreadableSnapshotFallsBackToHealthyArchiveAndBacksUpOnlyOnce() throws {
        let defaults = try isolatedDefaults()
        var timer = ClockTimer()
        try timer.start(at: now)
        let original = try JSONEncoder().encode([timer])
        defaults.set(original, forKey: key)
        let truncated = Data("[{".utf8)
        defaults.set(truncated, forKey: recoveryKey)

        let scheduler = RecoveryNotifications()
        let coordinator = TimerCoordinator(store: ClockTimerStore(defaults: defaults), notifications: scheduler)
        coordinator.restore(at: now.addingTimeInterval(15))
        XCTAssertEqual(coordinator.timers, [timer])
        XCTAssertEqual(scheduler.scheduledTimers, [timer])
        XCTAssertEqual(ClockTimerStore(defaults: defaults).load(), [timer])
        coordinator.remove(timer.id)
        XCTAssertEqual(ClockTimerStore(defaults: defaults).load(), [])
        XCTAssertEqual(defaults.data(forKey: key), original)
        let backups = defaults.dictionaryRepresentation().filter { $0.key.hasPrefix(recoveryKey + ".backup.") }
        XCTAssertEqual(backups.count, 1)
        XCTAssertEqual(backups.values.first as? Data, truncated)
    }

    func testSecondSnapshotFailureKeepsRecentChangesAndDeletions() throws {
        let defaults = try isolatedDefaults()
        let deleted = ClockTimer()
        let retained = ClockTimer()
        let original = try JSONEncoder().encode([deleted, retained])
        defaults.set(original, forKey: key)
        defaults.set("invalid", forKey: recoveryKey)
        let coordinator = TimerCoordinator(store: ClockTimerStore(defaults: defaults), notifications: RecoveryNotifications())
        coordinator.restore(at: now)
        coordinator.remove(deleted.id)
        coordinator.editInput(retained.id, text: "45")
        defaults.set(Data("[".utf8), forKey: recoveryKey)

        let restarted = TimerCoordinator(store: ClockTimerStore(defaults: defaults), notifications: RecoveryNotifications())
        restarted.restore(at: now)
        XCTAssertEqual(restarted.timers.map(\.id), [retained.id])
        XCTAssertEqual(restarted.timers.first?.input, "45")
        restarted.remove(retained.id)
        defaults.removeObject(forKey: recoveryKey)
        XCTAssertTrue(ClockTimerStore(defaults: defaults).load().isEmpty)
        XCTAssertEqual(defaults.data(forKey: key), original)
    }

    func testSnapshotWithOnlyInvalidRecordsRecoversHealthyOriginal() throws {
        let defaults = try isolatedDefaults()
        let timer = ClockTimer()
        defaults.set(try JSONEncoder().encode([timer]), forKey: key)
        defaults.set(Data("[null, {}]".utf8), forKey: recoveryKey)
        XCTAssertEqual(ClockTimerStore(defaults: defaults).load(), [timer])
    }

    func testEmptyOrPartiallyValidSnapshotDoesNotRestoreDeletedTimers() throws {
        let defaults = try isolatedDefaults()
        var deleted = ClockTimer()
        try deleted.start(at: now)
        let retained = ClockTimer()
        defaults.set(try JSONEncoder().encode([deleted, retained]), forKey: key)
        let record = try JSONSerialization.jsonObject(with: JSONEncoder().encode(retained))
        let partial = try JSONSerialization.data(withJSONObject: [record, NSNull()])
        for (snapshot, expected) in [(partial, [retained]), (Data("[]".utf8), [])] {
            defaults.set(snapshot, forKey: recoveryKey)
            let scheduler = RecoveryNotifications()
            let coordinator = TimerCoordinator(store: ClockTimerStore(defaults: defaults), notifications: scheduler)
            coordinator.restore(at: now)
            XCTAssertEqual(coordinator.timers, expected)
            XCTAssertTrue(scheduler.scheduled.isEmpty)
            XCTAssertEqual(ClockTimerStore(defaults: defaults).load(), expected)
        }
    }

    func testUnreadableSnapshotDoesNotReviveTimersFromDamagedOriginal() throws {
        let defaults = try isolatedDefaults()
        let timer = ClockTimer()
        let original = try JSONEncoder().encode([timer, timer])
        defaults.set(original, forKey: key)
        defaults.set("unreadable", forKey: recoveryKey)
        XCTAssertTrue(ClockTimerStore(defaults: defaults).load().isEmpty)
        XCTAssertEqual(defaults.data(forKey: key), original)
    }

    func testElapsedTargetIsRejectedWithoutLosingOtherRecords() throws {
        let defaults = try isolatedDefaults()
        var invalid = ClockTimer()
        invalid.toggleMode()
        try invalid.start(at: now)
        invalid.inputKind = .targetTime
        XCTAssertFalse(invalid.isValid)
        let valid = ClockTimer()
        let original = try JSONEncoder().encode([invalid, valid])
        defaults.set(original, forKey: key)
        let coordinator = TimerCoordinator(store: ClockTimerStore(defaults: defaults), notifications: RecoveryNotifications())
        coordinator.restore(at: now)
        XCTAssertEqual(coordinator.timers, [valid])
        XCTAssertEqual(ClockTimerStore(defaults: defaults).load(), [valid])
        XCTAssertEqual(defaults.data(forKey: key), original)
    }

    func testMixedTimersSurviveRepeatedRestartsWithoutShutdownOrTicks() throws {
        let defaults = try isolatedDefaults()
        var running = ClockTimer()
        try running.start(at: now)
        var paused = ClockTimer()
        try paused.start(at: now)
        paused.pause(at: now.addingTimeInterval(7))
        var expired = ClockTimer()
        expired.input = "10秒"
        try expired.start(at: now)
        ClockTimerStore(defaults: defaults).save([running, paused, expired])

        for offset: TimeInterval in [10, 11, 65, 299] {
            let date = now.addingTimeInterval(offset)
            let scheduler = RecoveryNotifications()
            let coordinator = TimerCoordinator(store: ClockTimerStore(defaults: defaults), notifications: scheduler)
            coordinator.restore(at: date)
            XCTAssertEqual(coordinator.timers.map(\.id), [running.id, paused.id, expired.id])
            XCTAssertEqual(coordinator.timers.map(\.state), [.running, .paused, .running])
            XCTAssertEqual(coordinator.timers.map(\.isOvertime), [false, false, true])
            XCTAssertEqual(coordinator.timers.map { $0.seconds(at: date) }, [300 - offset, 293, offset - 10])
            XCTAssertEqual(scheduler.scheduledTimers, [running])
            XCTAssertEqual(ClockTimerStore(defaults: defaults).load(), coordinator.timers)
        }
    }

    func testRapidPauseResumeAndDeletionIgnoreStaleActions() throws {
        let defaults = try isolatedDefaults()
        let scheduler = RecoveryNotifications()
        let coordinator = TimerCoordinator(store: ClockTimerStore(defaults: defaults), notifications: scheduler)
        let id = try XCTUnwrap(coordinator.add())
        coordinator.primaryAction(id, at: now)
        for _ in 0..<10 {
            coordinator.primaryAction(id, at: now)
            XCTAssertEqual(coordinator.timers.first?.state, .paused)
            coordinator.primaryAction(id, at: now)
            XCTAssertEqual(coordinator.timers.first?.deadline, now.addingTimeInterval(300))
        }
        coordinator.remove(id)
        coordinator.primaryAction(id, at: now)
        coordinator.tick(at: now.addingTimeInterval(301))
        XCTAssertEqual(scheduler.canceled, Array(repeating: id, count: 11))
        XCTAssertEqual(scheduler.scheduled, Array(repeating: id, count: 11))
        XCTAssertEqual(Set(scheduler.scheduledTimers.compactMap(\.notificationOccurrenceID)).count, 11)
        XCTAssertTrue(coordinator.timers.isEmpty)
        XCTAssertTrue(ClockTimerStore(defaults: defaults).load().isEmpty)
    }

    func testLiveClockJumpAndRelaunchScheduleCorrectRemainingTime() throws {
        let suite = "FloatingClock.recovery.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var wall = now
        var uptime: TimeInterval = 100
        let scheduler = RecoveryNotifications()
        var coordinator: TimerCoordinator? = TimerCoordinator(store: ClockTimerStore(defaults: defaults), notifications: scheduler,
            now: { wall }, instant: { TimerInstant(uptime: uptime, bootID: "A") })
        let id = try XCTUnwrap(coordinator!.add())
        coordinator!.editInput(id, text: "60秒")
        coordinator!.primaryAction(id)
        wall = now.addingTimeInterval(3600)
        uptime = 110
        coordinator!.tick()
        XCTAssertFalse(coordinator!.timers[0].isOvertime)
        XCTAssertEqual(coordinator!.timers[0].seconds(at: wall, instant: TimerInstant(uptime: uptime, bootID: "A")), 50)
        coordinator = nil
        wall = now.addingTimeInterval(-3600)
        uptime = 120
        let nextScheduler = RecoveryNotifications()
        let restarted = TimerCoordinator(store: ClockTimerStore(defaults: defaults), notifications: nextScheduler,
            now: { wall }, instant: { TimerInstant(uptime: uptime, bootID: "A") })
        restarted.restore()
        XCTAssertEqual(restarted.timers[0].seconds(at: wall, instant: TimerInstant(uptime: uptime, bootID: "A")), 40)
        XCTAssertEqual(nextScheduler.scheduledTimers.first?.deadline, wall.addingTimeInterval(40))
        uptime = 165
        restarted.tick()
        XCTAssertTrue(restarted.timers[0].isOvertime)
        XCTAssertEqual(restarted.timers[0].seconds(at: wall, instant: TimerInstant(uptime: uptime, bootID: "A")), 5)
    }

    func testMissingInstantAndNewBootRecoveryUseWallAnchor() throws {
        let suite = "FloatingClock.recovery.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var wallAnchored = ClockTimer()
        wallAnchored.input = "60.0秒"
        try wallAnchored.start(at: now)
        var oldBoot = ClockTimer()
        oldBoot.input = "60秒"
        try oldBoot.start(at: now, instant: TimerInstant(uptime: 100, bootID: "A"))
        ClockTimerStore(defaults: defaults).save([wallAnchored, oldBoot])
        let scheduler = RecoveryNotifications()
        let wall = now.addingTimeInterval(20)
        let coordinator = TimerCoordinator(store: ClockTimerStore(defaults: defaults), notifications: scheduler,
            now: { wall }, instant: { TimerInstant(uptime: 200, bootID: "B") })
        coordinator.restore()
        XCTAssertEqual(scheduler.scheduledTimers.map(\.deadline), [wall.addingTimeInterval(40), wall.addingTimeInterval(40)])
        XCTAssertEqual(coordinator.timers.map { $0.seconds(at: wall, instant: TimerInstant(uptime: 205, bootID: "B")) }, [35, 35])
    }

    func testTargetRollbackPausePersistsAndResumesWithFullRemainingDeadline() throws {
        let suite = "FloatingClock.targetRollback.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let formatter = ISO8601DateFormatter()
        let start = try XCTUnwrap(formatter.date(from: "2030-01-01T12:00:00Z"))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        var timer = ClockTimer()
        timer.inputKind = .targetTime
        timer.input = "12:06"
        try timer.start(at: start, calendar: calendar)
        ClockTimerStore(defaults: defaults).save([timer])
        let scheduler = RecoveryNotifications()
        var coordinator: TimerCoordinator? = TimerCoordinator(store: ClockTimerStore(defaults: defaults), notifications: scheduler)
        coordinator!.restore(at: start.addingTimeInterval(-60))
        XCTAssertEqual(coordinator!.timers[0].seconds(at: start.addingTimeInterval(-60)), 420)
        coordinator!.primaryAction(timer.id, at: start.addingTimeInterval(-60))
        coordinator = nil
        let restarted = TimerCoordinator(store: ClockTimerStore(defaults: defaults), notifications: scheduler)
        restarted.restore(at: start.addingTimeInterval(20))
        XCTAssertEqual(restarted.timers[0].seconds(at: start.addingTimeInterval(20)), 420)
        restarted.primaryAction(timer.id, at: start.addingTimeInterval(20))
        XCTAssertEqual(scheduler.scheduledTimers.last?.deadline, start.addingTimeInterval(440))
        XCTAssertEqual(scheduler.scheduledTimers.last?.input, "12:06")
        XCTAssertEqual(scheduler.scheduledTimers.last?.inputKind, .targetTime)
    }

    func testCoordinatorRecoversValidRecordsAndPersistsChangesAcrossRestarts() throws {
        let suite = "FloatingClock.recovery.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var running = ClockTimer()
        running.input = "90"
        try running.start(at: now)
        var paused = ClockTimer()
        paused.input = "20"
        try paused.start(at: now)
        paused.pause(at: now.addingTimeInterval(10))
        let third = ClockTimer()
        let fourth = ClockTimer()
        let originalRecords = try JSONSerialization.jsonObject(with: JSONEncoder().encode([running, paused, third, fourth])) as! [[String: Any]]
        var invalidEnum = originalRecords[0]
        invalidEnum["state"] = "unknown"
        var completed = originalRecords[2]
        completed["state"] = "completed"
        var missingRunningOccurrence = originalRecords[0]
        missingRunningOccurrence.removeValue(forKey: "notificationOccurrenceID")
        var missingPausedOccurrence = originalRecords[1]
        missingPausedOccurrence.removeValue(forKey: "notificationOccurrenceID")
        var invalidState = originalRecords[1]
        invalidState["duration"] = -1
        let archive = try JSONSerialization.data(withJSONObject: [invalidEnum, missingRunningOccurrence, originalRecords[0],
                                                                   invalidState, missingPausedOccurrence, originalRecords[1],
                                                                   originalRecords[0], completed, originalRecords[2], originalRecords[3]])
        defaults.set(archive, forKey: key)
        let scheduler = RecoveryNotifications()
        var coordinator: TimerCoordinator? = TimerCoordinator(store: ClockTimerStore(defaults: defaults), notifications: scheduler)
        coordinator!.restore(at: now.addingTimeInterval(20))
        XCTAssertEqual(coordinator!.timers.map(\.id), [running.id, paused.id, third.id])
        XCTAssertEqual(scheduler.scheduled, [running.id])
        let recoveredRunning = try XCTUnwrap(coordinator!.timers.first)
        XCTAssertEqual(recoveredRunning.deadline, running.deadline)
        XCTAssertEqual(recoveredRunning.notificationOccurrenceID, running.notificationOccurrenceID)
        XCTAssertEqual(coordinator!.timers[1], paused)
        XCTAssertEqual(coordinator!.timers[2], third)
        XCTAssertEqual(recoveredRunning.seconds(at: now.addingTimeInterval(20)), 5380)
        XCTAssertEqual(defaults.data(forKey: key), archive)
        coordinator!.remove(paused.id)
        coordinator!.editInput(third.id, text: "12")
        let added = try XCTUnwrap(coordinator!.add())
        coordinator!.editInput(added, text: "7")
        XCTAssertEqual(defaults.data(forKey: key), archive)
        coordinator = nil

        let nextScheduler = RecoveryNotifications()
        var restarted: TimerCoordinator? = TimerCoordinator(store: ClockTimerStore(defaults: UserDefaults(suiteName: suite)!), notifications: nextScheduler)
        restarted!.restore(at: now.addingTimeInterval(30))
        XCTAssertEqual(restarted!.timers.map(\.id), [running.id, third.id, added])
        XCTAssertEqual(restarted!.timers.map(\.input), ["90", "12", "7"])
        let restartedRunning = try XCTUnwrap(restarted!.timers.first)
        XCTAssertEqual(restartedRunning.deadline, running.deadline)
        XCTAssertEqual(restartedRunning.seconds(at: now.addingTimeInterval(30)), 5370)
        XCTAssertEqual(nextScheduler.scheduled, [running.id])
        restarted!.remove(running.id)
        restarted = nil
        let final = TimerCoordinator(store: ClockTimerStore(defaults: UserDefaults(suiteName: suite)!), notifications: RecoveryNotifications())
        final.restore(at: now.addingTimeInterval(40))
        XCTAssertEqual(final.timers.map(\.id), [third.id, added])
        XCTAssertEqual(defaults.data(forKey: key), archive)
    }

    func testRecordedCountdownUsesStoredTimingUntilAnUnsupportedInputIsEdited() throws {
        let suite = "FloatingClock.recovery.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var timer = ClockTimer()
        try timer.start(at: now)
        timer.input = "5:00"
        let store = ClockTimerStore(defaults: defaults)
        store.save([timer])
        let scheduler = RecoveryNotifications()
        let coordinator = TimerCoordinator(store: store, notifications: scheduler)
        coordinator.restore(at: now.addingTimeInterval(20))
        XCTAssertEqual(coordinator.timers.first, timer)
        XCTAssertEqual(scheduler.scheduledTimers.first?.deadline, now.addingTimeInterval(300))
        coordinator.primaryAction(timer.id, at: now.addingTimeInterval(25))
        coordinator.reset(timer.id)
        coordinator.primaryAction(timer.id, at: now.addingTimeInterval(30))
        XCTAssertEqual(coordinator.timers.first?.state, .idle)
        XCTAssertEqual(coordinator.timers.first?.input, "5:00")
        XCTAssertEqual(scheduler.scheduled, [timer.id])
        XCTAssertNotNil(coordinator.errors[timer.id])
    }

    func testMalformedArchiveAndSnapshotArePreservedOnSave() throws {
        let suite = "FloatingClock.recovery.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let archive = Data("not json".utf8)
        defaults.set(archive, forKey: key)
        let coordinator = TimerCoordinator(store: ClockTimerStore(defaults: defaults), notifications: RecoveryNotifications())
        coordinator.restore(at: now)
        XCTAssertEqual(defaults.data(forKey: key), archive)
        let damagedSnapshot = Data("[bad snapshot".utf8)
        defaults.set(damagedSnapshot, forKey: recoveryKey)
        let restarted = TimerCoordinator(store: ClockTimerStore(defaults: defaults), notifications: RecoveryNotifications())
        restarted.restore(at: now)
        XCTAssertEqual(defaults.data(forKey: key), archive)
        XCTAssertTrue(defaults.dictionaryRepresentation().contains { $0.key.hasPrefix(recoveryKey + ".backup.") && ($0.value as? Data) == damagedSnapshot })
    }

    func testHealthyArchiveContinuesUsingOriginalKey() throws {
        let suite = "FloatingClock.recovery.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let original = ClockTimer()
        defaults.set(try JSONEncoder().encode([original]), forKey: key)
        let coordinator = TimerCoordinator(store: ClockTimerStore(defaults: defaults), notifications: RecoveryNotifications())
        coordinator.restore(at: now)
        coordinator.editInput(original.id, text: "11")
        let saved = try JSONDecoder().decode([ClockTimer].self, from: XCTUnwrap(defaults.data(forKey: key)))
        XCTAssertEqual(saved.first?.input, "11")
        XCTAssertNil(defaults.data(forKey: recoveryKey))
    }

    func testDuplicateAndExcessRecordsPreserveOriginalArchive() throws {
        let first = ClockTimer()
        let second = ClockTimer()
        let third = ClockTimer()
        let fourth = ClockTimer()
        for records in [[first, first, second], [first, second, third, fourth]] {
            let suite = "FloatingClock.recovery.\(UUID())"
            let defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }
            let original = try JSONEncoder().encode(records)
            defaults.set(original, forKey: key)
            let coordinator = TimerCoordinator(store: ClockTimerStore(defaults: defaults), notifications: RecoveryNotifications())
            coordinator.restore(at: now)
            XCTAssertEqual(coordinator.timers.map(\.id), records.count == 3 ? [first.id, second.id] : [first.id, second.id, third.id])
            XCTAssertEqual(defaults.data(forKey: key), original)
            coordinator.remove(first.id)
            let restarted = TimerCoordinator(store: ClockTimerStore(defaults: UserDefaults(suiteName: suite)!), notifications: RecoveryNotifications())
            restarted.restore(at: now)
            XCTAssertFalse(restarted.timers.contains { $0.id == first.id })
            XCTAssertEqual(defaults.data(forKey: key), original)
        }
    }

    func testNonDataArchiveAndSnapshotArePreserved() throws {
        let suite = "FloatingClock.recovery.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("invalid non-data value", forKey: key)
        let coordinator = TimerCoordinator(store: ClockTimerStore(defaults: defaults), notifications: RecoveryNotifications())
        coordinator.restore(at: now)
        let added = try XCTUnwrap(coordinator.add())
        XCTAssertEqual(defaults.string(forKey: key), "invalid non-data value")
        let restarted = TimerCoordinator(store: ClockTimerStore(defaults: UserDefaults(suiteName: suite)!), notifications: RecoveryNotifications())
        restarted.restore(at: now)
        XCTAssertEqual(restarted.timers.map(\.id), [added])

        defaults.set(["unexpected", "snapshot"], forKey: recoveryKey)
        let damaged = TimerCoordinator(store: ClockTimerStore(defaults: defaults), notifications: RecoveryNotifications())
        damaged.restore(at: now)
        XCTAssertEqual(defaults.string(forKey: key), "invalid non-data value")
        XCTAssertTrue(defaults.dictionaryRepresentation().contains {
            $0.key.hasPrefix(recoveryKey + ".backup.") && ($0.value as? [String]) == ["unexpected", "snapshot"]
        })
    }
}
