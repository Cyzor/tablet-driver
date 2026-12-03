// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: GPL-3.0-or-later
//
// Replays recorded tablet traffic through a TabletSession, as the driver
// runs it, and prints what the session makes of every report: which tablet
// each interface joins, and the events each report decodes to. run.sh
// builds this against two TabletKit revisions and compares the output, so a
// change shows exactly which recorded reports it decodes differently.
//
// Inputs, by extension:
//   .zip     a MockTab capture: summary.json for the interfaces, and the
//            verbatim lines of full-log.txt for reports. The log collapses
//            steady runs, so transitions, tool changes, and buttons replay.
//   .jsonl   a MockTab report trace.
//   .hid     an hid-recorder file, each device one interface.
//
// Setup steps that wait run on the main queue, which this never spins, so
// both builds replay the same reports in the same state.

import Foundation
import TabletKit

// MARK: - Output

var output = ""
func emit(_ line: String) {
    output += line
    output += "\n"
    if output.utf8.count > 1 << 16 { flush() }
}
func flush() {
    FileHandle.standardOutput.write(Data(output.utf8))
    output = ""
}

func hex(_ bytes: [UInt8]) -> String {
    bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
}

func pid(_ value: Int) -> String { String(format: "0x%04X", value) }

// MARK: - Session delegate

/// Collects what the session reports while one recorded event plays.
final class Listener: TabletSessionDelegate, TabletInputSink, @unchecked Sendable {
    var notes: [String] = []
    var batch: [TabletEvent] = []

    func session(_ session: TabletSession, didAttach transport: TabletTransport, to tablet: ConnectedTablet) {
        notes.append("attach \(pid(transport.rawProductID)) to \(pid(tablet.productID))")
    }
    func session(_ session: TabletSession, didDetach transport: TabletTransport, from tablet: ConnectedTablet) {
        notes.append("detach \(pid(transport.rawProductID))")
    }
    func session(_ session: TabletSession, didRegroup transport: TabletTransport,
                 from old: ConnectedTablet, to new: ConnectedTablet) {
        notes.append("regroup \(pid(transport.rawProductID)) from \(pid(old.productID)) to \(pid(new.productID))")
    }
    func session(_ session: TabletSession, didFindUnclaimed interface: any HIDInterface, as kind: UnclaimedKind) {
        notes.append("unclaimed \(pid(interface.productID)) as \(kind)")
    }
    func session(_ session: TabletSession, inputSinkFor transport: TabletTransport) -> any TabletInputSink { self }
    func didDecode(_ events: [TabletEvent], from report: HIDReport, on interface: any HIDInterface,
                   at receivedNs: UInt64) {
        batch += events
    }
}

// MARK: - Inputs

enum InputError: Error, CustomStringConvertible {
    case unreadable(String)
    var description: String {
        switch self { case .unreadable(let why): why }
    }
}

func unzip(_ arguments: [String]) -> Data? {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
    process.arguments = arguments
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    guard (try? process.run()) != nil else { return nil }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return process.terminationStatus == 0 ? data : nil
}

/// Every capture in a zip; some zips hold several.
func captures(inZip path: String) throws -> [(name: String, recording: ReplayRecording)] {
    guard let listing = unzip(["-Z1", path]) else { throw InputError.unreadable("not a zip") }
    let members = String(decoding: listing, as: UTF8.self).split(separator: "\n").map(String.init)
    var found: [(String, ReplayRecording)] = []
    for summaryPath in members where summaryPath.hasSuffix("summary.json")
        && !summaryPath.split(separator: "/").last!.hasPrefix("._") {
        let folder = summaryPath.dropLast("summary.json".count)
        guard let summary = unzip(["-p", path, summaryPath]) else { continue }
        let log = unzip(["-p", path, folder + "full-log.txt"]).map { String(decoding: $0, as: UTF8.self) }
        let name = folder.isEmpty ? "" : String(folder.dropLast())
        found.append((name, try ReplayRecording(captureSummary: summary, log: log)))
    }
    guard !found.isEmpty else { throw InputError.unreadable("no summary.json") }
    return found
}

