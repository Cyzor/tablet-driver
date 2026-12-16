# Architecture

How MockTab turns tablet reports into cursor movement, clicks, and gestures.

## Overview

Every few milliseconds, a tablet sends a small packet of bytes called a report. It says where the pen is, how hard it presses, which buttons are down, and sometimes where fingers touch. MockTab reads each report, works out what it means, and posts matching events to macOS. It posts events rather than presenting a virtual pen; [macOS pen events](Notes/macOS-Pen-Events.md#why-post-events) explains why.

The work splits into two parts:

- **TabletKit** (`TabletKit/`, MPL-2.0) understands the bytes. It holds a decoder for each report format and a registry of known tablets. It's a git submodule with its own repo.
- **The app** (`MockTab/`, GPL-3.0) does everything else: finds tablets, stores settings, posts events, and draws the settings window.

If a change is about what the bytes mean, it goes in TabletKit. If it's about what happens on screen, it goes in the app.

## Two Threads

Pen input never waits on the user interface. Each report goes through `HIDThread`, which runs at the highest priority macOS gives an app and handles the report from start to finish. The main thread runs the settings window and everything else.

Each piece of state belongs to one thread, and only that thread changes it. The other thread sends the work over instead. The pen thread hops to main with `Task { @MainActor in … }`. Main hands work to the pen thread with `HIDThread.shared.perform { … }`. Its closure is `@Sendable`, so it doesn't inherit main's isolation; a closure written in main-actor code and passed straight to `CFRunLoopPerformBlock` does, and Swift 6 traps when it runs on the pen thread. The same goes for any closure the pen thread calls, such as `SessionDriver.Callbacks`.

| State | Belongs to | How the other thread reaches it |
|---|---|---|
| Decoding: decoder state, the report buffer, and Bluetooth batch pacing | Pen thread | It doesn't |
| `InputInjector`: the pen, buttons, modifiers, touch, gestures, and their timers | Pen thread | Main sends a block, as tool changes and app switches do, or reads through the async `HIDThread.value`, as the Info pane and captures do |
| `InjectionSnapshot` | Built on main, read on the pen thread | Main installs each new one with a block, in `observeInjectionSnapshot()` |
| Messages to a tablet: lights, small screens, display controls, and the record of what was last sent | Pen thread decides; each tablet's output queue writes | `DeviceContext.onHIDThread(_:)` |
| `TabletManager`, `DeviceContext`, `TabletSettings`, and `DeviceRegistry` | Main | The pen thread hops with `Task { @MainActor in … }` |
| Connecting and closing devices, init steps, and the hardware serial read | Main starts them; each tablet's output queue does the writes and reads | The pen thread hops to main, as it does to resend init steps |
| Collect Device Data's recorders and probes | Either, behind a lock | Both read and write under the lock |

The compiler checks main's side of the table: those types are `@MainActor`. Debug builds check the pen thread's side: `ThreadContract.expectPenThread()` sits at the start of code the pen thread owns. A call from the wrong thread logs a fault once per call site, and the app carries on. To watch for them:

```
/usr/bin/log stream --predicate 'subsystem == "com.cyzor.mocktab" AND category == "threading"'
```

One known exception remains: messages to a tablet wait for the tablet on the pen thread. A full set of Quick Keys labels can hold up reports from every tablet for tens of milliseconds.

## Following a Pen Report

```
tablet ─► TabletSession ─► TabletInput ─► TransportEventHandler ─► InputInjector ─► macOS
```

1. TabletKit's `TabletSession` owns every connected tablet's interfaces. Each report arrives on `HIDThread` and goes to the tablet's `TabletInput`, which runs the decoder its registry entry names.
2. The decoder returns a list of events: pen positions, a tool coming into range, button presses, and battery level. The session hands them to the app's `TransportEventHandler`, which `TabletManager` set up at connect time.
3. The handler passes each event to its callback, which hands positions to `InputInjector`, making this tablet the active one first if needed. Bluetooth tablets often pack several positions into one report, and `BatchFramePacer` spreads them out so the cursor glides.
4. `InputInjector+PenInjection.swift` smooths pressure, handles range and the eraser, smooths position, handles panning, then handles the tip and buttons. `InputInjector+CGEvents.swift` posts the events. Each movement posts both a tablet event and a mouse event carrying pressure, because drawing apps read one or the other. The pen's state between reports lives in `PenState`, a value type whose methods decide what each report means, such as a range entry, a click, or a release at exit, and return that as a case for the injector to post. `tools/tests/pen-state-tests` checks those decisions without a tablet.

## Following a Settings Change

The settings window edits `TabletSettings` directly. `TabletSettings.persist` saves each change under that tablet's own prefix. `DeviceContext.observeInjectionSnapshot()` then builds a new `InjectionSnapshot`, a frozen copy of everything the pen code reads, for the next report.

A new setting usually touches four things: the property, how it's saved, the snapshot if the pen code needs it, and the pane that shows it.

## Following a Tablet Connecting

macOS presents one tablet as several devices, called interfaces, often one each for the pen, buttons, and touch. `TabletSession` groups them by physical tablet and tells `TabletManager`, its delegate:

1. When a tablet's first interface connects, `session(_:didAttach:to:)` finds or creates its `DeviceContext`, which holds the tablet's settings, injector, and driver.
2. `TabletCallbacks` receives this tablet's pen, button, touch, and battery results, and a `SessionDriver` carries them into the context.
3. Interfaces that join later arrive through `session(_:didAdd:to:)`.
4. A tablet the registry doesn't know connects the same way, with a spec the session guesses from the tablet's own description of its reports. `TabletTransport.guessedAs` says which guess:
   - **An unknown Wacom** gets a family guessed from its report size, read with that family's decoder. Pen reports its description declares are read from the description first.
   - **Another maker's standard pen** is read from its description alone.
   - **A touch-only interface** is watched for capture but moves nothing.

   To try a guess on a tablet the registry knows, run a Debug build after `defaults write com.cyzor.mocktab debugFallbackProductID -int <product ID in decimal>`. Add `debugGenericFallback -bool YES` to read it as another maker's pen. Both last one launch.

   Huion, Gaomon, XP-Pen, UGEE, and Parblo tablets can describe themselves once switched on. Debug builds switch on the brands listed in `defaults write com.cyzor.mocktab enabledTabletBrands -array huion xppen`, which stays until removed. `debugXencelabsAsUGEE -bool YES` reads a Xencelabs tablet the same way, for one launch.
5. `DeviceRegistry` lists the tablet in the Devices pane, and its settings load.

## Following a Touch

Finger contacts reach `InputInjector+Touch.swift`. MockTab ignores touch while the pen is in range, so a resting palm can't move the cursor mid-stroke. Otherwise `TouchStateTracker` works out what the user means: pointing, tapping, scrolling, pinching, or rotating. `MomentumTail` adds the coast after a flick. On pen displays, a finger places the cursor directly, like a touchscreen.

## Telling Tablets Apart

- **The model** is the product ID. A tablet can have different IDs over USB, Bluetooth, and a wireless dongle, so all of them fold into the USB one. Decoders and registry entries work by model.
- **The unit** is a `DeviceInstanceKey`: the model plus the serial number. Settings, windows, and menus work by unit, so two identical tablets keep separate settings.

The first unit of a model saves its settings under `device-0x{PID}.`, and later ones under `device-0x{PID}#{serial}.`, as `DeviceInstanceClaims.swift` decides. Each pen gets its own settings within its tablet's.

A Quick Keys remote pairs with a model, not a unit, because nothing in its reports says which unit it belongs to.

## Collecting Device Data

**Help › Collect Device Data…** records what a tablet sends while the user tries each control. Users report bugs with it, and MockTab learns new tablets from it.

`DiagnosticSession` runs two recorders: `CaptureEngine` summarizes which bytes changed and what they decoded to, and `HIDCapture` logs the raw reports. Smaller probes in `Diagnostics/` add touch behavior, settings, and hardware details. `DiagnosticPackage` zips it all to the Desktop. `CaptureModels.swift` defines the format and the automatic findings that flag likely problems.

## Where Things Live

```
TabletKit/Sources/TabletKit/
  Core/          The values decoders produce
  Decoders/      One file per report format
  Registry/      Known tablets, other makers, pens
  HID/           The pen thread, device access, report-description parsing, and routing
  Session/       Grouping interfaces into tablets, reading and writing them
  Smoothing/     Cursor, pan, and pressure smoothing
  Output/        Data sent to tablets: lights, small screens, display controls

MockTab/
  App/           Startup and windows
  App/Menus/     The menu bar, status item, and Dock menus
  Driver/
    Devices/     Connecting tablets, telling them apart, and following the frontmost app
    Injection/   Turning input into events
    Mapping/     Which part of which screen the tablet covers
  Diagnostics/   Collect Device Data
  Settings/      TabletSettings, ToolSettings, and the values they store
  Figures/       The tablet and pen drawings' layout, without the views
  UI/Panes/      One folder per settings tab
  UI/Shared/     Views more than one pane uses
  Help/          The Help window's text, one file per language
```

[Tablet and pen drawings](Notes/Tablet-and-Pen-Drawings.md) explains how `Figures/` draws every tablet and pen, where their layouts come from, and how to fix one.

Swift extensions can't add stored properties, so a few large classes keep their data in the main file and split their behavior across extensions: `InputInjector` (pen, touch, tablet buttons and dials, and event posting) and `TabletSettings` (saving, profiles, per-app settings).

## Testing

- **TabletKit:** `cd TabletKit && swift test` replays captured reports through each decoder. It finishes in about a second.
- **App:** `tools/tests/run-all-tests.sh` runs standalone checks against the real source files; new tests go there. The older `MockTabTests` target holds a few tests in Swift Testing; ⌘U runs it in Xcode.

CI runs all three.

## Rules to Keep

- **Decoders read nothing from the outside world.** No files, clocks, or shared state. The session passes in everything a decoder needs.
- **Each piece of state belongs to one thread.** The other thread sends work over instead of touching it. See the table in [Two Threads](#two-threads).
- **Writes to a tablet never block input.** The pen thread decides what to send, through `DeviceContext.onHIDThread(_:)`, which owns the record of what was last sent. Init steps at connect start on main. Either way, each tablet's own output queue does the writing, so a slow tablet delays only its own messages.
- **Events post from the pen thread.** macOS allows it, and it saves a delay.

## What macOS Doesn't Promise

MockTab depends on some macOS behavior that no documentation guarantees. When something breaks after a macOS update, check these first. [macOS pen events](Notes/macOS-Pen-Events.md) explains the event fields in detail.

**Posted events**

| MockTab relies on | Where | If it changes |
|---|---|---|
| A sample's subtype decides which tablet fields it holds, so it's set before them | `InputInjector+CGEvents.swift` | Pressure, tilt, or rotation reach apps as zero |
| `maskNonCoalesced` keeps every pen sample | `InputInjector+CGEvents.swift` | Strokes lose detail; brush engines see fewer points |
| Dragging a window by its title bar follows only drags made with `CGEventCreateMouseEvent` | `InputInjector+CGEvents.swift` | Windows stop following the pen when dragged |
| A press numbered from the system's own press count pairs with its drags and release | `InputInjector+CGEvents.swift` | Double-clicks go missing, windows fail to activate, or clicks vanish |
| Setting a scroll's line delta recomputes its point and fixed-point deltas | `InputInjector+CGEvents.swift` | Scrolls jump in coarse steps |
| AppKit keeps a phased scroll on the view its first motion chose, and moves on when a gesture ends | `PanScrollTracker.swift` | Pan View sticks to one column or one axis, as in the Finder's column view |
| macOS moves the pointer to a scroll event's location | `InputInjector+CGEvents.swift` (`panAnchor`) | The pointer drifts away from the Pan View badge |
| Proximity reaches only the frontmost app | `InputInjector+PenInjection.swift`, `AppWatcher.swift` | An app brought forward treats the pen as a mouse until it leaves range |
| Posted scrolls skip the system's natural-scrolling flip | `InputInjector+AuxInput.swift`, `InputInjector+CGEvents.swift` | Rings and dials scroll the wrong way |

**Other apps' settings, read without an API**

| MockTab relies on | Where | If it changes |
|---|---|---|
| Natural scrolling lives in the global key `com.apple.swipescrolldirection` | `InputInjector.swift` | Scroll direction stops following System Settings |
| Pointer size and colors live in `com.apple.universalaccess` | `PanIndicator.swift` | The Pan View badge stops matching a custom pointer |
| The Dock's hiding and position live in `com.apple.dock` | `DisplayMapper.swift` | The edge band for revealing a hidden Dock stops working |

**Permissions**

| MockTab relies on | Where | If it changes |
|---|---|---|
| On macOS 27.3, `AXIsProcessTrusted` also reads true when the grant covers only chosen apps, and `CGPreflightPostEventAccess` keeps its value from launch | `TabletManager.swift` (`accessibilityInEffect`) | The permission banner reports the wrong state |
| On macOS 27.3, the permission alert appears only with the assistive technology entitlement | `TabletManager.swift` (`accessibilityPromptCanAppear`) | Allow opens System Settings when an alert would have worked, or the reverse |
| `tccutil reset` removes a grant that System Settings won't | `PermissionSetup.swift` | Start Over stops working |
| System Settings opens to a page from the anchors `Privacy_Accessibility` and `Privacy_ListenEvent` | `PermissionSetup.swift` | Allow opens the wrong page |

**Private functions found by name at run time**

| MockTab relies on | Where | If it changes |
|---|---|---|
| `IOAVServiceCreateWithService`, `IOAVServiceWriteI2C`, and `IOAVServiceReadI2C` | `DDCLink.swift` | A missing function hides the Cintiq panel controls. A changed signature can crash. |
| `CoreDisplay_DisplayCreateInfoDictionary` | `HardwareSurveyProbe.swift` | Same, but only during Collect Device Data |

**IOKit**

| MockTab relies on | Where | If it changes |
|---|---|---|
| A Bluetooth interface's transport property contains "Bluetooth" | TabletKit's `HID/SessionRouting.swift` | Bluetooth tablets are handled as USB: input pacing, messages to the tablet, and the filter for their extra mouse interface go wrong |
| A seize requested after an open of the same device is ignored, so seizing means closing and opening again | TabletKit's `Session/TabletConnection.swift` | A touch sensor stays shared with macOS, and a resting hand moves the pointer |
| A USB tablet's string descriptors can be read through its USB device | TabletKit's `HID/SwitchOn.swift` | Tablets that report their own size fall back to published figures |

## Where to Start

| To do this | Open this |
|---|---|
| Add a Wacom model in a known format | `WacomDeviceRegistry+Devices.swift` and [`Extending-Support.md`](TabletKit/Extending-Support.md) |
| Add a pen | `ToolCatalog.swift` |
| Add another maker's tablet | `VendorDeviceRegistry.swift` |
| Add a new report format | A decoder in `Decoders/`, plus a `ReportFormat` case and its line in `makeDecoder()` |
| Fix how a tablet is recognized | TabletKit's `HID/InterfaceRouting.swift` and `HID/SessionRouting.swift` |
| Change how the pen behaves | `InputInjector+PenInjection.swift` |
| Change what a tablet button, ring, or dial does | `InputInjector+AuxInput.swift` |
| Change touch gestures | `TouchStateTracker.swift` |
| Change smoothing | TabletKit's `Smoothing/` |
| Change screen mapping | `DisplayMapper.swift` |
| Add a setting | `TabletSettings.swift`, `InjectionSnapshot.swift`, and the pane |
| Add a settings tab | `UI/Panes/` and `SettingsWindowController.Tab` |
| Record something new in diagnostics | `CaptureModels.swift` |
| Find which thread owns something | [Two Threads](#two-threads), above |

User documentation lives in `README.md`. Protocol notes live in `Notes/`.
