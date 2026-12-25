// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import OSLog

private let logger = Logger(subsystem: "com.cyzor.mocktab", category: "capture")

/// Bundles one session's outputs into a single file to hand over.
///
/// Asking a user to find and attach two files is where submissions lose half
/// their content. Zipped rather than merged into one JSON: the log's value is
/// that it's plain aligned text, which a JSON string would escape away.
///
/// Uses `/usr/bin/ditto` — the app is unsandboxed and dependency-free, and a
/// package for one zip call would be the wrong trade.
enum DiagnosticPackage {

    /// Build a zip beside `summaryURL` holding it, the raw log if any, the
    /// recent activity if any, and a README. Nil if it couldn't be written — the caller then keeps its loose
    /// files, since a failed zip must never mean a lost capture.
    static func build(
        summaryURL: URL, rawLogURL: URL?, recentText: String? = nil, duringText: String? = nil,
        productID: String, date: Date = Date())
        -> URL?
    {
        let stem = "mocktab-diagnostics-\(productID)-\(DateStamp.compact(date))"
        let destination = summaryURL.deletingLastPathComponent()
            .appendingPathComponent("\(stem).zip")

        // Staged so `--keepParent` expands to one folder rather than
        // scattering files where the user unzips.
        let staging = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent(stem, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: staging) }

        do {
            try FileManager.default.createDirectory(
                at: staging, withIntermediateDirectories: true)
            try FileManager.default.copyItem(
                at: summaryURL, to: staging.appendingPathComponent("summary.json"))
            // Without access to the Desktop, there's a place for it but no file.
            let hasRawLog = rawLogURL.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
            if let rawLogURL, hasRawLog {
                try FileManager.default.copyItem(
                    at: rawLogURL, to: staging.appendingPathComponent("full-log.txt"))
            }
            if let recentText {
                try recentText.write(
                    to: staging.appendingPathComponent("recent.txt"), atomically: true, encoding: .utf8)
            }
            if let duringText {
                try duringText.write(
                    to: staging.appendingPathComponent("during.txt"), atomically: true, encoding: .utf8)
            }
            try readme(hasRawLog: hasRawLog, hasRecent: recentText != nil, hasDuring: duringText != nil,
                       date: date)
                .write(
                    to: staging.appendingPathComponent("README.txt"), atomically: true,
                    encoding: .utf8)
        } catch {
            logger.error("diagnostic package staging failed — \(error.localizedDescription, privacy: .public)")
            return nil
        }

        stripExtendedAttributes(in: staging)

        guard runDitto(from: staging, to: destination) else { return nil }
        return destination
    }

    /// Remove extended attributes from the staged copies so the archive holds
    /// only the files themselves.
    ///
    /// `ditto` writes an AppleDouble `._name` sidecar for every file carrying
    /// xattrs, and `copyItem` brings them along — a file Finder has touched
    /// picks up `kMDItemWhereFroms` or a quarantine flag. One attribute is
    /// enough to produce a sidecar. Nothing in these text and JSON resource
    /// forks is worth shipping.
    ///
    /// Staging copies only, never the user's files. Best-effort: failing here
    /// costs cosmetics, not the capture. `runDitto` is what actually
    /// guarantees no sidecars; this keeps the staged files clean besides.
    private static func stripExtendedAttributes(in directory: URL) {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil)
        else { return }
        for url in entries {
            url.withUnsafeFileSystemRepresentation { path in
                guard let path else { return }
                // Size the name buffer from the actual list, then remove each.
                let length = listxattr(path, nil, 0, 0)
                guard length > 0 else { return }
                var names = [CChar](repeating: 0, count: length)
                guard listxattr(path, &names, length, 0) == length else { return }
                // The list is a flat run of NUL-terminated names.
                var start = 0
                for i in 0..<length where names[i] == 0 {
                    if i > start {
                        names.withUnsafeBufferPointer { buffer in
                            _ = removexattr(path, buffer.baseAddress! + start, 0)
                        }
                    }
                    start = i + 1
                }
            }
        }
    }

    /// Without `--sequesterRsrc`, which is what *creates* the `__MACOSX/._*`
    /// entries rather than suppressing them — confirmed on a real archive,
    /// three phantom files for three real ones.
    ///
    /// `--noextattr`/`--norsrc` because stripping the staged copies is not
    /// enough on its own: a submitted archive built by the signed app still
    /// carried a `._` sidecar per file, each holding only
    /// `com.apple.provenance`, which the system applies to files the app
    /// writes. Telling `ditto` not to serialize attributes does not depend on
    /// winning that race.
    private static func runDitto(from source: URL, to destination: URL) -> Bool {
        try? FileManager.default.removeItem(at: destination)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = [
            "-c", "-k", "--norsrc", "--noextattr", "--keepParent",
            source.path, destination.path,
        ]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            logger.error("ditto failed to launch — \(error.localizedDescription, privacy: .public)")
            return false
        }
        guard process.terminationStatus == 0 else {
            logger.error("ditto exited \(process.terminationStatus, privacy: .public)")
            return false
        }
        return true
    }

    /// Plain-text note, first thing anyone sees on unzip.
    ///
    /// The hardware lines match `HardwareSurveyProbe`'s scope. The
    /// no-keystrokes claim holds by construction: keyboards and
    /// Consumer-page devices are excluded by top-level usage in both sweeps
    /// (`CaptureGuideView.isTextEntryDevice`,
    /// `DiagnosticSession.knownVendorDevices`). Change that filtering and
    /// this text must change too.
    static func readme(hasRawLog: Bool, hasRecent: Bool = false, hasDuring: Bool = false, date: Date = Date()) -> String {
        var lines = [
            "MockTab diagnostics",
            "",
            "summary.json   What your tablet reported, and statistics about it.",
        ]
        if hasRawLog {
            lines.append("full-log.txt   Every report received, as plain text.")
        }
        if hasRecent {
            lines.append(contentsOf: [
                "recent.txt     The last few minutes of tablet activity before this collection began,",
                "               with how busy the Mac was and when the mouse or keyboard was used.",
            ])
        }
        if hasDuring {
            lines.append("during.txt     The same, for the collection itself.")
        }
        lines.append(contentsOf: [
            "",
            "This contains tablet, pen, and button activity, plus the model and",
            "settings of your external displays and of USB devices sharing a hub",
            "with the tablet. No keystrokes, no personal files, no screen",
            "contents, and no names of apps that aren't part of macOS, other",
            "than tablet drivers and Wacom helpers found running.",
            "Everything here is readable text — open it and look before you",
            "send it.",
            "",
            "MockTab MockTap Metrics",
            DateStamp.day(date),
            "",
        ])
        return lines.joined(separator: "\n")
    }
}