/// An hid-recorder file. Each `D:` device is an interface; its usage page
/// and usage come from the descriptor's first collection.
func recording(fromHID text: String) -> ReplayRecording {
    var interfaces: [ReplayRecording.Interface] = []
    var events: [ReplayRecording.Event] = []
    var index: [Int: Int] = [:]
    var device = 0
    func current() -> Int {
        if let at = index[device] { return at }
        index[device] = interfaces.count
        interfaces.append(ReplayRecording.Interface())
        return interfaces.count - 1
    }
    for line in text.split(separator: "\n") {
        let fields = line.split(separator: " ")
        guard let tag = fields.first else { continue }
        if tag.hasPrefix("D:") {
            device = Int(tag.count > 2 ? tag.dropFirst(2) : fields.dropFirst().first ?? "") ?? 0
            continue
        }
        switch tag {
        case "N:":
            interfaces[current()].productName = fields.dropFirst().joined(separator: " ")
        case "I:" where fields.count >= 4:
            let at = current()
            interfaces[at].transport = fields[1] == "5" ? "Bluetooth" : "USB"
            interfaces[at].vendorID = Int(fields[2], radix: 16) ?? 0
            interfaces[at].productID = Int(fields[3], radix: 16) ?? 0
        case "R:":
            let bytes = fields.dropFirst(2).compactMap { UInt8($0, radix: 16) }
            let at = current()
            interfaces[at].reportDescriptor = bytes
            (interfaces[at].usagePage, interfaces[at].usage) = firstUsage(bytes)
        case "E:" where fields.count >= 3:
            let bytes = fields.dropFirst(3).compactMap { UInt8($0, radix: 16) }
            let seconds = Double(fields[1]) ?? 0
            events.append(.report(interface: current(), bytes: bytes, ns: UInt64(seconds * 1e9), decoded: nil))
        default:
            continue
        }
    }
    return ReplayRecording(interfaces: interfaces, events: interfaces.indices.map { .attach($0) } + events)
}

/// The usage page and usage that open a descriptor's first collection.
func firstUsage(_ descriptor: [UInt8]) -> (page: Int, usage: Int) {
    var page = 0, usage = 0, i = 0
    while i < descriptor.count {
        let prefix = descriptor[i]
        let size = [0, 1, 2, 4][Int(prefix & 0x03)]
        guard i + size < descriptor.count else { break }
        var value = 0
        for k in 0..<size { value |= Int(descriptor[i + 1 + k]) << (8 * k) }
        switch prefix & 0xFC {
        case 0x04: page = value
        case 0x08: usage = value
        case 0xA0: return (page, usage)
        default: break
        }
        i += 1 + size
    }
    return (page, usage)
}

// MARK: - Replay

@MainActor
func replay(_ recording: ReplayRecording, label: String) {
    let backend = ReplayBackend(recording)
    let listener = Listener()
    let session = TabletSession(backend: backend, delegate: listener)
    session.start()
    emit("== \(label)")
    for note in listener.notes { emit("   \(note)") }
    listener.notes = []
    var reports = 0, decoded = 0
    for (n, event) in recording.events.enumerated() {
        listener.batch = []
        backend.play(through: n + 1)
        for note in listener.notes { emit("   \(note)") }
        listener.notes = []
        guard case .report(let i, let bytes, _, _) = event else { continue }
        reports += 1
        if !listener.batch.isEmpty { decoded += 1 }
        let iface = recording.interfaces[i]
        let events = listener.batch.map { String(describing: $0) }.joined(separator: " | ")
        emit("#\(n) \(pid(iface.productID)) \(hex(bytes)) -> \(events.isEmpty ? "nothing" : events)")
    }
    session.stop()
    emit("   \(reports) reports, \(decoded) decoded to events")
}

let paths = CommandLine.arguments.dropFirst()
if paths.isEmpty {
    fputs("Usage: replay-diff-replay file.zip|file.jsonl|file.hid...\n", stderr)
    exit(2)
}
// Top-level code runs on the main thread; the session expects its actor.
MainActor.assumeIsolated {
    for path in paths {
        let name = (path as NSString).lastPathComponent
        do {
            switch (path as NSString).pathExtension.lowercased() {
            case "zip":
                for (folder, recording) in try captures(inZip: path) {
                    replay(recording, label: folder.isEmpty ? name : "\(name) \(folder)")
                }
            case "jsonl":
                replay(try ReplayRecording(trace: String(contentsOfFile: path, encoding: .utf8)), label: name)
            case "hid":
                replay(recording(fromHID: try String(contentsOfFile: path, encoding: .utf8)), label: name)
            default:
                emit("== \(name): skipped, not .zip, .jsonl, or .hid")
            }
        } catch {
            emit("== \(name): skipped, \(error)")
        }
    }
}
flush()
