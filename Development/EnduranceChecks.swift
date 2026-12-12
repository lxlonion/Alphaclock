import AppKit
import ClockCore

enum EnduranceChecks {
    static func run(seconds: Int) -> Never {
        let suite = "FloatingClock.endurance.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        let timers = TimerCoordinator(store: ClockTimerStore(defaults: defaults), notifications: CheckTimerNotifications())
        let id = timers.add()!
        timers.toggleMode(id)
        let timerStart = TimerInstant.current().uptime
        timers.primaryAction(id)
        var settings = ClockSettings()
        settings.isLocked = true
        let panel = ClockPanel(settings: settings)
        panel.mouseLocationProvider = { CGPoint(x: -100_000, y: -100_000) }
        panel.timerCoordinator = timers
        panel.showClock()

        func finish(_ error: String? = nil) -> Never {
            panel.hideClock()
            defaults.removePersistentDomain(forName: suite)
            if let error { fputs("\(error)\n", stderr) }
            exit(error == nil ? 0 : 1)
        }

        let start = DispatchTime.now()
        let cpuStart = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
        func sample(at offset: Int) {
            var info = proc_taskinfo()
            let size = Int32(MemoryLayout<proc_taskinfo>.size)
            guard proc_pidinfo(getpid(), PROC_PIDTASKINFO, 0, &info, size) == size else {
                finish("Unable to sample process memory.")
            }
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1e9
            let cpu = Double(clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID) - cpuStart) / 1e9
            let readout = panel.timerTray.rows.first?.timeField.stringValue ?? ""
            let expected = TimerInstant.current().uptime - timerStart
            let current = [expected, expected - 1].contains {
                settings.timerDisplayFormat.string(seconds: $0, countingDown: false) == readout
            }
            let report: [String: Any] = [
                "elapsedSeconds": elapsed, "cpuSeconds": cpu, "residentBytes": info.pti_resident_size,
                "readout": readout, "current": current
            ]
            guard let line = try? JSONSerialization.data(withJSONObject: report, options: .sortedKeys) else {
                finish("Unable to encode process metrics.")
            }
            print(String(decoding: line, as: UTF8.self))
            fflush(stdout)
            guard current else { finish("Timer readout did not follow the elapsed time.") }
            if offset == seconds { finish() }
            let next = min(offset + 60, seconds)
            DispatchQueue.main.asyncAfter(deadline: start + .seconds(next)) { sample(at: next) }
        }
        sample(at: 0)
        NSApp.run()
        finish("Application stopped before the test completed.")
    }
}
