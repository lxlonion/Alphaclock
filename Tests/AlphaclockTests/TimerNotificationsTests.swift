import XCTest
import ClockCore
import UserNotifications
@testable import Alphaclock

private final class FakeNotificationCenter: TimerNotificationCenter {
    var requests: [String: UNNotificationRequest] = [:]
    var pendingCallback: (([UNNotificationRequest]) -> Void)?
    var pendingAdds: [String: (UNNotificationRequest, (Error?) -> Void)] = [:]
    var added: UNNotificationRequest?
    var commitsAtAdd = false
    var delayAuthorization = false
    var authorizations: [(Bool, Error?) -> Void] = []
    var removed: [String] = []
    var deliveredIDs: [String] = []
    var deliveredRequests: [String: UNNotificationRequest] = [:]
    var afterDelivered: (() -> Void)?
    var delayDelivered = false
    var deliveredCallback: (([UNNotificationRequest]) -> Void)?
    func pending(_ completion: @escaping ([UNNotificationRequest]) -> Void) { pendingCallback = completion }
    func delivered(_ completion: @escaping ([UNNotificationRequest]) -> Void) {
        if delayDelivered { deliveredCallback = completion; return }
        completion(deliveredIDs.map { id in
            deliveredRequests[id] ?? requests[id] ?? UNNotificationRequest(identifier: id, content: UNMutableNotificationContent(), trigger: nil)
        })
        afterDelivered?()
    }
    func authorize(_ completion: @escaping (Bool, Error?) -> Void) {
        if delayAuthorization { authorizations.append(completion) } else { completion(true, nil) }
    }
    func add(_ request: UNNotificationRequest, completion: @escaping (Error?) -> Void) {
        added = request
        if commitsAtAdd { requests[request.identifier] = request }
        pendingAdds[request.identifier] = (request, completion)
    }
    func removePending(_ identifiers: [String]) { removed += identifiers; identifiers.forEach { requests[$0] = nil } }
    func removeDelivered(_ identifiers: [String]) { deliveredIDs.removeAll { identifiers.contains($0) } }
    func finishPending() { pendingCallback?(Array(requests.values)); pendingCallback = nil }
    func finishAdd(_ error: Error? = nil, id: String? = nil) {
        guard let id = id ?? added?.identifier, let (request, callback) = pendingAdds.removeValue(forKey: id) else {
            return XCTFail("Missing notification submission")
        }
        if error == nil { requests[id] = request }
        callback(error)
    }
}

final class TimerNotificationsTests: XCTestCase {
    private func flush() {
        for _ in 0..<5 {
            let done = expectation(description: "main queue")
            DispatchQueue.main.async { done.fulfill() }
            wait(for: [done], timeout: 2)
        }
    }

    private func running() throws -> ClockTimer {
        var timer = ClockTimer()
        timer.input = "10"
        try timer.start(at: Date())
        return timer
    }

