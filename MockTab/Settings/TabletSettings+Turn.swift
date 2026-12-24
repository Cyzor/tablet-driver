// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

// Turning the tablet: when its orientation changes, its saved assignments move
// with it in every layer that stores them, so each place keeps its action.
// Saved assignments still name physical controls; only which control holds
// each one changes.
extension TabletSettings {

    /// Turns the tablet to `orientation`, moving its saved assignments with
    /// it. `carry` says what a turn between two orientations moves. One undo
    /// step reverts the orientation and the assignments together.
    func turn(to orientation: TabletOrientation, undoName: String = String(localized: "Orientation"),
              carry: (TabletOrientation, TabletOrientation) -> TurnCarry) {
        guard orientation != tabletOrientation else { return }
        let before = turnSnapshot()
        let turned = carry(tabletOrientation, orientation)
        tabletOrientation = orientation
        writeTurned(turned)
        reloadAll()
        recordTurn(undoName, from: before, to: turnSnapshot())
    }

    /// Moves the assignments as `carry` would without turning the tablet:
    /// for a setup a turn didn't carry, or one whose keys should stay put.
    /// Edits the settings the pane shows, like any other edit there. Doing
    /// it twice puts everything back.
    func turnAssignmentsAround(_ carry: TurnCarry) {
        var unreadable: Set<String> = []
        let old = turnAssignments(in: liveArrangement, unreadable: &unreadable)
        let new = carry.carried(old)
        guard new != old else { return }
        let before = turnSnapshot()
        func changed<Value: Equatable>(_ field: KeyPath<TurnAssignments, Value>, _ key: String) -> Bool {
            new[keyPath: field] != old[keyPath: field] && !unreadable.contains(key)
        }
        if changed(\.expressKeys, "expressKeyBindings") { expressKeyBindings = new.expressKeys }
        if changed(\.bezelButtons, "bezelButtonBindings") { bezelButtonBindings = new.bezelButtons }
        if changed(\.center, "touchRingButtonBinding") { touchRingButtonBinding = new.center }
        if changed(\.center2, "touchRingButtonBinding2") { touchRingButtonBinding2 = new.center2 }
        if changed(\.sharedSlots, "touchRingSlotsJSON") { touchRingSlots = new.sharedSlots }
        if changed(\.rotaries, "rotariesJSON"), let controls = new.rotaries {
            rotaries = RotarySet(controls: controls, controlsAreIndependent: rotaries.controlsAreIndependent)
        }
        if changed(\.activeSlot, "touchRingActiveSlotIndex") { touchRingActiveSlotIndex = new.activeSlot }
        if changed(\.activeSlot2, "touchRingActiveSlotIndex2") { touchRingActiveSlotIndex2 = new.activeSlot2 }
        if changed(\.reverseDirection, "reverseRingDirection") { reverseRingDirection = new.reverseDirection }
        recordTurn(TurnCarry.turnAroundTitle, from: before, to: turnSnapshot())
    }

    /// The Buttons pane's shipped assignments, placed as if the tablet had
    /// been turned from Landscape by `carry`. Pen display buttons are left out:
    /// a reset clears them, so each model falls back to its own.
    func defaultAssignments(expressKeys: [ButtonBinding], carry: TurnCarry) -> TurnAssignments {
        var new = carry.carried(TurnAssignments(
            expressKeys: expressKeys, bezelButtons: [],
            center: ButtonBinding(kind: .ringCycle), center2: ButtonBinding(kind: .ringCycle2),
            sharedSlots: ControlSlot.defaults, activeSlot: 0, activeSlot2: 0,
            rotaries: rotaries.resetToDefaults(slots: defaultRingSlots).controls, reverseDirection: false))
        // A turn leaves these alone where the controls share their modes.
        if !controlsAreIndependent { new.rotaries = rotaries.resetToDefaults(slots: defaultRingSlots).controls }
        return new
    }

    // MARK: - Layers

    /// Every layer of this tablet that stores an assignment a turn moves,
    /// and the tablet itself: as arrangements whose `writeLayer` is that layer.
    var turnLayers: [Arrangement] {
        var layers: Set<String> = [devicePrefix]
        for key in ud.dictionaryRepresentation().keys where key.hasPrefix(devicePrefix) {
            for name in Self.turnKeys where key.hasSuffix(name) {
                let layer = String(key.dropLast(name.count))
                if layer.hasSuffix(".") { layers.insert(layer) }
            }
        }
        return layers.sorted().compactMap(arrangement(ofLayer:))
    }

