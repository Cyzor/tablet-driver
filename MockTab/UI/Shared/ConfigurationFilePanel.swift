// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit

/// A file chosen from the menu, for one Profiles pane to import. Every pane
/// hears about it, also those of other windows; the first to ask gets it.
@MainActor final class ConfigurationImportRequest {
    private var data: Data?
    init(_ data: Data) { self.data = data }

    func take() -> Data? {
        defer { data = nil }
        return data
    }
}

/// The save and open panels for configuration files, shared by the
/// Profiles pane and the app menu. A file that can't be written or read
/// gets the system's own explanation. Files are read and written off the main
/// thread, since a network or cloud drive can take a while to answer.
@MainActor
enum ConfigurationFilePanel {
    static func save(_ data: Data) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = ConfigurationImport.suggestedFileBaseName
        panel.allowedContentTypes = [.json]
        // Button assignments can hold file paths and links with tokens.
        panel.message = String(
            localized: "Saves everything, including serial numbers, app names, and button assignments.",
            comment: "Save panel message for exporting a configuration file; it is complete, so sharing it shares these")
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            let write = BlockOperation {
                let result = Result { try data.write(to: url, options: .atomic) }
                finish(result) { _ in }
            }
            // Exports to one file finish in the order they began.
            write.name = url.path
            for earlier in writes.operations where earlier.name == url.path { write.addDependency(earlier) }
            writes.addOperation(write)
        }
    }

    static func open(_ handler: @escaping @MainActor (Data) -> Void) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.message = String(
            localized: "Choose a MockTab configuration file to import",
            comment: "File picker message for importing a configuration file")
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            let turn = beginImport()
            DispatchQueue.global(qos: .userInitiated).async {
                let result = Result { try Data(contentsOf: url) }
                finish(result, if: { isLatestImport(turn) }, then: handler)
            }
        }
    }

    /// Imports begun, by panel or by drop. A file that took a while to read
    /// can't replace one chosen since.
    private static var importCount = 0

    static func beginImport() -> Int {
        importCount += 1
        return importCount
    }

    static func isLatestImport(_ turn: Int) -> Bool { turn == importCount }

    /// Files being written, here and by a drag out of the Profiles pane.
    nonisolated static let writes: OperationQueue = {
        let queue = OperationQueue()
        queue.qualityOfService = .userInitiated
        return queue
    }()

    private static var quitTimer: Timer?
    private static var lastWriting = Date.distantPast

    /// Holds a quit while an export is still being written, but not for long:
    /// a drive that never answers shouldn't keep MockTab open.
    static func replyToQuit() -> NSApplication.TerminateReply {
        guard writes.operationCount > 0 else { return .terminateNow }
        let deadline = Date(timeIntervalSinceNow: 10)
        lastWriting = Date()
        let timer = Timer(timeInterval: 0.1, repeats: true) { _ in
            MainActor.assumeIsolated {
                if writes.operationCount > 0 { lastWriting = Date() }
                // Leaves a failed export time to show its alert, which then
                // stays until it's dismissed.
                guard NSApp.modalWindow == nil, lastWriting.timeIntervalSinceNow < -0.25 || Date() > deadline
                else { return }
                quitTimer?.invalidate()
                quitTimer = nil
                NSApp.reply(toApplicationShouldTerminate: true)
            }
        }
        quitTimer?.invalidate()
        quitTimer = timer
        RunLoop.main.add(timer, forMode: .common)
        return .terminateLater
    }

    /// Hands a result to the main thread, or shows its error. Through the run
    /// loop, since an alert shown from a task or the main queue would hold up
    /// everything else waiting there.
    private nonisolated static func finish<T: Sendable>(
        _ result: Result<T, any Error>, if wanted: @escaping @MainActor @Sendable () -> Bool = { true },
        then handler: @escaping @MainActor @Sendable (T) -> Void
    ) {
        let result = result.mapError(worded)
        RunLoop.main.perform(inModes: [.default, .modalPanel]) {
            MainActor.assumeIsolated {
                guard wanted() else { return }
                switch result {
                case .success(let value): handler(value)
                case .failure(let error): NSAlert(error: error).runModal()
                }
            }
        }
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }

    /// `error` with its text filled in. The system words a file error only
    /// when asked, looking the file up again to name it.
    private nonisolated static func worded(_ error: any Error) -> any Error {
        let error = error as NSError
        var info: [String: Any] = [NSLocalizedDescriptionKey: error.localizedDescription]
        info[NSLocalizedRecoverySuggestionErrorKey] = error.localizedRecoverySuggestion
        return NSError(domain: error.domain, code: error.code, userInfo: info)
    }

    /// Exports, saving the file where the user picks, or shows why it couldn't.
    static func export() {
        do { save(try ConfigurationImport.export()) } catch { NSAlert(error: error).runModal() }
    }
}
