# Security

## Reporting a problem

Please report security problems privately. Do not open a public issue.

- Email: bansalrohan77@gmail.com
- Or use a private advisory: the "Report a vulnerability" button under the Security tab of this repository.

Say what you found, how to reproduce it, and which version of Valet you ran. I will reply as soon as I can and tell you when it is fixed.

## What is in scope

Valet runs on your Mac with your own Claude Code. These parts matter most:

- **File actions.** Anything that moves, renames, trashes or deletes a file outside what the app has checked, journalled and can undo. Anything that touches an off-limits folder.
- **Claude runs.** Anything that lets text from a file, a web page, an email or a GitHub issue act as an instruction, or that gives a Claude run more tools or more files than Valet intends. This includes the code work in its own git worktree.
- **Links.** Anything that opens a link or a URL scheme in a way that could be abused, or that leaks text through a link.
- **Updates.** Anything that lets an unsigned or tampered update install.
- **Data.** Anything that sends your text or file names somewhere other than your own Claude Code.

## What is not in scope

- Problems in Claude Code, macOS or Sparkle themselves. Report those to their owners.
- Needing to allow the app on first open. Valet is ad hoc signed, not notarised, by design.
- Attacks that need full access to your Mac account already.

## Supported versions

Only the latest release gets fixes.
