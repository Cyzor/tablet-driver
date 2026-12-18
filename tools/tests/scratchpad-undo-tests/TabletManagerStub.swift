// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 Jay Petronis (Cyzor)
// SPDX-License-Identifier: GPL-3.0-or-later

// The slice of TabletManager that ScratchpadCanvas reads to tell ink from
// eraser. No active tablet here, so every stroke is ink.

@MainActor final class TabletManager {
    struct Injector { var eraserForMain = false }
    struct Point { var eraser = false }
    struct Buttons { var eraserDown = false }

    final class Context {
        var injector = Injector()
        var activeToolID: String?
        var livePoint: Point?
        var liveButtons = Buttons()
    }

    var activeContext: Context?
}
