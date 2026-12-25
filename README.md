# Valet.

A Mac menu bar assistant that runs on your own Claude Code and stays on your Mac.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/hero-dark.png">
  <img alt="Valet in the menu bar, with the Today page open" src="docs/images/hero-light.png">
</picture>

Valet gets to know your work over time. It tidies your folders, keeps your tasks and ideas, finds files and writes a short brief each morning. It has no account and no server. It drives the Claude Code you already have, so it uses your own Claude plan.

[See every feature in the demo page](https://rohannbansal.github.io/valet/demo/).

## What it does

- **Ask box and quick capture.** Press ⌥V and type a task, an idea, a file to find or "remember that...". Services entries in other apps capture selected text. [Demo](https://rohannbansal.github.io/valet/demo/#ask-box)
- **Today and the morning brief.** A short brief from your local data: top to-dos, one push for your work, updates. A day wrap in the evening. [Demo](https://rohannbansal.github.io/valet/demo/#today)
- **Tasks, promises and Documents.** To-dos, what you promised and what is owed to you, and expiry dates with reminders. [Demo](https://rohannbansal.github.io/valet/demo/#tasks)
- **Ideas.** Valet thinks about each idea in the background and gives a summary, a draft plan and open questions. [Demo](https://rohannbansal.github.io/valet/demo/#ideas)
- **Overnight and Work (experimental).** Writing jobs that run while you sleep. Small code changes in a git project, on their own branch, for you to review. [Demo](https://rohannbansal.github.io/valet/demo/#overnight)
- **Tidy and Free up space.** Valet tidies the top level of folders you allow. Every change is journalled and can be undone. It also finds exact copies and large files. [Demo](https://rohannbansal.github.io/valet/demo/#tidy)
- **Memory, Activity and history search.** See what Valet knows about you, what it did, and search all of it. [Demo](https://rohannbansal.github.io/valet/demo/#memory)
- **Meeting packs.** A short pack before each meeting, and proposed follow-ups after. Reads your Calendar, read-only. [Demo](https://rohannbansal.github.io/valet/demo/#meeting-packs)
- **Widgets.** Today, Ideas and Day wrap on the desktop and in Notification Centre. [Demo](https://rohannbansal.github.io/valet/demo/#widgets)
- **Shortcuts and Siri.** Add a to-do, read the brief, see what is due, tick a to-do, search history. [Demo](https://rohannbansal.github.io/valet/demo/#shortcuts)
- **Focus.** Add Valet's filter to a Focus and it holds its notices. [Demo](https://rohannbansal.github.io/valet/demo/#focus)
- **Trust modes.** Ask first, Use judgement or Hands off. Deleting always means the Trash. [Demo](https://rohannbansal.github.io/valet/demo/#start)

## Requirements

- macOS 26
- [Claude Code](https://claude.com/claude-code) installed and signed in
- A Claude plan

Valet uses your own allowance. It keeps its background work inside a daily limit you set.

## Install

1. Download the latest DMG from [Releases](../../releases).
2. Open it and drag Valet to Applications.

   ![The Valet disk image](docs/images/install-dmg.png)

3. Open Valet. macOS will block it the first time, because Valet is not notarised. Go to System Settings, Privacy & Security, scroll down and click Open Anyway.

Valet checks for updates once a day and installs them on its own, when it is idle. Updates are signed, and Valet refuses any that are not.

## Privacy

No accounts, no servers, no analytics. Everything Valet stores stays on your Mac.

What leaves your Mac: file names and text that Valet needs for a job. It goes to Claude through your own Claude Code, under your own Claude account, and nowhere else, apart from a once-a-day check of GitHub for updates (a standard request, no personal data) and the update downloads themselves. What never leaves: your files themselves (unless you ask Valet to work on one), anything in off-limits folders, and any usage data.

The full list is in [What leaves your Mac](docs/privacy.md).

## Known limits

- **Experimental:** overnight work and code changes. They work, but they are the newest parts. Code changes happen on their own branch in their own copy of your project. Valet never pushes and never runs your tests. You review and merge.
- **Permissions may be asked again after an update.** Valet is ad hoc signed, since there is no Apple Developer account behind it. macOS may ask again for folders, Calendar, notifications or Full Disk Access.
- Valet needs Claude Code. If it is missing or signed out, Valet says so and waits.
- Valet is not sandboxed. It can only touch folders you allow, but macOS does not enforce that for it.

## Build from source

You need macOS 26, Xcode with the macOS 26 SDK, and [xcodegen](https://github.com/yonaskolb/XcodeGen).

```sh
xcodegen generate
open Valet.xcodeproj
```

Signing settings are in `Config/Signing.xcconfig`. To build with your own Apple team, create `Config/Signing.local.xcconfig` with your team ID. It is not committed.

Run the tests for the core library:

```sh
cd ValetCore && swift test
```

## Licence and contact

MIT. See [LICENSE](LICENSE). To report a security problem, see [SECURITY.md](SECURITY.md). To help, see [CONTRIBUTING.md](CONTRIBUTING.md).
