// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 MockTab contributors
// SPDX-License-Identifier: GPL-3.0-or-later

// A replugged tablet gets a new interface, often at the freed one's address.
// The recording must give it its own number and name, not the old one's.
// `RecorderDeviceIndex.swift` is compiled into this bundle.

import Testing

private final class Interface {}

@Test func knownInterfaceKeepsItsNumber() {
    var index = RecorderDeviceIndex()
    let a = Interface(), b = Interface()
    index.set(0, for: a)
    index.set(1, for: b)
    #expect(index.index(of: a) == 0)
    #expect(index.index(of: b) == 1)
    #expect(index.index(of: Interface()) == nil)
}

@Test func freedInterfaceLeavesNoNumberAtItsAddress() {
    var index = RecorderDeviceIndex()
    var old: Interface? = Interface()
    let address = ObjectIdentifier(old!)
    index.set(0, for: old!)
    old = nil
    // The allocator usually hands the freed block to the next object of the
    // same size; keep the strays alive so each try gets a fresh block.
    var strays: [Interface] = []
    var reused = false
    for _ in 0..<10_000 {
        let next = Interface()
        if ObjectIdentifier(next) == address {
            reused = true
            #expect(index.index(of: next) == nil)
            index.set(1, for: next)
            #expect(index.index(of: next) == 1)
            break
        }
        strays.append(next)
    }
    // Reuse depends on the allocator and on which CPU the test runs, so a
    // run without it counts as untested, not failed.
    withKnownIssue("no allocation reused the freed address, so the case went untested", isIntermittent: true) {
        #expect(reused)
    }
}
