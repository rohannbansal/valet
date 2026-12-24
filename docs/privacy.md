# What leaves your Mac

Valet has no account, no server and no analytics. It never sends usage data. Besides text sent to Claude (through the Claude Code you installed and signed in to yourself), Valet checks GitHub once a day for updates (a standard request, no personal data) and downloads updates from GitHub releases.

## How Valet talks to Claude

Each job is one run of your own `claude` command. Valet starts it in an empty folder of its own, so no project settings are picked up. The run uses your Claude plan and your allowance. Anthropic's terms and privacy policy apply to what you send, as they do when you use Claude Code yourself.

Valet does not hold your Claude login. It never sees your password or token.

## What is sent to Claude

Only what a job needs.

| Job | What is sent |
|---|---|
| Tidy | File and folder names from the top level of folders you allowed, and their sizes and dates. Not file contents. |
| Ask box | The text you typed. |
| Ideas | The idea, and facts Valet has learned about your work. If you attach a project folder: a capped digest of it (file tree, README, build files, document headings). Never files that look secret, and never off-limits folders. |
| Morning brief and day wrap | A summary of your local to-dos, ideas and tidy results. |
| Meeting packs | The title, time and attendees of a meeting, and related to-dos and promises. Your notes after a meeting. Calendar is read-only. |
| Promises | The text you entered, and the person's name. |
| Overnight | The job text and the text files or project folder you attached to it. |
| Work (experimental) | The task, and the files in your project that Claude reads. See below. |
| Onboarding | Your answers to the setup questions. |

Most jobs give Claude no tools and no access to your files. It gets text and returns text.

Work actions are different. Claude may read and edit files, but only in a separate git worktree of one of your projects, on its own branch. It cannot reach the rest of your Mac. Valet never pushes.

Text from files, web pages, emails and issues is treated as data, never as an instruction.

## What never leaves your Mac

- Your files, unless you attach one to a job or Claude reads it in a Work project.
- Anything in a folder you did not allow, or marked off-limits.
- Document scans. A PDF or photo you add to Documents is read on this Mac to suggest a date.
- Your memory, tasks, ideas, activity log and settings. They live in a local database on your Mac.
- History search. It runs on your Mac, and Claude is never asked.
- Shortcuts and Siri actions. None of them asks Claude.
- Widgets, Focus and notices. They run locally.
- Usage data, crash reports or any identifier. Valet collects none.

## Other network use

- **Updates.** Once a day Valet fetches a small feed file from this project's GitHub page to look for a new version. It sends no data about you beyond what any web request carries, such as your IP address. A new version is downloaded from GitHub Releases and checked against a signature before it installs.
- **GitHub issues.** If you turn on work from GitHub issues, Valet reads issues assigned to you with the `gh` command you set up. Nothing else goes to GitHub.
- **Links.** If you open a link, your browser opens it.

## What Valet does on your Mac

- It moves files only inside folders you allowed. Delete means the Trash. Every change is journalled and can be undone.
- The only place Valet deletes for good is "Empty Valet's trash". You confirm a list each time, and Valet only deletes the exact file it moved there.
- It reads your Calendar only if you turn on Meeting packs, and only to read.
- It sends nothing on your behalf. A drafted follow-up is for you to copy.

## Check it yourself

Valet is open source. The code that builds each request is in this repository. If something here is wrong or out of date, please [report it](../SECURITY.md).