    private func intervalRequest(_ timer: ClockTimer, body: String? = nil) -> UNNotificationRequest {
        let deadline = timer.deadline!
        let content = UNMutableNotificationContent()
        let duration = TimerDisplayFormat.hoursMinutes.string(seconds: timer.duration, countingDown: true)
        content.body = body ?? "\(duration) 的倒计时已结束。"
        content.userInfo = ["FloatingClock.deadline.v1": deadline.timeIntervalSince1970,
                            "FloatingClock.kind.v1": timer.inputKind.rawValue,
                            "FloatingClock.occurrence.v1": timer.notificationOccurrenceID!.uuidString]
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, deadline.timeIntervalSinceNow), repeats: false)
        return UNNotificationRequest(identifier: "FloatingClock.timer.\(timer.id.uuidString).\(UUID().uuidString)", content: content, trigger: trigger)
    }

    private func withoutOccurrence(_ request: UNNotificationRequest) -> UNNotificationRequest {
        let content = request.content.mutableCopy() as! UNMutableNotificationContent
        content.userInfo.removeValue(forKey: "FloatingClock.occurrence.v1")
        return UNNotificationRequest(identifier: request.identifier, content: content, trigger: request.trigger)
    }

    func testCanceledUnindexedRequestIsRemovedBeforeDelayedDeliveredQuery() throws {
        for deleting in [false, true] {
            let suite = "FloatingClock.delivered-delay.\(UUID())"
            let defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }
            let timer = try running()
            let store = ClockTimerStore(defaults: defaults)
            store.save([timer])
            let center = FakeNotificationCenter()
            center.delayDelivered = true
            let old = intervalRequest(timer)
            center.requests[old.identifier] = old
            let scheduler = TimerNotifications(center: center)
            let coordinator = TimerCoordinator(store: store, notifications: scheduler)
            coordinator.restore()
            if deleting { coordinator.remove(timer.id) } else { coordinator.primaryAction(timer.id) }
            center.finishPending()
            flush()
            XCTAssertNotNil(center.deliveredCallback)
            XCTAssertNil(center.requests[old.identifier], "must remove pending before delivered query completes; delete=\(deleting)")
            center.deliveredCallback?([])
            flush()
        }
    }

    func testObservedRandomIdentifierPersistsAcrossRestartAndIsRemovedImmediately() throws {
        let suite = "FloatingClock.index.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let timer = try running()
        let store = ClockTimerStore(defaults: defaults)
        store.save([timer])
        let center = FakeNotificationCenter()
        let old = intervalRequest(timer)
        center.requests[old.identifier] = old
        do {
            let scheduler = TimerNotifications(center: center)
            let coordinator = TimerCoordinator(store: ClockTimerStore(defaults: defaults), notifications: scheduler)
            coordinator.restore()
            center.finishPending()
            flush()
            XCTAssertNotNil(store.loadNotificationRequestIndex()[timer.id.uuidString]?[timer.notificationOccurrenceID!.uuidString])
        }
        do {
            let scheduler = TimerNotifications(center: center)
            let coordinator = TimerCoordinator(store: ClockTimerStore(defaults: defaults), notifications: scheduler)
            coordinator.restore()
            coordinator.primaryAction(timer.id)
            XCTAssertNil(center.requests[old.identifier])
            XCTAssertNil(store.loadNotificationRequestIndex()[timer.id.uuidString])
        }
    }

    func testRequestIndexUsesOnlyTheCoordinatorsDefaultsDomain() throws {
        let firstSuite = "FloatingClock.index-first.\(UUID())"
        let secondSuite = "FloatingClock.index-second.\(UUID())"
        let firstDefaults = UserDefaults(suiteName: firstSuite)!
        let secondDefaults = UserDefaults(suiteName: secondSuite)!
        defer {
            firstDefaults.removePersistentDomain(forName: firstSuite)
            secondDefaults.removePersistentDomain(forName: secondSuite)
        }
        let timer = try running()
        let request = intervalRequest(timer)
        let first = ClockTimerStore(defaults: firstDefaults)
        first.saveNotificationRequestIndex([timer.id.uuidString: [timer.notificationOccurrenceID!.uuidString: [request.identifier]]])
        let center = FakeNotificationCenter()
        center.requests[request.identifier] = request
        let scheduler = TimerNotifications(center: center)
        _ = TimerCoordinator(store: ClockTimerStore(defaults: secondDefaults), notifications: scheduler)
        XCTAssertNotNil(center.requests[request.identifier])
        XCTAssertFalse(first.loadNotificationRequestIndex().isEmpty)
        XCTAssertTrue(ClockTimerStore(defaults: secondDefaults).loadNotificationRequestIndex().isEmpty)
    }

    func testIndexDoesNotRemoveOtherOccurrenceAndIsPruned() throws {
        let suite = "FloatingClock.index-prune.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var timer = try running()
        let old = intervalRequest(timer)
        let store = ClockTimerStore(defaults: defaults)
        store.saveNotificationRequestIndex([timer.id.uuidString: [timer.notificationOccurrenceID!.uuidString: [old.identifier]]])
        timer.pause(at: Date())
        timer.resume(at: Date())
        let current = intervalRequest(timer)
        let center = FakeNotificationCenter()
        center.requests[old.identifier] = old
        center.requests[current.identifier] = current
        store.save([timer])
        let scheduler = TimerNotifications(center: center)
        _ = TimerCoordinator(store: store, notifications: scheduler)
        XCTAssertNil(center.requests[old.identifier])
        XCTAssertNotNil(center.requests[current.identifier])
        XCTAssertTrue(store.loadNotificationRequestIndex().isEmpty)
    }

    func testCoordinatorRestoredCancellationRemovesInstalledOccurrenceBeforeSnapshot() throws {
        for deleting in [false, true] {
            let suite = "FloatingClock.cross-process.\(UUID())"
            let defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }
            let center = FakeNotificationCenter()
            center.commitsAtAdd = true
            var id: UUID!
            var installed: String!
            do {
                let scheduler = TimerNotifications(center: center)
                let coordinator = TimerCoordinator(store: ClockTimerStore(defaults: defaults), notifications: scheduler)
                id = coordinator.add()!
                coordinator.primaryAction(id)
                flush()
                center.finishAdd()
                flush()
                installed = try XCTUnwrap(center.added?.identifier)
                XCTAssertEqual(installed, "FloatingClock.timer.\(id!.uuidString).\(coordinator.timers[0].notificationOccurrenceID!.uuidString)")
            }
            do {
                let scheduler = TimerNotifications(center: center)
                let coordinator = TimerCoordinator(store: ClockTimerStore(defaults: UserDefaults(suiteName: suite)!), notifications: scheduler)
                coordinator.restore()
                if deleting { coordinator.remove(id) } else { coordinator.primaryAction(id) }
                XCTAssertNil(center.requests[installed])
                var replied = false
                XCTAssertTrue(coordinator.prepareForTermination { replied = true })
                XCTAssertFalse(replied)
                center.finishPending()
                flush()
                XCTAssertTrue(replied)
            }
            XCTAssertNil(center.requests[installed])
        }
    }

    func testUnindexedCancellationDefersQuitUntilSnapshotWithoutRemovingOtherTimers() throws {
        let timer = try running()
        let other = try running()
        let old = intervalRequest(timer)
        let unrelated = intervalRequest(other)
        let center = FakeNotificationCenter()
        center.requests[old.identifier] = old
        center.requests[unrelated.identifier] = unrelated
        let scheduler = TimerNotifications(center: center)
        scheduler.beginRecovery()
        scheduler.schedule(timer) { _ in }
        scheduler.schedule(other) { _ in }
        scheduler.endRecovery()
        scheduler.cancel(timer.id)
        var replied = false
        XCTAssertTrue(scheduler.prepareForTermination { replied = true })
        XCTAssertNotNil(center.requests[old.identifier])
        XCTAssertFalse(replied)
        center.finishPending()
        flush()
        XCTAssertNil(center.requests[old.identifier])
        XCTAssertNotNil(center.requests[unrelated.identifier])
        XCTAssertTrue(replied)
    }

    func testThreeSimultaneousTimersCompleteIndependentlyOutOfOrderBeforeQuit() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let center = FakeNotificationCenter()
        center.delayAuthorization = true
        let scheduler = TimerNotifications(center: center, now: { now }, continuousTime: { 0 })
        var ids: [String] = []
        var completions: [Int] = []
        for index in 0..<3 {
            var timer = ClockTimer()
            timer.input = "5"
            try timer.start(at: now)
            let occurrence = try XCTUnwrap(timer.notificationOccurrenceID)
            ids.append("FloatingClock.timer.\(timer.id.uuidString).\(occurrence.uuidString)")
            scheduler.schedule(timer) { message in
                XCTAssertNil(message)
                completions.append(index)
            }
        }
        var replies = 0
        XCTAssertTrue(scheduler.prepareForTermination { replies += 1 })
        XCTAssertEqual(center.authorizations.count, 3)
        for index in [2, 0, 1] {
            let callback = try XCTUnwrap(center.authorizations.dropFirst(index).first)
            callback(true, nil)
            flush()
            XCTAssertEqual(center.added?.identifier, ids[index])
            let trigger = try XCTUnwrap(center.added?.trigger as? UNTimeIntervalNotificationTrigger)
            XCTAssertEqual(trigger.timeInterval, 300)
            XCTAssertEqual(replies, 0)
        }
        XCTAssertEqual(Set(center.pendingAdds.keys), Set(ids))
        for index in [1, 0, 2] {
            XCTAssertEqual(replies, 0)
            center.finishAdd(id: ids[index])
            flush()
        }
        XCTAssertEqual(completions, [1, 0, 2])
        XCTAssertEqual(replies, 1)
        XCTAssertEqual(Set(center.requests.keys), Set(ids))
        XCTAssertFalse(scheduler.prepareForTermination { XCTFail("No work left") })
    }

    func testThreeCountdownsExpireTogetherOnceAndPersistIndependentOccurrences() throws {
        let suite = "FloatingClock.shared-deadline.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var elapsed: TimeInterval = 0
        let now = { start.addingTimeInterval(elapsed) }
        let center = FakeNotificationCenter()
        let scheduler = TimerNotifications(center: center, now: now, continuousTime: { elapsed })
        let store = ClockTimerStore(defaults: defaults)
        let coordinator = TimerCoordinator(store: store, notifications: scheduler, now: now,
                                           instant: { TimerInstant(uptime: elapsed, bootID: "test") })
        for _ in 0..<3 {
            let id = try XCTUnwrap(coordinator.add())
            coordinator.editInput(id, text: "10秒")
            coordinator.primaryAction(id)
        }
        flush()
        let occurrences = coordinator.timers.compactMap(\.notificationOccurrenceID)
        XCTAssertEqual(Set(occurrences).count, 3)
        XCTAssertTrue(coordinator.timers.allSatisfy { $0.deadline == start.addingTimeInterval(10) })
        for id in Array(center.pendingAdds.keys) { center.finishAdd(id: id) }
        flush()
        XCTAssertEqual(Set(center.requests.values.compactMap { $0.content.userInfo["FloatingClock.occurrence.v1"] as? String }),
                       Set(occurrences.map(\.uuidString)))
        var changes = 0
        coordinator.onChange = { changes += 1 }
        elapsed = 9.75
        coordinator.tick()
        XCTAssertTrue(coordinator.timers.allSatisfy(\.countsDown))
        XCTAssertEqual(changes, 0)
        elapsed = 10
        coordinator.tick()
        XCTAssertTrue(coordinator.timers.allSatisfy { $0.isOvertime && $0.seconds(at: now()) == 0 })
        XCTAssertEqual(store.load(), coordinator.timers)
        elapsed = 12
        coordinator.tick()
        flush()
        XCTAssertTrue(coordinator.timers.allSatisfy { $0.isOvertime && $0.seconds(at: now()) == 2 })
        XCTAssertEqual(coordinator.timers.compactMap(\.notificationOccurrenceID), occurrences)
        XCTAssertEqual(changes, 1)
        XCTAssertTrue(center.pendingAdds.isEmpty)
        XCTAssertEqual(center.requests.count, 3)
    }

    func testQuitWaitsForNewTimerStartedWhileRecoverySnapshotIsPending() throws {
        let center = FakeNotificationCenter()
        let scheduler = TimerNotifications(center: center)
        let suite = "FloatingClock.quit-during-restore.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let coordinator = TimerCoordinator(store: ClockTimerStore(defaults: defaults), notifications: scheduler)
        coordinator.restore()
        coordinator.primaryAction(try XCTUnwrap(coordinator.add()))
        var replies = 0
        XCTAssertTrue(coordinator.prepareForTermination { replies += 1 })
        XCTAssertNil(center.added)
        center.finishPending()
        flush()
        XCTAssertEqual(replies, 0)
        XCTAssertTrue(scheduler.prepareForTermination { replies += 1 })
        center.finishAdd()
        flush()
        XCTAssertEqual(replies, 2)
        XCTAssertEqual(center.requests.count, 1)
    }

    func testAuthorizationFailureReleasesQuitAndReportsErrorWithoutSubmitting() throws {
        for granted in [false, true] {
            let center = FakeNotificationCenter()
            center.delayAuthorization = true
            let scheduler = TimerNotifications(center: center)
            var events: [String] = []
            scheduler.schedule(try running()) { message in
                XCTAssertNotNil(message)
                events.append("failure")
            }
            XCTAssertTrue(scheduler.prepareForTermination { events.append("quit") })
            let callback = try XCTUnwrap(center.authorizations.first)
            callback(granted, granted ? NSError(domain: "test", code: 1) : nil)
            flush()
            XCTAssertEqual(events, ["failure", "quit"])
            XCTAssertNil(center.added)
        }
    }

    func testCanceledAuthorizationDoesNotBlockQuitOrSubmitOnLateGrant() throws {
        let center = FakeNotificationCenter()
        center.delayAuthorization = true
        let scheduler = TimerNotifications(center: center)
        let timer = try running()
        scheduler.schedule(timer) { _ in XCTFail("Canceled request") }
        var replies = 0
        XCTAssertTrue(scheduler.prepareForTermination { replies += 1 })
        scheduler.cancel(timer.id)
        XCTAssertEqual(replies, 1)
        let callback = try XCTUnwrap(center.authorizations.first)
        callback(true, nil)
        flush()
        XCTAssertNil(center.added)
        XCTAssertEqual(replies, 1)
    }

    func testCanceledAddFinishingAfterResumeDoesNotEraseTheReplacementOrReplyEarly() throws {
        let center = FakeNotificationCenter()
        let scheduler = TimerNotifications(center: center)
        var timer = try running()
        scheduler.schedule(timer) { _ in XCTFail("Canceled request") }
        flush()
        let canceled = try XCTUnwrap(center.added?.identifier)
        scheduler.cancel(timer.id)
        timer.pause(at: Date())
        timer.resume(at: Date())
        scheduler.schedule(timer) { XCTAssertNil($0) }
        flush()
        let replacement = try XCTUnwrap(center.added?.identifier)
        XCTAssertNotEqual(canceled, replacement)
        var replies = 0
        XCTAssertTrue(scheduler.prepareForTermination { replies += 1 })
        center.finishAdd(id: replacement)
        flush()
        XCTAssertEqual(replies, 0)
        center.finishAdd(id: canceled)
        flush()
        XCTAssertEqual(replies, 1)
        XCTAssertEqual(Array(center.requests.keys), [replacement])
    }

    func testQuitWaitsForAddFailureAndReportsItOnce() throws {
        let center = FakeNotificationCenter()
        let scheduler = TimerNotifications(center: center)
        var errors: [String] = []
        scheduler.schedule(try running()) { if let error = $0 { errors.append(error) } }
        flush()
        var replies = 0
        XCTAssertTrue(scheduler.prepareForTermination { replies += 1 })
        XCTAssertEqual(replies, 0)
        center.finishAdd(NSError(domain: "test", code: 1))
        flush()
        XCTAssertEqual(errors.count, 1)
        XCTAssertTrue(center.requests.isEmpty)
        XCTAssertEqual(replies, 1)
    }

    func testQuitTimeoutRepliesOnceEvenIfSubmissionEventuallyCompletes() throws {
        let center = FakeNotificationCenter()
        let scheduler = TimerNotifications(center: center, terminationTimeout: 0)
        scheduler.schedule(try running()) { XCTAssertNil($0) }
        flush()
        let finished = expectation(description: "bounded termination wait")
        var replies = 0
        XCTAssertTrue(scheduler.prepareForTermination {
            replies += 1
            finished.fulfill()
        })
        XCTAssertEqual(replies, 0)
        wait(for: [finished], timeout: 1)
        center.finishAdd()
        flush()
        XCTAssertEqual(replies, 1)
    }

    func testQuitWithoutCancellationDoesNotWaitForRecovery() throws {
        let center = FakeNotificationCenter()
        let scheduler = TimerNotifications(center: center)
        scheduler.beginRecovery()
        scheduler.schedule(try running()) { _ in }
        scheduler.endRecovery()
        XCTAssertFalse(scheduler.prepareForTermination { XCTFail("should not defer") })
    }

    func testStopResumeDuringRecoveryWaitsForReplacementBeforeQuit() throws {
        var timer = try running()
        let old = intervalRequest(timer)
        let center = FakeNotificationCenter()
        center.requests[old.identifier] = old
        let scheduler = TimerNotifications(center: center)
        scheduler.beginRecovery()
        scheduler.schedule(timer) { _ in }
        scheduler.endRecovery()
        scheduler.cancel(timer.id)
        timer.pause(at: Date())
        timer.resume(at: Date())
        scheduler.schedule(timer) { _ in }
        var replied = false
        XCTAssertTrue(scheduler.prepareForTermination { replied = true })
        center.finishPending()
        flush()
        XCTAssertFalse(replied)
        let replacement = try XCTUnwrap(center.added)
        XCTAssertNotEqual(replacement.identifier, old.identifier)
        center.finishAdd()
        flush()
        XCTAssertTrue(replied)
        XCTAssertNil(center.requests[old.identifier])
        XCTAssertNotNil(center.requests[replacement.identifier])
    }

    func testReplacementAlreadyCommittedBeforeQuitDoesNotDuplicate() throws {
        let timer = try running()
        let center = FakeNotificationCenter()
        center.commitsAtAdd = true
        let old = intervalRequest(timer, body: "needs replacement")
        center.requests[old.identifier] = old
        let scheduler = TimerNotifications(center: center)
        scheduler.beginRecovery()
        scheduler.schedule(timer) { _ in }
        scheduler.endRecovery()
        center.finishPending()
        flush()
        XCTAssertEqual(center.added?.identifier, old.identifier)
        XCTAssertEqual(center.requests.count, 1)
        XCTAssertFalse(scheduler.prepareForTermination { XCTFail("should not defer") })
        XCTAssertEqual(center.requests.count, 1)
    }

    func testQuitWaitsForCanceledAddCallbackAndRemovesLateCommit() throws {
        let timer = try running()
        let center = FakeNotificationCenter()
        let scheduler = TimerNotifications(center: center)
        scheduler.schedule(timer) { _ in }
        flush()
        scheduler.cancel(timer.id)
        var replied = false
        XCTAssertTrue(scheduler.prepareForTermination { replied = true })
        center.finishAdd()
        flush()
        XCTAssertTrue(replied)
        XCTAssertNil(center.requests[try XCTUnwrap(center.added?.identifier)])
    }

    func testRecoveryAdoptsMatchingRequestAndKeepsItWithoutAuthorization() throws {
        let timer = try running()
        let center = FakeNotificationCenter()
        let old = intervalRequest(timer)
        center.requests[old.identifier] = old
        let scheduler = TimerNotifications(center: center)
        scheduler.beginRecovery()
        scheduler.schedule(timer) { _ in }
        scheduler.endRecovery()
        center.finishPending()
        flush()
        XCTAssertNotNil(center.requests[old.identifier])
        XCTAssertNil(center.added)
        scheduler.cancel(timer.id)
        XCTAssertNil(center.requests[old.identifier])
    }

    func testReplacementFailureRetainsOldRequestAndSuccessCleansIt() throws {
        let timer = try running()
        let center = FakeNotificationCenter()
        let old = intervalRequest(timer, body: "needs replacement")
        center.requests[old.identifier] = old
        let scheduler = TimerNotifications(center: center)
        scheduler.beginRecovery()
        scheduler.schedule(timer) { _ in }
        scheduler.endRecovery()
        center.finishPending()
        flush(); flush()
        XCTAssertNotNil(center.requests[old.identifier])
        center.finishAdd(NSError(domain: "test", code: 1))
        flush()
        XCTAssertNotNil(center.requests[old.identifier])
        scheduler.schedule(timer) { _ in }
        flush()
        center.finishAdd()
        flush()
        XCTAssertEqual(center.added?.identifier, old.identifier)
        XCTAssertNotNil(center.requests[old.identifier])
    }

    func testCancelBeforeRecoveryAndLateAddDoNotLeaveNotifications() throws {
        let timer = try running()
        let center = FakeNotificationCenter()
        let old = intervalRequest(timer, body: "needs replacement")
        center.requests[old.identifier] = old
        let scheduler = TimerNotifications(center: center)
        scheduler.beginRecovery()
        scheduler.schedule(timer) { _ in }
        scheduler.endRecovery()
        scheduler.cancel(timer.id)
        center.finishPending()
        flush()
        XCTAssertNil(center.requests[old.identifier])
        scheduler.schedule(timer) { _ in }
        flush()
        scheduler.cancel(timer.id)
        center.finishAdd()
        flush()
        XCTAssertNil(center.requests[center.added!.identifier])
    }

    func testLateReplacementCallbackChecksWhetherOldRequestWasDelivered() throws {
        for oldWasDelivered in [false, true] {
            var wall = Date()
            var continuous: TimeInterval = 100
            var timer = ClockTimer()
            timer.input = "1.0秒"
            try timer.start(at: wall)
            let center = FakeNotificationCenter()
            let old = intervalRequest(timer, body: "needs replacement")
            center.requests[old.identifier] = old
            let scheduler = TimerNotifications(center: center, now: { wall }, continuousTime: { continuous })
            scheduler.beginRecovery()
            scheduler.schedule(timer) { _ in }
            scheduler.endRecovery()
            center.finishPending()
            flush()
            XCTAssertEqual(center.pendingAdds.count, 1)
            wall = wall.addingTimeInterval(2)
            continuous += 2
            if oldWasDelivered {
                center.deliveredRequests[old.identifier] = old
                center.deliveredIDs = [old.identifier]
                center.requests[old.identifier] = nil
            }
            center.finishAdd()
            flush(); flush()
            XCTAssertEqual(center.requests[old.identifier] != nil, !oldWasDelivered)
        }
    }

    func testDeleteRemovesRandomIDDeliveredBetweenRecoverySnapshots() throws {
        for due in [false, true] {
            let suite = "FloatingClock.delivered-transition.\(UUID())"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let store = ClockTimerStore(defaults: defaults)
            let timer = try running()
            let other = try running()
            let occurrence = try XCTUnwrap(timer.notificationOccurrenceID)
            let delivered = intervalRequest(timer)
            let duplicate = intervalRequest(timer)
            let unrelated = intervalRequest(other)
            let center = FakeNotificationCenter()
            center.delayDelivered = true
            center.requests = [delivered.identifier: delivered, duplicate.identifier: duplicate, unrelated.identifier: unrelated]
            let now = try XCTUnwrap(timer.deadline).addingTimeInterval(due ? 1 : -1)
            store.save([timer, other])
            let scheduler = TimerNotifications(center: center, now: { now })
            let coordinator = TimerCoordinator(store: store, notifications: scheduler, now: { now })
            coordinator.restore()
            center.finishPending()
            flush()
            let finishDelivery = try XCTUnwrap(center.deliveredCallback)
            center.requests[delivered.identifier] = nil
            center.deliveredIDs = [delivered.identifier]
            finishDelivery([delivered])
            flush()
            XCTAssertEqual(center.deliveredIDs, [delivered.identifier])
            XCTAssertEqual(Array(center.requests.keys), [unrelated.identifier])
            XCTAssertEqual(store.loadNotificationRequestIndex()[timer.id.uuidString]?[occurrence.uuidString], [delivered.identifier])
            coordinator.remove(timer.id)
            XCTAssertTrue(center.deliveredIDs.isEmpty)
            XCTAssertNil(store.loadNotificationRequestIndex()[timer.id.uuidString])
            XCTAssertEqual(Array(center.requests.keys), [unrelated.identifier])
        }
    }

    func testDeliveredOccurrenceSuppressesPendingDuplicateWithoutAffectingAnotherTimer() throws {
        for due in [false, true] {
            let center = FakeNotificationCenter()
            let timer = try running()
            let other = try running()
            let pending = intervalRequest(timer)
            let delivered = intervalRequest(timer)
            let unrelated = intervalRequest(other)
            center.requests = [pending.identifier: pending, unrelated.identifier: unrelated]
            center.deliveredIDs = [delivered.identifier]
            center.deliveredRequests[delivered.identifier] = delivered
            let scheduler = TimerNotifications(center: center)
            scheduler.beginRecovery()
            if due { scheduler.preserveDueNotification(timer) }
            else { scheduler.schedule(timer) { XCTAssertNil($0) } }
            scheduler.schedule(other) { XCTAssertNil($0) }
            scheduler.endRecovery()
            center.finishPending()
            flush()
            XCTAssertEqual(Array(center.requests.keys), [unrelated.identifier], "due=\(due)")
            XCTAssertEqual(center.deliveredIDs, [delivered.identifier])
            XCTAssertNil(center.added)
            scheduler.cancel(timer.id)
            XCTAssertTrue(center.deliveredIDs.isEmpty)
            XCTAssertEqual(Array(center.requests.keys), [unrelated.identifier])
        }
    }

    func testDuplicateRequestsForOneOccurrenceRetainExactlyOneUntilCanceled() throws {
        for due in [false, true] {
            let center = FakeNotificationCenter()
            let timer = try running()
            let first = intervalRequest(timer)
            let second = intervalRequest(timer)
            let stale = withoutOccurrence(intervalRequest(timer))
            center.requests = [first.identifier: first, second.identifier: second, stale.identifier: stale]
            let scheduler = TimerNotifications(center: center)
            scheduler.beginRecovery()
            if due { scheduler.preserveDueNotification(timer) }
            else { scheduler.schedule(timer) { XCTAssertNil($0) } }
            scheduler.endRecovery()
            center.finishPending()
            flush()
            XCTAssertNil(center.requests[stale.identifier])
            XCTAssertEqual(center.requests.count, 1, "due=\(due)")
            XCTAssertNil(center.added)
            scheduler.cancel(timer.id)
            XCTAssertTrue(center.requests.isEmpty)
        }
    }

    func testFailedReplacementCannotLeaveTwoPendingCopiesOfOneOccurrence() throws {
        let center = FakeNotificationCenter()
        let timer = try running()
        let first = intervalRequest(timer, body: "old")
        let second = intervalRequest(timer, body: "old")
        center.requests = [first.identifier: first, second.identifier: second]
        let scheduler = TimerNotifications(center: center)
        scheduler.beginRecovery()
        scheduler.schedule(timer) { XCTAssertNotNil($0) }
        scheduler.endRecovery()
        center.finishPending()
        flush()
        let replacing = try XCTUnwrap(center.added)
        center.finishAdd(NSError(domain: "test", code: 1))
        flush()
        XCTAssertEqual(Array(center.requests.keys), [replacing.identifier])
    }

    func testDueRequestSurvivesRecoveryUntilExplicitRemoval() throws {
        let timer = try running()
        let center = FakeNotificationCenter()
        let old = intervalRequest(timer)
        center.requests[old.identifier] = old
        let scheduler = TimerNotifications(center: center)
        scheduler.beginRecovery()
        scheduler.preserveDueNotification(timer)
        scheduler.endRecovery()
        center.finishPending()
        flush()
        XCTAssertNotNil(center.requests[old.identifier])
        scheduler.cancel(timer.id)
        XCTAssertNil(center.requests[old.identifier])
    }

    func testQuittingBeforeRecoveryLeavesOldRequestIntact() throws {
        let timer = try running()
        let center = FakeNotificationCenter()
        let old = intervalRequest(timer)
        center.requests[old.identifier] = old
        var scheduler: TimerNotifications? = TimerNotifications(center: center)
        scheduler!.beginRecovery()
        scheduler!.schedule(timer) { _ in }
        scheduler!.endRecovery()
        scheduler = nil
        center.finishPending()
        flush()
        XCTAssertNotNil(center.requests[old.identifier])
    }

    func testDurationAuthorizationDelayUsesContinuousTimeAcrossWallClockJumps() throws {
        for wallJump: TimeInterval in [-3600, 3600] {
            let timer = try running()
            let center = FakeNotificationCenter()
            center.delayAuthorization = true
            var wall = Date()
            var continuous: TimeInterval = 100
            let scheduler = TimerNotifications(center: center, now: { wall }, continuousTime: { continuous })
            scheduler.schedule(timer) { _ in }
            wall = wall.addingTimeInterval(wallJump)
            continuous += 10
            center.authorizations.last?(true, nil)
            flush()
            let trigger = try XCTUnwrap(center.added?.trigger as? UNTimeIntervalNotificationTrigger)
            XCTAssertEqual(trigger.timeInterval, 590, accuracy: 1)
        }
    }

    func testRecoveryWaitAndAuthorizationShareContinuousAnchor() throws {
        let timer = try running()
        let center = FakeNotificationCenter()
        center.delayAuthorization = true
        var wall = Date()
        var continuous: TimeInterval = 100
        let scheduler = TimerNotifications(center: center, now: { wall }, continuousTime: { continuous })
        scheduler.beginRecovery()
        scheduler.schedule(timer) { _ in }
        scheduler.endRecovery()
        wall = wall.addingTimeInterval(3600)
        continuous += 10
        center.finishPending()
        flush()
        wall = wall.addingTimeInterval(-7200)
        continuous += 5
        center.authorizations.last?(true, nil)
        flush()
        let trigger = try XCTUnwrap(center.added?.trigger as? UNTimeIntervalNotificationTrigger)
        XCTAssertEqual(trigger.timeInterval, 585, accuracy: 1)
    }

    func testAuthorizationFinishingAfterDeadlineRequestsImmediateDelivery() throws {
        let timer = try running()
        let center = FakeNotificationCenter()
        center.delayAuthorization = true
        var continuous: TimeInterval = 100
        let scheduler = TimerNotifications(center: center, continuousTime: { continuous })
        scheduler.schedule(timer) { _ in }
        continuous += 700
        center.authorizations.last?(true, nil)
        flush()
        XCTAssertNotNil(center.added)
        XCTAssertNil(center.added?.trigger)
    }

    func testResumedTargetBodyShowsNextDay() throws {
        let center = FakeNotificationCenter()
        let scheduler = TimerNotifications(center: center)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let start = calendar.date(bySettingHour: 23, minute: 50, second: 0, of: Date().addingTimeInterval(86400))!
        var timer = ClockTimer()
        timer.inputKind = .targetTime
        timer.input = "23:59"
        try timer.start(at: start, calendar: calendar)
        timer.pause(at: start.addingTimeInterval(60))
        timer.resume(at: start.addingTimeInterval(1230))
        scheduler.schedule(timer) { _ in }
        flush()
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        XCTAssertTrue(center.added!.content.body.contains(formatter.string(from: timer.deadline!)))
        XCTAssertEqual(calendar.component(.hour, from: timer.deadline!), 0)
        let trigger = try XCTUnwrap(center.added?.trigger as? UNCalendarNotificationTrigger)
        XCTAssertEqual(trigger.dateComponents.second, 30)
        XCTAssertEqual(trigger.nextTriggerDate(), timer.deadline)
    }

    func testCancelRemovesAlreadyCommittedAddBeforeCallback() throws {
        let timer = try running()
        let center = FakeNotificationCenter()
        center.commitsAtAdd = true
        let scheduler = TimerNotifications(center: center)
        scheduler.schedule(timer) { _ in }
        flush()
        let id = try XCTUnwrap(center.added?.identifier)
        XCTAssertNotNil(center.requests[id])
        scheduler.cancel(timer.id)
        XCTAssertNil(center.requests[id])
        center.finishAdd()
        flush()
        XCTAssertNil(center.requests[id])
    }

    func testIntervalWithoutOccurrenceIsReplacedEvenIfOtherMetadataMatches() throws {
        let timer = try running()
        let center = FakeNotificationCenter()
        let old = withoutOccurrence(intervalRequest(timer))
        center.requests[old.identifier] = old
        let scheduler = TimerNotifications(center: center)
        scheduler.beginRecovery()
        scheduler.schedule(timer) { _ in }
        scheduler.endRecovery()
        center.finishPending()
        flush()
        XCTAssertNotNil(center.added)
        XCTAssertNotNil(center.requests[old.identifier])
        XCTAssertEqual(center.added?.content.userInfo["FloatingClock.deadline.v1"] as? Double,
                       timer.deadline!.timeIntervalSince1970)
        XCTAssertEqual(center.added?.content.userInfo["FloatingClock.occurrence.v1"] as? String, timer.notificationOccurrenceID?.uuidString)
    }

    func testRecoveryStopThenResumeCancelsOldRequestBeforeNewOne() throws {
        var timer = try running()
        let center = FakeNotificationCenter()
        let old = intervalRequest(timer)
        center.requests[old.identifier] = old
        let scheduler = TimerNotifications(center: center)
        scheduler.beginRecovery()
        scheduler.schedule(timer) { _ in }
        scheduler.endRecovery()
        scheduler.cancel(timer.id)
        let paused = Date().addingTimeInterval(10)
        timer.pause(at: paused)
        timer.resume(at: paused.addingTimeInterval(120))
        scheduler.schedule(timer) { _ in }
        center.finishPending()
        flush()
        XCTAssertNil(center.requests[old.identifier])
        let replacement = try XCTUnwrap(center.added)
        XCTAssertNotEqual(replacement.identifier, old.identifier)
        center.finishAdd()
        flush()
        XCTAssertNotNil(center.requests[replacement.identifier])
    }

    func testDeliveredOldRequestBeforeSnapshotOrDuringAuthorizationIsNotDuplicated() throws {
        for beforeSnapshot in [false, true] {
            var wall = Date()
            var continuous: TimeInterval = 100
            var timer = ClockTimer()
            timer.input = "5.0秒"
            try timer.start(at: wall.addingTimeInterval(-4))
            let center = FakeNotificationCenter()
            center.delayAuthorization = true
            let old = intervalRequest(timer, body: "needs replacement")
            center.requests[old.identifier] = old
            center.deliveredRequests[old.identifier] = old
            let scheduler = TimerNotifications(center: center, now: { wall }, continuousTime: { continuous })
            scheduler.beginRecovery()
            scheduler.schedule(timer) { _ in }
            scheduler.endRecovery()
            if beforeSnapshot {
                center.requests[old.identifier] = nil
                center.deliveredIDs = [old.identifier]
            }
            center.finishPending()
            flush()
            if !beforeSnapshot {
                center.requests[old.identifier] = nil
                center.deliveredIDs = [old.identifier]
            }
            wall = wall.addingTimeInterval(2)
            continuous += 2
            center.authorizations.last?(true, nil)
            flush()
            XCTAssertNil(center.added)
            XCTAssertTrue(center.deliveredIDs.contains(old.identifier))
        }
    }

    func testCoordinatorPreservesPendingOvertimeForRunningAndPausedTimers() throws {
        for paused in [false, true] {
            let now = Date()
            var timer = ClockTimer()
            timer.input = "1.0秒"
            try timer.start(at: now.addingTimeInterval(-2))
            let current = intervalRequest(timer)
            let missingOccurrence = withoutOccurrence(intervalRequest(timer))
            if paused { timer.pause(at: now) } else { timer.finishIfNeeded(at: now) }
            let suite = "FloatingClock.notification-overtime.\(UUID())"
            let defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }
            let store = ClockTimerStore(defaults: defaults)
            store.save([timer])
            let center = FakeNotificationCenter()
            center.requests[current.identifier] = current
            center.requests[missingOccurrence.identifier] = missingOccurrence
            let scheduler = TimerNotifications(center: center, now: { now })
            let coordinator = TimerCoordinator(store: store, notifications: scheduler)
            coordinator.restore(at: now)
            center.finishPending()
            flush()
            XCTAssertNotNil(center.requests[current.identifier])
            XCTAssertNil(center.requests[missingOccurrence.identifier])
        }
    }

    func testOccurrencePersistsAndChangesForNewRunsButNotOvertime() throws {
        let now = Date()
        var timer = ClockTimer()
        timer.input = "1"
        try timer.start(at: now)
        let initial = try XCTUnwrap(timer.notificationOccurrenceID)
        timer = try JSONDecoder().decode(ClockTimer.self, from: JSONEncoder().encode(timer))
        XCTAssertEqual(timer.notificationOccurrenceID, initial)
        timer.pause(at: now.addingTimeInterval(10))
        XCTAssertEqual(timer.notificationOccurrenceID, initial)
        timer.resume(at: now.addingTimeInterval(20))
        let resumed = try XCTUnwrap(timer.notificationOccurrenceID)
        XCTAssertNotEqual(initial, resumed)
        timer.finishIfNeeded(at: now.addingTimeInterval(120))
        timer.pause(at: now.addingTimeInterval(121))
        timer.resume(at: now.addingTimeInterval(122))
        XCTAssertEqual(timer.notificationOccurrenceID, resumed)
        timer.reset()
        XCTAssertNil(timer.notificationOccurrenceID)
        try timer.start(at: now)
        XCTAssertNotEqual(timer.notificationOccurrenceID, resumed)
    }

    func testDeliveredWithoutCurrentOccurrenceDoesNotSuppressNewRunAtSameTargetTime() throws {
        for hasOldOccurrence in [false, true] {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = .current
            let start = calendar.startOfDay(for: Date().addingTimeInterval(86400))
            var timer = ClockTimer()
            timer.inputKind = .targetTime
            timer.input = "18:40"
            try timer.start(at: start, calendar: calendar)
            let oldOccurrence = try XCTUnwrap(timer.notificationOccurrenceID)
            let deadline = try XCTUnwrap(timer.deadline)
            timer.reset()
            try timer.start(at: start, calendar: calendar)
            XCTAssertEqual(timer.deadline, deadline)
            XCTAssertNotEqual(timer.notificationOccurrenceID, oldOccurrence)
            let center = FakeNotificationCenter()
            center.delayAuthorization = true
            let identifier = "FloatingClock.timer.\(timer.id.uuidString).\(UUID().uuidString)"
            let oldContent = UNMutableNotificationContent()
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd HH:mm"
            oldContent.body = "已到达设定时间 \(formatter.string(from: deadline))。"
            oldContent.userInfo = ["FloatingClock.deadline.v1": deadline.timeIntervalSince1970,
                                   "FloatingClock.kind.v1": timer.inputKind.rawValue]
            if hasOldOccurrence { oldContent.userInfo["FloatingClock.occurrence.v1"] = oldOccurrence.uuidString }
            center.deliveredRequests[identifier] = UNNotificationRequest(identifier: identifier, content: oldContent, trigger: nil)
            center.deliveredIDs = [identifier]
            var wall = start
            let scheduler = TimerNotifications(center: center, now: { wall })
            scheduler.beginRecovery()
            scheduler.schedule(timer) { _ in }
            scheduler.endRecovery()
            center.finishPending()
            flush()
            wall = deadline.addingTimeInterval(1)
            center.authorizations.last?(true, nil)
            flush()
            XCTAssertNotNil(center.added)
            XCTAssertNil(center.added?.trigger)
        }
    }

    func testSameOccurrencePendingSurvivesWallReanchorAndOldDelivered() throws {
        let originalTimer = try running()
        let current = intervalRequest(originalTimer)
        var record = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(originalTimer)) as? [String: Any])
        record["startedAt"] = try XCTUnwrap(record["startedAt"] as? Double) + 3600
        let timer = try JSONDecoder().decode(ClockTimer.self, from: JSONSerialization.data(withJSONObject: record))
        XCTAssertEqual(timer.notificationOccurrenceID, originalTimer.notificationOccurrenceID)
        let center = FakeNotificationCenter()
        center.requests[current.identifier] = current
        let oldID = "FloatingClock.timer.\(timer.id.uuidString).\(UUID().uuidString)"
        let oldContent = UNMutableNotificationContent()
        oldContent.userInfo = ["FloatingClock.occurrence.v1": UUID().uuidString]
        center.deliveredRequests[oldID] = UNNotificationRequest(identifier: oldID, content: oldContent, trigger: nil)
        center.deliveredIDs = [oldID]
        let scheduler = TimerNotifications(center: center)
        scheduler.beginRecovery()
        scheduler.schedule(timer) { _ in }
        scheduler.endRecovery()
        center.finishPending()
        flush()
        XCTAssertNil(center.added)
        XCTAssertNotNil(center.requests[current.identifier])
    }

    func testPendingProtectsAgainstImmediateDuplicateOnlyForSameOccurrence() throws {
        for hasOccurrence in [false, true] {
            var wall = Date()
            var continuous: TimeInterval = 100
            var timer = ClockTimer()
            timer.input = "5.0秒"
            try timer.start(at: wall.addingTimeInterval(-4))
            let center = FakeNotificationCenter()
            center.delayAuthorization = true
            let matching = intervalRequest(timer, body: "needs replacement")
            let current = hasOccurrence ? matching : withoutOccurrence(matching)
            center.requests[current.identifier] = current
            let scheduler = TimerNotifications(center: center, now: { wall }, continuousTime: { continuous })
            scheduler.beginRecovery()
            scheduler.schedule(timer) { _ in }
            scheduler.endRecovery()
            center.finishPending()
            flush()
            center.afterDelivered = {
                center.afterDelivered = nil
                wall = wall.addingTimeInterval(2)
                continuous += 2
                center.requests[current.identifier] = nil
                center.deliveredRequests[current.identifier] = current
                center.deliveredIDs = [current.identifier]
            }
            center.authorizations.last?(true, nil)
            flush()
            XCTAssertEqual(center.added == nil, hasOccurrence)
            XCTAssertNil(center.added?.trigger)
        }
    }

    func testSecondNewYorkFallbackHourUsesUnambiguousUTCComponents() throws {
        let zone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        var local = Calendar(identifier: .gregorian)
        local.timeZone = zone
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let start = try XCTUnwrap(utc.date(from: DateComponents(year: 2027, month: 11, day: 7, hour: 4, minute: 30)))
        var timer = ClockTimer()
        timer.inputKind = .targetTime
        timer.input = "01:30"
        try timer.start(at: start, calendar: local)
        timer.pause(at: start)
        timer.resume(at: start.addingTimeInterval(3600))
        XCTAssertEqual(timer.deadline, utc.date(from: DateComponents(year: 2027, month: 11, day: 7, hour: 6, minute: 30)))
        let center = FakeNotificationCenter()
        let scheduler = TimerNotifications(center: center, now: { start })
        scheduler.schedule(timer) { _ in }
        flush()
        let trigger = try XCTUnwrap(center.added?.trigger as? UNCalendarNotificationTrigger)
        XCTAssertEqual(trigger.dateComponents.timeZone?.secondsFromGMT(), 0)
        XCTAssertEqual(trigger.dateComponents.hour, 6)
        XCTAssertEqual(trigger.dateComponents.minute, 30)
        XCTAssertEqual(utc.date(from: trigger.dateComponents), timer.deadline)
    }

    func testTargetBodyUsesResumedDeadlineIncludingSecondsAndDate() throws {
        let center = FakeNotificationCenter()
        let scheduler = TimerNotifications(center: center)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let start = calendar.date(bySettingHour: 18, minute: 30, second: 0, of: Date().addingTimeInterval(86400))!
        var timer = ClockTimer()
        timer.inputKind = .targetTime
        timer.input = "18:40"
        try timer.start(at: start, calendar: calendar)
        timer.pause(at: start.addingTimeInterval(120))
        timer.resume(at: start.addingTimeInterval(720))
        scheduler.schedule(timer) { _ in }
        flush()
        XCTAssertTrue(center.added!.content.body.contains("18:50"))
        XCTAssertTrue(center.added!.trigger is UNCalendarNotificationTrigger)
        timer.pause(at: start.addingTimeInterval(721))
        timer.resume(at: start.addingTimeInterval(722))
        scheduler.schedule(timer) { _ in }
        flush()
        XCTAssertTrue(center.added!.content.body.contains("18:50:01"))
    }
}
