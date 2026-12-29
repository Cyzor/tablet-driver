// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 MockTab contributors
// SPDX-License-Identifier: GPL-3.0-or-later

// Each pen owns its pen-feel values. The real `ToolSettings` reads the
// arrangement's chain: the profile's app override, the tablet's app
// override, the profile, then the tablet, with a serial pen's own value
// first within each. Edits land in the most specific layer of the
// arrangement, inside the pen's own for a serial pen, and say where.
// `TabletSettings` sets the arrangement in the app; here it's set by hand,
// the way `configureToolLayers` does.

import Foundation

let ud = UserDefaults.standard
let domain = ProcessInfo.processInfo.processName
ud.removePersistentDomain(forName: domain)

let device = "device-0x0358."
let p = UUID()
let app = "com.example.paint"
let profile = Arrangement.profilePrefix(tablet: device, id: p)
let override = Arrangement.overridePrefix(in: device, app: app)
let profileOverride = Arrangement.overridePrefix(in: profile, app: app)
func pen(_ id: String, in layer: String = device) -> String { Arrangement.penPrefix(in: layer, pen: id) }

func store(_ curve: BezierCurve, at prefix: String) {
    ud.set(try! JSONEncoder().encode(curve), forKey: prefix + "pressureCurve")
}
func stored(at prefix: String) -> BezierCurve? {
    ud.data(forKey: prefix + "pressureCurve").flatMap { try? JSONDecoder().decode(BezierCurve.self, from: $0) }
}

