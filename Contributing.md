# Contributing to MockTab

MockTab is a macOS driver for older Wacom drawing tablets. It ships
under GPL-3.0-or-later.

## Getting started

1. **Build it.**

   ```sh
   git clone --recurse-submodules https://github.com/Cyzor/tablet-driver.git
   cd tablet-driver
   open MockTab.xcodeproj
   ```

   You need Xcode 26 or later. Pick the **MockTab** scheme and build. In a
   fork, set your own signing first; see [Forking](#forking).

   Nothing else to install: building and testing use only Xcode and tools
   macOS includes, such as the shell, Python 3, and `jq`. Only publishing a
   release adds `gh` and `dmgbuild`.

2. **Run the tests.** Decoders first, then app logic:

   ```sh
   cd TabletKit && swift test && cd ..
   tools/tests/run-all-tests.sh
   ```

   Each harness in `tools/tests/` also runs alone, e.g.
   `tools/tests/calibration-tests/run.sh`. Add new app tests there: the
   harnesses compile the real source files, optimized as the app ships,
   and CI runs them all. `HARNESS_OPT=none tools/tests/run-all-tests.sh`
   builds them unoptimized, as Debug builds run, which catches access
   conflicts that optimization can hide. In Xcode, ⌘U runs the older
   `MockTabTests` target, which CI also runs; it takes no new tests.

3. **Read the "Following a…" sections of [`Architecture.md`](Architecture.md).**
   It follows a pen sample, a settings change, a device plugging in, and
   touch, file by file.

4. **Watch one pen report go by.** Set a breakpoint in
   `InputInjector.inject(point:settings:)`, run, and hover the pen. The call
   stack shows how a report gets there.

5. **Read the logs.** Everything logs under the `com.cyzor.mocktab`
   subsystem:

   ```sh
   /usr/bin/log stream --predicate 'subsystem == "com.cyzor.mocktab"'
   ```

6. **Make a capture.** **Help › Collect Device Data…** records a session to a
   zip on the Desktop. It's what users attach to bug reports, and the fastest
   way to see what a tablet sends.

Adding a tablet model has its own guide:
[`TabletKit/Extending-Support.md`](TabletKit/Extending-Support.md).
[`Notes/Tablet-and-Pen-Drawings.md`](Notes/Tablet-and-Pen-Drawings.md)
covers how the app draws it.

## Where to start

Issues labeled [good first issue](https://github.com/Cyzor/tablet-driver/labels/good%20first%20issue)
are small and self-contained, and some need no code at all.

These are the easiest PRs to review and merge, roughly in order of how much
context they need:

- **Device fixture tests and registry rows** — the decoder test suite in
  `TabletKit/Tests/` is fixture-based; adding a captured report as a new
  fixture is low-risk and highly valued.
- **Translation corrections** for the French, German, Italian, Japanese, or
  Spanish locales.
- **Documentation fixes** — typos, stale info, unclear steps.
- **Device-support requests** for unrecognized tablets — see below.
- **Bug reports** for specific, reproducible problems on supported hardware.
- **Decoder work** belongs on [TabletKit](https://github.com/Cyzor/TabletKit)
  — see its [`Contributing.md`](https://github.com/Cyzor/TabletKit/blob/main/Contributing.md)
  for the capture and submission process.

## How to file a bug report

1. Reproduce the issue and note the steps.
2. With the tablet connected, choose **Help › Collect Device Data…** and use the tablet as prompted. It saves a zip to the Desktop.
3. Open an issue using the [bug report template](.github/ISSUE_TEMPLATE/bug-report.yml). Include your macOS version, tablet model, and steps to reproduce, and attach the zip.

## How to request device support

1. Choose **Help › Collect Device Data…** and use the tablet as prompted. The zip holds the device's HID descriptor, USB strings, and a summary of what it sent.
2. Open an issue using the [Device support template](.github/ISSUE_TEMPLATE/device-support.yml) and attach the zip.

## Translations

All UI text lives in one file, [`MockTab/Localizable.xcstrings`](MockTab/Localizable.xcstrings): a
String Catalog, not `.strings` files. Source strings are literal English
text passed to `String(localized: "...", comment: "...")` in the Swift code, not
symbolic keys. It covers French, German, Italian, Japanese, and Spanish. A
handful of strings may still need review; filter the catalog by state to find
them.

- **Corrections** to an existing locale: easiest done in Xcode — open
  `Localizable.xcstrings`, it opens as a table editor with one row per
  string and a column per language. Edit the target-language cell and save.
  You can also edit the JSON directly; each entry's `localizations` dict has
  one key per language code, each holding a `stringUnit.value` and a
  `stringUnit.state` (`"translated"` once reviewed, `"new"` if untouched —
  set it to `"translated"` when you fill one in).
- **Filling in missing translations**: open the catalog in Xcode and filter
  by state to find strings still marked `new` or missing a language
  entirely — these are the untranslated gaps, and PRs closing them are
  welcome even without a matching code change.
- **New locales**: open an issue first to confirm the locale is feasible.
  Translations should be concise, informal, and idiomatic.
- **If you're adding or changing a `String(localized:)` call**: Xcode
  regenerates catalog entries automatically on build, so don't hand-edit the
  English source string in the JSON — change the Swift call site and let the
  build add the new entry, then translate it. One exception: a control's
  *display label* used for configuration import/export round-tripping must not be
  the only thing carrying its identity across locales — see the encoded/decode
  split in `ButtonBinding`/`TouchRingMode` and the note in
  `tools/tests/configuration-locale-tests/main.swift`.

## Pull requests

- One sentence on what the PR does.
- macOS version and hardware tested on.
- Steps to verify the change.

New files start with this header, adjusted for the language's comment style and the current year:

```swift
// MockTab — native macOS driver for supported drawing tablets
// SPDX-FileCopyrightText: 2026 MockTab contributors
// SPDX-License-Identifier: GPL-3.0-or-later
```

Have an idea? Use the [feature request form](https://github.com/Cyzor/tablet-driver/issues/new?template=feature-request.yml). Suggestions that come with an offer to help build them usually move fastest.

## Forking

MockTab is GPL-3.0-or-later. Fork, modify, and redistribute under the same terms.

### Build your own copy

Put your own values in a new file, `Local.xcconfig`, in the repository's `Config` folder beside `Identity.xcconfig`. Git ignores it, so pulling from upstream never conflicts with it:

```
MOCKTAB_TEAM = ABCDE12345
MOCKTAB_SIGN_IDENTITY = Apple Development
MOCKTAB_BUNDLE_ID = com.example.mocktab
MOCKTAB_UPDATE_CHECKS = NO
```

- **Signing.** Any Apple account works, including a free one. Add it in Xcode › Settings › Accounts, and create an Apple Development certificate under Manage Certificates. Its team ID is the Organizational Unit shown when you open the certificate in Keychain Access, not the code in its name. macOS keeps Input Monitoring and Accessibility between rebuilds signed this way. Without an account, leave `MOCKTAB_TEAM` empty and set `MOCKTAB_SIGN_IDENTITY = -`; macOS then asks for both permissions again after each rebuild.
- **App ID.** Settings and permissions belong to it, so your build and an installed MockTab keep theirs apart.
- **Updates.** The updater accepts only MockTab's own site and releases, so a fork turns update checks off. Check for Updates then grays out.

`Config/Identity.xcconfig` lists every value with upstream's defaults.

### Reuse the decoders

To build something without GPL obligations, consider using [TabletKit](https://github.com/Cyzor/TabletKit) directly.  The decoder layer ships as a separate Swift package under MPL-2.0, except for one LGPL file that you can leave out; see its [`THIRD-PARTY-NOTICES.md`](https://github.com/Cyzor/TabletKit/blob/next/THIRD-PARTY-NOTICES.md).