// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 MockTab contributors
// SPDX-License-Identifier: GPL-3.0-or-later

#if DEBUG
import Foundation
import os

/// Debug builds only: a line log whose path a defaults key holds, for
/// comparing replays. Lines go out about once a second, appended, and the file
/// reopens each time, so a script can move it aside between runs.
final class DebugLogFile: @unchecked Sendable {  // the lock guards `pending`; the rest is set once
    let path: String?
    private let pending = OSAllocatedUnfairLock(initialState: "")
    private let timer: DispatchSourceTimer?

    init(defaultsKey: String) {
        let path = UserDefaults.standard.string(forKey: defaultsKey)
        self.path = path
        guard path != nil else { timer = nil; return }
        let t = DispatchSource.makeTimerSource(
            queue: DispatchQueue(label: "com.cyzor.mocktab.\(defaultsKey)", qos: .utility))
        timer = t
        t.schedule(deadline: .now() + 1, repeating: 1)
        t.setEventHandler { [weak self] in self?.flush() }
        t.resume()
    }

    var isOn: Bool { path != nil }

    /// Adds `line` behind the system uptime.
    func append(_ line: String) {
        guard path != nil else { return }
        let stamped = String(format: "%.2f", ProcessInfo.processInfo.systemUptime) + "\t" + line + "\n"
        pending.withLock { $0 += stamped }
    }

    private func flush() {
        guard let path else { return }
        let text = pending.withLock { p -> String in defer { p = "" }; return p }
        guard !text.isEmpty else { return }
        if !FileManager.default.fileExists(atPath: path) {
            FileManager.default.createFile(atPath: path, contents: nil)
        }
        guard let handle = FileHandle(forWritingAtPath: path) else { return }
        handle.seekToEndOfFile()
        handle.write(Data(text.utf8))
        try? handle.close()
    }
}
#endif