MainActor.assumeIsolated {
    @MainActor func serialPen(_ id: String) -> ToolSettings {
        ToolSettings(prefix: pen(id), fallbackPrefix: device, toolID: id)
    }
    @MainActor func genericPen() -> ToolSettings { ToolSettings(prefix: device, toolID: "stylus") }

    var writes: [String] = []
    @MainActor func arrange(_ tool: ToolSettings, profile id: UUID? = nil, app: String? = nil) {
        tool.arrangement = Arrangement(tablet: device, profile: id, app: app)
        tool.onWritten = { key, layer, _ in writes.append(layer + key) }
        tool.reload()
    }

    // 1. No profile, no override: each serial pen keeps its own curve, and
    //    a reload doesn't spread one pen's curve to the other.
    store(.soft, at: pen("0xA"))
    store(.firm, at: pen("0xB"))
    let a = serialPen("0xA"), b = serialPen("0xB")
    arrange(a); arrange(b)
    expectEqual(a.pressureCurve, .soft, "pen A keeps its own curve")
    expectEqual(b.pressureCurve, .firm, "pen B keeps its own curve")
    a.reload(); b.reload()
    expectEqual(a.pressureCurve, .soft, "pen A after reload")
    expectEqual(b.pressureCurve, .firm, "pen B after reload")

    // 2. A profile that stores nothing reads the tablet's values.
    let c = serialPen("0xC"), generic = genericPen()
    store(.soft, at: device)
    for t in [a, b, c, generic] { arrange(t, profile: p) }
    expectEqual(a.pressureCurve, .soft, "empty profile: pen A's own")
    expectEqual(b.pressureCurve, .firm, "empty profile: pen B's own")
    expectEqual(c.pressureCurve, .soft, "empty profile: pen C takes the tablet's")

    // 3. A profile's value for any pen beats what the tablet stores, a pen's
    //    own included; the profile's value for one pen beats both.
    store(.linear, at: profile)
    store(.firm, at: pen("0xA", in: profile))
    for t in [a, b, c, generic] { arrange(t, profile: p) }
    expectEqual(a.pressureCurve, .firm, "profile's own for pen A comes first")
    expectEqual(b.pressureCurve, .linear, "profile beats pen B's own on the tablet")
    expectEqual(c.pressureCurve, .linear, "pen with no own curve takes the profile's")
    expectEqual(generic.pressureCurve, .linear, "generic pen takes the profile's")
    expectEqual(generic.valueSource("pressureCurve"), .builtIn, "valueSource reads string keys only")

    // 4. Edits with the profile active stay in it: a serial pen's inside its
    //    own layer there, the generic pen's in the profile itself.
    writes.removeAll()
    b.pressureCurve = .soft
    expectEqual(stored(at: pen("0xB", in: profile)), .soft, "serial pen edit goes to its layer in the profile")
    expectEqual(stored(at: pen("0xB")), .firm, "and leaves its tablet value alone")
    generic.pressureCurve = .firm
    expectEqual(stored(at: profile), .firm, "generic pen edit goes to the profile")
    expectEqual(stored(at: device), .soft, "and leaves the tablet alone")
    expectEqual(writes, [pen("0xB", in: profile) + "pressureCurve", profile + "pressureCurve"], "writes say where")

    // 5. No profile: edits go to the tablet, a serial pen's to its own layer.
    arrange(generic); arrange(c)
    generic.pressureCurve = .linear
    c.smoothingStrength = 0.2
    expectEqual(stored(at: device), .linear, "generic pen edit without a profile goes to the tablet")
    expectClose(ud.double(forKey: pen("0xC") + "smoothingStrength"), 0.2, 1e-9, "serial pen edit goes to its own")

    // 6. An app override beats the profile and the tablet, and edits go to
    //    the arrangement's override: the tablet's without a profile, the
    //    profile's under one.
    store(.soft, at: override)
    for t in [a, b] { arrange(t, app: app) }
    expectEqual(a.pressureCurve, .soft, "override beats pen A's own")
    b.smoothingStrength = 0.4
    expectClose(ud.double(forKey: pen("0xB", in: override) + "smoothingStrength"), 0.4, 1e-9,
                "pen edit under an override goes to its layer there")
    expect(ud.object(forKey: pen("0xB") + "smoothingStrength") == nil, "and not to the pen's own")
    for t in [a, b] { arrange(t, profile: p, app: app) }
    expectEqual(a.pressureCurve, .soft, "the tablet's override beats the profile")
    b.smoothingStrength = 0.6
    expectClose(ud.double(forKey: pen("0xB", in: profileOverride) + "smoothingStrength"), 0.6, 1e-9,
                "under a profile, the edit goes to the profile's override")
    expectClose(ud.double(forKey: pen("0xB", in: override) + "smoothingStrength"), 0.4, 1e-9,
                "and leaves the tablet's override alone")

    // 7. Leaving the override: each pen's own value is back.
    for t in [a, b] { arrange(t) }
    expectEqual(a.pressureCurve, .soft, "pen A's own after the override")
    expectEqual(b.pressureCurve, .firm, "pen B's own after the override")
    expectClose(b.smoothingStrength, 0, 1e-9, "override smoothing doesn't stick to pen B")

    // 8. No layer holds a curve: back to linear, not the last one shown.
    ud.removeObject(forKey: pen("0xC") + "pressureCurve")
    ud.removeObject(forKey: device + "pressureCurve")
    arrange(c)
    expectEqual(c.pressureCurve, .linear, "no stored curve resets to linear")

    // 9. Bindings use the same chain, and valueSource names the layer.
    ud.set("{\"kind\":\"rightClick\"}", forKey: profile + "penButton1Binding")
    ud.set("{\"kind\":\"middleClick\"}", forKey: pen("0xA") + "penButton1Binding")
    arrange(a)
    expectEqual(a.valueSource("penButton1Binding"), .pen, "pen's own binding")
    for t in [a, c, generic] { arrange(t, profile: p) }
    expectEqual(a.valueSource("penButton1Binding"), .profile, "the profile's binding beats the pen's own on the tablet")
    expectEqual(c.valueSource("penButton1Binding"), .profile, "pen with none reads the profile")
    expectEqual(generic.valueSource("penButton1Binding"), .profile, "generic pen reads the profile")
    arrange(a, profile: p, app: app)
    ud.set("{\"kind\":\"none\"}", forKey: override + "penButton1Binding")
    expectEqual(a.valueSource("penButton1Binding"), .appOverride, "override binding wins")
    arrange(generic)
    expectEqual(generic.valueSource("penButton1Binding"), .builtIn, "no layer: built-in")

    // 10. Loading doesn't write: a reload leaves storage alone.
    let before = ud.dictionaryRepresentation().filter { $0.key.hasPrefix(device) }.count
    for t in [a, b, c, generic] { arrange(t, profile: p, app: app) }
    let after = ud.dictionaryRepresentation().filter { $0.key.hasPrefix(device) }.count
    expectEqual(after, before, "reloading writes nothing")

    // Reset clears the stored button actions, so a mouse and a pen sharing
    // the tablet's layer each fall back to their own, and Undo puts back
    // exactly what was stored.
    ud.removePersistentDomain(forName: domain)
    let mouse = ToolSettings(prefix: device, isMouse: true, toolID: "mouse")
    arrange(mouse)
    mouse.penButton1Binding = .middleClick
    let actions = mouse.storedBindings
    mouse.storedBindings = .init()
    expect(mouse.penButton1Binding == .leftClick && mouse.penButton3Binding == .middleClick, "a cleared mouse has its own actions")
    let penAfterMouse = serialPen("0xD")
    arrange(penAfterMouse)
    expect(penAfterMouse.penButton1Binding == .rightClick && penAfterMouse.penButton2Binding == .middleClick
        && penAfterMouse.penButton3Binding == .none, "a mouse's reset leaves the pen its own actions")
    mouse.storedBindings = actions
    expect(mouse.penButton1Binding == .middleClick, "undoing a reset restores the stored action")

    // A mouse's buttons are its own: what older builds stored for every pen
    // doesn't reach them, on the tablet or in a profile or app.
    do {
        let shared = ButtonBinding.scrollDrag.encoded
        for layer in [device, profile, override] {
            for n in 1...3 { ud.set(shared, forKey: layer + "penButton\(n)Binding") }
        }
        let puck = ToolSettings(prefix: pen("0xF"), fallbackPrefix: device, isMouse: true, toolID: "0xF")
        for m in [puck, mouse] {
            let id = m.toolID!
            m.storedBindings = .init()
            arrange(m, profile: p, app: app)
            expect(m.penButton1Binding == .leftClick && m.penButton2Binding == .rightClick
                && m.penButton3Binding == .middleClick, "\(id): pens' actions don't reach it")
            m.penButton3Binding = .none
            expect(ud.string(forKey: pen(id, in: profileOverride) + "penButton3Binding") != nil, "\(id): an edit goes to its own")
            expect(ud.string(forKey: profileOverride + "penButton3Binding") == nil, "\(id): and not to the pens'")
            arrange(m, profile: p, app: app)
            expect(m.penButton3Binding == .none && m.valueSource("penButton3Binding") == .appOverride, "\(id): and it persists")
            arrange(m)
            expect(m.penButton3Binding == .middleClick, "\(id): only in that app")
        }
        let plain = serialPen("0xD2")
        arrange(plain)
        expect(plain.penButton2Binding == .scrollDrag, "a pen still reads the shared actions")
        for layer in [device, profile, override] {
            for n in 1...3 { ud.removeObject(forKey: layer + "penButton\(n)Binding") }
        }
    }

    // A mouse starts relative even where the pens are set to absolute, and
    // each mouse keeps its own mode and speed.
    do {
        ud.set(false, forKey: device + "relativeCursorMovement")
        let puck = ToolSettings(
            prefix: device + "tool-0xF.", fallbackPrefix: device, isMouse: true, toolID: "0xF")
        arrange(puck)
        expect(puck.mouseRelativeMovement && puck.mouseSpeed == 1, "a mouse starts relative, at normal speed")
        puck.mouseRelativeMovement = false
        puck.mouseSpeed = 2
        arrange(puck)
        expect(!puck.mouseRelativeMovement && puck.mouseSpeed == 2, "a mouse's choices persist")
        arrange(mouse)
        expect(mouse.mouseRelativeMovement && mouse.mouseSpeed == 1, "another mouse keeps its own")
        ud.set(99.0, forKey: device + "tool-0xF.mouseSpeed")
        arrange(puck)
        expect(puck.mouseSpeed == 4, "speed stays in range")
    }

    // Pressure below the click threshold is no contact; the rest stretches to
    // the full range.
    do {
        let pen = serialPen("0xE")
        pen.pressureCurve = .linear
        pen.pressureThreshold = 0
        let plain = pen.pressureLUT
        expect(plain.count == 256 && plain[0] == 0 && abs(plain[255] - 1) < 1e-6 && abs(plain[128] - 128.0 / 255) < 0.01,
               "a linear curve passes pressure through")
        pen.pressureThreshold = 0.2
        let raised = pen.pressureLUT
        expect(raised[51] == 0 && raised[52] > 0 && raised[52] < 0.02, "contact starts at the threshold: \(raised[51]), \(raised[52])")
        expect(abs(raised[255] - 1) < 1e-6 && abs(raised[153] - 0.5) < 0.01, "the rest covers the full range: \(raised[153])")
    }
}

ud.removePersistentDomain(forName: domain)
finish()