    /// The arrangement whose most specific layer is `layer`, or nil for a
    /// layer that isn't one: a pen's, or a profile no longer listed.
    func arrangement(ofLayer layer: String) -> Arrangement? {
        guard layer.hasPrefix(devicePrefix) else { return nil }
        var rest = Substring(layer.dropFirst(devicePrefix.count))
        var profile: UUID?
        if rest.hasPrefix("preset-") {
            let id = rest.dropFirst("preset-".count).prefix { $0 != "." }
            guard let uuid = UUID(uuidString: String(id)), profiles.contains(where: { $0.id == uuid }) else { return nil }
            profile = uuid
            rest = rest.dropFirst("preset-".count + id.count + 1)
        }
        if rest.isEmpty { return Arrangement(tablet: devicePrefix, profile: profile) }
        guard rest.hasPrefix("appOverride-"), rest.hasSuffix("."), !rest.contains(".tool-") else { return nil }
        let app = rest.dropFirst("appOverride-".count).dropLast()
        return app.isEmpty ? nil : Arrangement(tablet: devicePrefix, profile: profile, app: String(app))
    }

    /// The assignments `arrangement` reads, as the loaders read them. Keys
    /// whose saved data this build can't read go in `unreadable` and stay as saved.
    func turnAssignments(in arrangement: Arrangement, unreadable: inout Set<String>) -> TurnAssignments {
        let rules = store.rules
        func prefix(_ key: String) -> String? { rules.layer(for: key, in: arrangement) }
        func string(_ key: String) -> String? { prefix(key).flatMap { ud.string(forKey: $0 + key) } }
        func int(_ key: String) -> Int { prefix(key).map { ud.integer(forKey: $0 + key) } ?? 0 }
        func bindings(_ key: String, count: Int) -> [ButtonBinding] {
            guard let raw = string(key), !raw.isEmpty else { return Array(repeating: .none, count: count) }
            guard let list = raw.data(using: .utf8).flatMap({ try? JSONDecoder().decode([ButtonBinding].self, from: $0) }) else {
                unreadable.insert(key)
                return Array(repeating: .none, count: count)
            }
            return Array((list + Array(repeating: .none, count: count)).prefix(count))
        }

        var slots = ControlSlot.defaults
        if let data = ud.data(forKey: rules.ringSlotsLayer(in: arrangement) + "touchRingSlotsJSON") {
            if let decoded = try? JSONDecoder().decode([ControlSlot].self, from: data) { slots = decoded }
            else { unreadable.insert("touchRingSlotsJSON") }
        }
        let active = int("touchRingActiveSlotIndex")

        var controls: [RotaryConfig]?
        if controlsAreIndependent {
            let (prefix, seeds) = rules.rotariesLayer(in: arrangement, seedsFromShared: rotariesSeedFromSharedModes)
            var set = RotarySet(controls: [RotaryConfig(slots: defaultRingSlots)])
            if let data = ud.data(forKey: prefix + "rotariesJSON") {
                if let stored = try? JSONDecoder().decode(RotarySet.self, from: data) { set = stored }
                else { unreadable.insert("rotariesJSON") }
            } else if seeds {
                set = RotarySet(controls: [RotaryConfig(slots: slots, activeSlotIndex: active)])
            }
            set.resize(to: rotaries.controls.count)
            controls = set.controls
        }

        return TurnAssignments(
            expressKeys: bindings("expressKeyBindings", count: 16),
            bezelButtons: bindings("bezelButtonBindings", count: ControlTarget.bezelSlotCount),
            center: string("touchRingButtonBinding").flatMap(ButtonBinding.decode) ?? ButtonBinding(kind: .ringCycle),
            center2: string("touchRingButtonBinding2").flatMap(ButtonBinding.decode) ?? ButtonBinding(kind: .ringCycle2),
            sharedSlots: slots,
            activeSlot: active,
            activeSlot2: int("touchRingActiveSlotIndex2"),
            rotaries: controls,
            reverseDirection: prefix("reverseRingDirection").map { ud.bool(forKey: $0 + "reverseRingDirection") } ?? false)
    }

