# tools/

Scripts for testing, releasing, measuring, and maintaining the app. None run as part of the build. Run them by hand from the repo root. Each file's header explains what it does and how to run it.

Registry and capture-triage scripts live in [`TabletKit/tools/`](../TabletKit/tools/), next to the data they check, so TabletKit contributors don't need this repo.

## tests/

Standalone test harnesses for app code. `tests/run-all-tests.sh` runs them all, as CI does. See [`Contributing.md`](../Contributing.md). `tool-build-tests` builds the tools below that only run by hand, so a change that breaks one fails there.

## release/

Builds, signs, notarizes, and packages the app.

- `release.sh` builds a numbered release. `release-and-publish.sh` also tags it and creates a draft GitHub release.
- With `--snapshot`, both do the same for the rolling snapshot between releases.
- `update-latest.sh` records a published build in mocktab-web so the website's update page lists it. GitHub runs it after you publish.
- `size-watch.sh` warns when the app grows or links something new. `arch-check.sh` fails the build unless the app runs on both Apple silicon and Intel. The release scripts run both.
- `idle-check.sh` compares the running app's idle CPU and memory against a budget.
- `floor-check.sh` opens a build in a macOS 13 or 14 virtual machine. Go through `floor-check.md` there before a release.
- `../latency/strain-bench.sh` measures pen latency while the Mac is busy and compares it with a recorded baseline. Run it before a release with a wired tablet.

Publishing creates a draft. Nothing goes public until you click Publish on GitHub.

## registry/

Keeps the app's tablet data in step with outside sources. The scripts that edit TabletKit's registry live in [`TabletKit/tools/`](../TabletKit/tools/).

- `generate-tablet-layouts.py` writes `MockTab/Figures/TabletLayoutTable.swift` from libwacom's layouts: where each model's controls sit, and which button each key is. Run it with `--libwacom-data <libwacom>/data --libwacom-rev <commit>`; `--check` exits 1 and shows a diff if the table is out of date.
- `upstream-sweep.sh` fetches libwacom, input-wacom, and OpenTabletDriver and reports what changed since the last review.

## capture/

Small tools for watching what a tablet sends and what the system does with it. Most are C files with build steps in their header.

- The `.d` scripts log the commands any driver sends a tablet. They need System Integrity Protection off.
- `check-report-zip.py` vets an emailed diagnostics file before you open it.
- `WacomProbeDevice.swift` predates the current device code and no longer builds; it stays for reference. **Help › Collect Device Data…** now records what an unknown tablet sends.

Older capture files may contain a device serial number. `triage-discovery.py` flags it. Remove the serial before committing, since captures end up in public issues.

## hardware-check/

`hardware-check.sh` runs short checks against the tablets that are connected and skips what's already passed: every key, ring, strip, pen, and touch surface on a Wacom tablet, every Quick Keys and Pen Display control, a Bluetooth-to-USB switch compared across two builds, and, when asked for, pen latency while the Quick Keys updates its display. It builds the commits it needs and relaunches MockTab as it goes. The header lists the checks and options.

`key-order.sh` checks a Wacom tablet's key order for the Buttons pane's tablet diagram. It shows one key at a time where it sits on the tablet, records which control the tablet reports, and writes the result with each key's raw report. Keep MockTab running while it does.

## recording-check/

`run.sh` replays hid-recorder files of Wacom tablets through TabletKit's decoders. It compares each report with the tablet's own bits, read the way the Linux kernel reads them, and counts where they disagree: contact, proximity, eraser, barrel buttons, tool identity, pad keys, rings, strips, and touch. It also counts presses that merge, split, or appear from nothing, with the raw bytes of the worst. Run it before asking for a new capture, to see which report format needs the work. Pass the recordings as arguments; none ship with the repo.

## replay-diff/

`run.sh` replays recordings through a TabletKit session twice, once as TabletKit stands in the working tree and once at a base revision (`--base`, default `HEAD`), and lists every report the two decode differently, with the tablet each interface joined. Run it after a decoder or registry change to show that only the intended reports changed. It reads MockTab capture zips, report traces (`.jsonl`), and hid-recorder files. Captures replay only their log's verbatim lines, so steady strokes are covered less than transitions. Pass the recordings as arguments; none ship with the repo.

## wacom-settings/

`run.sh` reads a settings backup from Wacom Center or Tablet Utility (a `.wacomprefs` folder) and lists what each setting becomes in MockTab and what has no equivalent: pen and ExpressKey assignments, keystrokes, ring modes, the tablet area, and per-app settings. It looks up keystrokes on the current keyboard layout, so run it on the Mac that made the backup. A character that layout can't type, such as a Latin letter on a Russian one, comes from the layout macOS uses for shortcuts, and the report marks it approximate.

With `--apply`, it writes what the report maps for one tablet: ExpressKeys, ring and dial modes, the tablet area, pen buttons and pressure, and per-app settings. Apps the backup sets take its values, and apps it doesn't set stay as they are. A control with no MockTab equivalent becomes None or Off, as the report says. Keys and dials on models without a checked layout, unverified values, and anything else keep their MockTab settings. Quit MockTab first. It asks before writing, saves a copy of the settings to Application Support, and prints the commands that undo the import. `--dry-run` shows the change and writes nothing. `main.swift`'s header lists the other options.

## latency/ and event-probe/

`latency/` measures the time from a tablet report to the cursor moving. `latency-ab.sh` compares MockTab with another driver, and `strain-bench.sh` measures MockTab with the CPU, GPU, or memory under load. `event-probe/` records the events a driver posts so you can find fields MockTab leaves out.
