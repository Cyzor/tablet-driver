# Changelog

Full details for each release live in [`release-notes/`](release-notes/). This
file is a one-line index. Keep the Unreleased line current; it becomes the
snapshot's notes on the Check for Updates page, then the next release's line.

- Unreleased — MockTab should no longer crash on macOS 27.4; right-click menus stay open when the pen leaves range, and close without choosing an item; each pen keeps its own Pen Feel settings, and can open them in a window of its own; Smoothing is stronger at most settings; Wacom mice move like ordinary mice, hold a drag through a lift, and follow the action you set for each button; the Xencelabs Pen Tablet Medium's pen works again; touching a Cintiq should no longer move the pointer while touch is off in MockTab; the Buttons pane draws the ExpressKey Remote and Xencelabs remote; the menus list your profiles, and the Profiles pane can switch back to Device Defaults; button fields record Command-Tab and other system shortcuts, and Help has search; the PTH-850 should ignore a resting palm; preliminary support for the medium 2026 Intuos, for Bluetooth on the Intuos4 Wireless, for Bamboo and 2013 Intuos pens through Wacom's wireless receiver, and for pens on the 2025 Cintiq 16, Cintiq Pro 17, 22, and 27, Movink 13, and Wacom One 12, 13, and 14 Touch.
- [v0.6.3](release-notes/v0.6.3.md) — profiles keep their own versions of settings; Export and Import cover settings, profiles, per-app overrides, and pens; a banner on every pane lists each missing permission and how to grant it; the Buttons pane no longer crashes MockTab on a Cintiq 22HD; each pen keeps its own pressure curve and smoothing after a restart; a pen no longer multiplies in the Pens list; MockTab no longer quits when the Mac runs low on memory; a CTL-6100 pen no longer freezes the cursor after a pause, and one that stops clicking may recover; with two tablets, a resting pen no longer pulls the cursor away; preliminary support for the Wacom One 14 pen, Cintiq Companion 2 keys and rocker, and Xencelabs Pen Tablet Medium v2 and Medium SE v2.
- [v0.6.2](release-notes/v0.6.2.md) — MockTab installs its own updates; buttons open apps, files, and links dragged onto their rows, and run Keyboard Maestro macros; French and Italian translations; the Info pane shows live input as gauges; a resting pen holds the pointer steady on older tablets; preliminary MobileStudio Pro keys, rocker, and ring; the Graphire4's pad wheel should scroll; Intuos4 key displays go dark at quit; opening a second installed copy brings the running one forward.
- [v0.6.1](release-notes/v0.6.1.md) — a held ExpressKey shortcut no longer stays down after the pen leaves range; buttons can send F13 through F19 or open MockTab's settings; pen clicks and window activation should work on macOS 27.2; wobbly taps stay clicks; presses no longer stick on small tablets with large displays; an Art Pen on Intuos4 and Intuos5-era tablets updates twice as often; Pan View can reverse direction; the Cintiq 22HD's three top keys work; the Cintiq 24HD Touch pen works again alongside touch; preliminary Cintiq Partner (PTU-600) support.
- [v0.6.0](release-notes/v0.6.0.md) — the Buttons pane draws your tablet and lights each key; settings turn with the tablet; older Cintiq touch strips and keys.
- [v0.5.2](release-notes/v0.5.2.md) — Cintiq Pro 16 pen and keys; preliminary Cintiq 13HD Touch; contact-only pen buttons; better palm rejection.
- [v0.5.1](release-notes/v0.5.1.md) — tilt and Art Pen rotation in apps again; Art Pen on Intuos4, Intuos5, and Intuos Pro gen 1.
- [v0.5.0](release-notes/v0.5.0.md) — fuller pen input in iWork and Photoshop; a working Intuos Pro eraser; broader PTK and Cintiq support.
- [v0.4.2](release-notes/v0.4.2.md) — multitouch gestures; Bluetooth pen and touch on macOS 27; Intuos Pro M (PTH-651) touch.
- [v0.4.1](release-notes/v0.4.1.md) — pressure threshold setting; more reliable touch controls; device-recognition fixes; lower idle memory use.
- [v0.4.0](release-notes/v0.4.0.md) — pen feel and Pan View; per-unit tablet settings; Xencelabs Pen Display controls.
- [v0.3.0](release-notes/v0.3.0.md) — full Xencelabs Pen Display support, wired and wireless; input reliability under load.
- [v0.2.6](release-notes/v0.2.6.md) — Wacom CTH-690 support; Accessibility permission prompt fix.
- [v0.2.5](release-notes/v0.2.5.md) — expanded wireless accessory support; UI behavior improvements.
- [v0.2.4](release-notes/v0.2.4.md) — first steps toward non-Wacom tablets via a universal HID pen fallback; menu refinements.
- [v0.2.3](release-notes/v0.2.3.md) — bug fixes, touch and interface refinements, broader device recognition.
- [v0.2.2](release-notes/v0.2.2.md) — maintenance release, bug fixes and device registry improvements.
- [v0.2.1](release-notes/v0.2.1.md) — maintenance release with accessibility and interaction improvements.
- [v0.2.0](release-notes/v0.2.0.md) — capacitive touch; a report tool for unrecognized devices; a modifier-key fix during pen drags.
- [v0.1.3](release-notes/v0.1.3.md) — performance improvements; tablet status on all three menu surfaces.
- [v0.1.2](release-notes/v0.1.2.md) — broader hardware support; ring-LED fixes; Scratchpad improvements.
- [v0.1.1](release-notes/v0.1.1.md) — better iWork behavior; sharper device management; a smoother HID hot path.
