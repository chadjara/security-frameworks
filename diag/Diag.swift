import UIKit

/// Temporary: logs cumulative main-thread CPU time, so work can be measured on a busy machine.
@MainActor
enum Diag {
    static var timer: Timer?
    static func cpu(_ clock: clockid_t) -> Double {
        var t = timespec(); clock_gettime(clock, &t)
        return Double(t.tv_sec) + Double(t.tv_nsec) / 1e9
    }
    static func write(_ s: String) {
        let line = "\(getpid()) \(Date().timeIntervalSince1970) \(cpu(CLOCK_THREAD_CPUTIME_ID)) \(cpu(CLOCK_PROCESS_CPUTIME_ID)) \(s)\n"
        guard let f = fopen("/tmp/diag.log", "a") else { return }
        fputs(line, f); fclose(f)
    }
    static func start() {
        write("launch")
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in MainActor.assumeIsolated { write("tick") } }
        RunLoop.main.add(timer!, forMode: .common)
        for (n, s) in [(UITextField.textDidBeginEditingNotification, "begin"), (UITextView.textDidBeginEditingNotification, "begin"),
                       (UIResponder.keyboardDidShowNotification, "shown")] {
            NotificationCenter.default.addObserver(forName: n, object: nil, queue: nil) { _ in MainActor.assumeIsolated { write(s) } }
        }
    }
}
