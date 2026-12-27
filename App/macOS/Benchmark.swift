import AppKit

/// `AppLancelot --benchmark`: times opening and typing, prints the result and quits.
/// "drawn" stops when the frame is handed over to the window server; "settled" also waits for any animation to end.
/// The window server and the display add their own delay, which this cannot see.
enum Benchmark {
    static func run(launcher: LauncherController, library: AppLibrary) {
        Task {
            while library.apps.isEmpty { try? await Task.sleep(for: .milliseconds(50)) }
            var opening: [(Double, Double)] = [], typing: [(Double, Double)] = []
            for _ in 0..<50 {
                opening.append(await time(launcher) { launcher.show() })
                try? await Task.sleep(for: .milliseconds(60))
                for query in ["s", "sa", "saf"] {
                    typing.append(await time(launcher) { launcher.setQuery(query) })
                    try? await Task.sleep(for: .milliseconds(30))
                }
                launcher.hide()
                try? await Task.sleep(for: .milliseconds(60))
            }
            print("apps \(library.apps.count)")
            for (name, values) in [("open", opening), ("typing", typing)] {
                print("\(name) drawn:   \(summary(values.map(\.0)))")
                print("\(name) settled: \(summary(values.map(\.1)))")
            }
            NSApp.terminate(nil)
        }
    }

    private static func time(_ launcher: LauncherController, _ change: () -> Void) async -> (drawn: Double, settled: Double) {
        let start = ContinuousClock.now
        var drawn = Duration.zero
        await withCheckedContinuation { done in
            CATransaction.begin()
            CATransaction.setCompletionBlock { done.resume() }
            change()
            CATransaction.commit()
            launcher.drawNow()
            drawn = ContinuousClock.now - start
        }
        return (drawn / .milliseconds(1), (ContinuousClock.now - start) / .milliseconds(1))
    }

    private static func summary(_ values: [Double]) -> String {
        let v = values.sorted()
        return String(format: "first %.1f  median %.1f  p95 %.1f  max %.1f ms (n=%d)", values[0], v[v.count / 2], v[v.count * 95 / 100], v.last!, v.count)
    }
}