    // MARK: - Writing

    /// Rewrites each layer's assignments by the same carry. Every layer is
    /// read before any is written, as it read under the old orientation.
    private func writeTurned(_ carry: TurnCarry) {
        let layers = turnLayers.map { arrangement -> (Arrangement, TurnAssignments, Set<String>) in
            var unreadable: Set<String> = []
            let old = turnAssignments(in: arrangement, unreadable: &unreadable)
            return (arrangement, old, unreadable)
        }
        for (arrangement, old, unreadable) in layers {
            let new = carry.carried(old)
            let layer = arrangement.writeLayer
            let stored = Set(Self.turnKeys.filter { ud.object(forKey: layer + $0) != nil })
            let isTablet = layer == devicePrefix
            let keys = carry.keysToWrite(stored: stored, all: Self.turnKeys, isTablet: isTablet)
                .subtracting(unreadable)
            // A partner the layer didn't store is written even when unchanged,
            // so it no longer reads from a layer beneath that turns.
            func put<Value: Equatable>(_ key: String, _ field: KeyPath<TurnAssignments, Value>, _ encode: (Value) -> Any?) {
                let pins = !isTablet && !stored.contains(key)
                guard keys.contains(key), pins || new[keyPath: field] != old[keyPath: field],
                      let value = encode(new[keyPath: field]) else { return }
                ud.set(value, forKey: layer + key)
            }
            func encodedBindings(_ list: [ButtonBinding]) -> Any? {
                (try? JSONEncoder().encode(list)).flatMap { String(data: $0, encoding: .utf8) }
            }
            put("expressKeyBindings", \.expressKeys, encodedBindings)
            put("bezelButtonBindings", \.bezelButtons, encodedBindings)
            put("touchRingButtonBinding", \.center) { $0.encoded }
            put("touchRingButtonBinding2", \.center2) { $0.encoded }
            put("touchRingSlotsJSON", \.sharedSlots) { try? JSONEncoder().encode($0) }
            put("touchRingActiveSlotIndex", \.activeSlot) { $0 }
            put("touchRingActiveSlotIndex2", \.activeSlot2) { $0 }
            if controlsAreIndependent {
                put("rotariesJSON", \.rotaries) { controls in
                    controls.flatMap { try? JSONEncoder().encode(RotarySet(controls: $0, controlsAreIndependent: true)) }
                }
            }
            put("reverseRingDirection", \.reverseDirection) { $0 }
        }
        refreshHeldKeys()
        saveProfileList()
        saveAppOverrides()
    }

    // MARK: - Undo

    /// Every stored value a turn can write, in every layer, by full key.
    typealias TurnSnapshot = [String: Any]

    private static let turnKeys = [
        "expressKeyBindings", "bezelButtonBindings", "touchRingButtonBinding",
        "touchRingButtonBinding2", "touchRingSlotsJSON", "touchRingActiveSlotIndex", "touchRingActiveSlotIndex2",
        "rotariesJSON", "reverseRingDirection",
    ]

    func turnSnapshot() -> TurnSnapshot {
        var snapshot = storedValues(withPrefix: devicePrefix).filter { entry in
            Self.turnKeys.contains { entry.key.hasSuffix("." + $0) }
        }
        let orientation = devicePrefix + "tabletOrientation"
        snapshot[orientation] = ud.object(forKey: orientation)
        return snapshot
    }

    func restore(_ snapshot: TurnSnapshot) {
        let orientation = devicePrefix + "tabletOrientation"
        for key in turnSnapshot().keys where snapshot[key] == nil { ud.removeObject(forKey: key) }
        if snapshot[orientation] == nil { ud.removeObject(forKey: orientation) }
        for (key, value) in snapshot { ud.set(value, forKey: key) }
        refreshHeldKeys()
        saveProfileList()
        saveAppOverrides()
        reloadAll()
    }

    /// Undo puts every layer back as it was before the turn; redo, after.
    private func recordTurn(_ name: String, from before: TurnSnapshot, to after: TurnSnapshot) {
        record(name, returning: false) { [weak self] in
            self?.restore(before)
            self?.recordTurn(name, from: after, to: before)
        }
    }
}
