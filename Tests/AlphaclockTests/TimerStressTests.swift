import AppKit
import ClockCore
import XCTest
@testable import Alphaclock

private final class StressNotifications: TimerNotificationScheduling {
    var pending = Set<UUID>()
    var submissions = 0

    func schedule(_ timer: ClockTimer, completion: @escaping (String?) -> Void) {
        submissions += 1
        pending.insert(timer.id)
        completion(nil)
    }

    func cancel(_ id: UUID) {
        pending.remove(id)
    }
}

final class TimerStressTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func makeStore() throws -> ClockTimerStore {
        let suite = "FloatingClock.stress.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return ClockTimerStore(defaults: defaults)
    }

    func testDayOfFiveHertzTicksAcrossWallClockChanges() throws {
        let store = try makeStore()
        let notifications = StressNotifications()
        let start = self.start
        var wall = start
        var elapsed = 0.0
        let timers = TimerCoordinator(store: store, notifications: notifications, now: { wall },
                                      instant: { TimerInstant(uptime: elapsed, bootID: "test") })
        let countdown = try XCTUnwrap(timers.add())
        timers.editInput(countdown, text: "720")
        timers.primaryAction(countdown)
        let stopwatch = try XCTUnwrap(timers.add())
        timers.toggleMode(stopwatch)
        timers.primaryAction(stopwatch)
        var transitions = 0
        var readouts = 0
        var sample = timers.readoutTime()
        timers.onChange = { [unowned timers] in
            transitions += 1
            sample = timers.readoutTime()
        }
        timers.onReadoutChange = { now, instant in
            readouts += 1
            sample = (now, instant)
        }

        for tick in 1...(86_400 * 5) {
            elapsed = Double(tick) / 5
            let jump = elapsed < 21_600 ? 0.0 : (elapsed < 64_800 ? 3600.0 : -3600.0)
            wall = start.addingTimeInterval(elapsed + jump)
            timers.tick()
            if tick.isMultiple(of: 300) {
                XCTAssertEqual(sample.now, wall)
                XCTAssertEqual(sample.instant?.uptime, elapsed)
                let values = timers.timers.map { $0.seconds(at: sample.now, instant: sample.instant) }
                XCTAssertEqual(values, [abs(43_200 - elapsed), elapsed], "tick \(tick)")
                XCTAssertEqual(timers.timers[0].isOvertime, elapsed >= 43_200)
            }
        }
        XCTAssertEqual(transitions, 1)
        XCTAssertEqual(readouts, 86_400 * 5 - 1)
        XCTAssertEqual(notifications.submissions, 1)
        XCTAssertEqual(store.load(), timers.timers)
    }

    func testThousandAddStartDeleteCyclesReleaseRowsAndCancelRequests() throws {
        _ = NSApplication.shared
        let store = try makeStore()
        let notifications = StressNotifications()
        let timers = TimerCoordinator(store: store, notifications: notifications)
        let tray = TimerTrayView(frame: CGRect(x: 0, y: 0, width: 260, height: 100))
        tray.coordinator = timers
        let settings = ClockSettings()
        for cycle in 1...1000 {
            weak var deleted: TimerRowView?
            try autoreleasepool {
                let id = try XCTUnwrap(timers.add())
                timers.primaryAction(id, at: start)
                XCTAssertEqual(notifications.pending, [id])
                tray.refresh(settings: settings)
                deleted = try XCTUnwrap(tray.rows.first)
                timers.remove(id)
                tray.refresh(settings: settings)
            }
            XCTAssertNil(deleted, "cycle \(cycle)")
            XCTAssertTrue(tray.rows.isEmpty)
            XCTAssertTrue(timers.timers.isEmpty)
            XCTAssertTrue(notifications.pending.isEmpty)
        }
        XCTAssertEqual(notifications.submissions, 1000)
        XCTAssertTrue(store.load().isEmpty)
    }

    func testSeededInterleavedPauseResumeAndResetMatchElapsedModel() throws {
        let store = try makeStore()
        let timers = TimerCoordinator(store: store, notifications: StressNotifications())
        let ids = try (0..<3).map { _ in try XCTUnwrap(timers.add()) }
        ids.forEach { timers.toggleMode($0) }
        var seconds = [0, 0, 0]
        var states = Array(repeating: ClockTimerState.idle, count: 3)
        var seed: UInt64 = 42
        for step in 1...1000 {
            seed = seed &* 6364136223846793005 &+ 1
            let index = Int((seed >> 32) % 3)
            for i in ids.indices where states[i] == .running { seconds[i] += 1 }
            let now = start.addingTimeInterval(Double(step))
            if seed & 4 == 0 {
                timers.reset(ids[index])
                if states[index] != .running {
                    states[index] = .idle
                    seconds[index] = 0
                }
            } else {
                timers.primaryAction(ids[index], at: now)
                states[index] = states[index] == .running ? .paused : .running
            }
            XCTAssertEqual(timers.timers.map(\.state), states, "step \(step)")
            XCTAssertEqual(timers.timers.map { $0.seconds(at: now) }, seconds.map(Double.init), "step \(step)")
        }
        XCTAssertEqual(store.load(), timers.timers)
    }
}
