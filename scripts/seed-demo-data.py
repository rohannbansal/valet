#!/usr/bin/env python3
"""Fills a throwaway Valet data folder with made-up data for the README and demo screenshots.

Everything here is invented: a person called Alex, a few colleagues (Priya, Sam, Mia), a made-up git repo and made-up
files. Nothing comes from a real Mac. Use it only on a test copy that has its own data folder, never on real data.

    1. Start the test copy once on an empty data folder (so the app creates the database), then quit it.
    2. python3 scripts/seed-demo-data.py /tmp/valet-shots [DISPLAY_HOME]
       DISPLAY_HOME is the folder name stored for the Downloads and Documents paths shown in Tidy (default: the made-up
       home under <root>). Pass your own home folder if you want paths to read "Downloads" and "Documents" instead of
       "tmp / valet-shots / home"; the files are still made under <root>/home, and the app never touches the stored
       paths unless you press Apply.
    3. Start the test copy again with VALET_DATA_DIR=<root>/data, VALET_MEETINGS_FAKE=<root>/calendar.json.

It never starts a Claude run: briefs and ideas are stored ready, so nothing is waiting to be written.
The script refuses to run when the database already holds to-dos, and it never deletes anything.
"""
import json
import os
import sqlite3
import subprocess
import sys
from datetime import date, datetime, timedelta, timezone
from pathlib import Path

root = Path(sys.argv[1] if len(sys.argv) > 1 else "/tmp/valet-shots")
data = root / "data"
home = root / "home"
repo = root / "repos" / "demo-notes"
downloads = home / "Downloads"
shown = Path(sys.argv[2]) if len(sys.argv) > 2 else home

now = datetime.now(timezone.utc)
today = datetime.now().astimezone().date()


def ts(dt=None, **delta):
    """A GRDB date string (UTC)."""
    dt = (dt or now) + timedelta(**delta)
    return dt.astimezone(timezone.utc).strftime("%Y-%m-%d %H:%M:%S.000")


def day(offset=0):
    return (today + timedelta(days=offset)).isoformat()


db = sqlite3.connect(data / "valet.sqlite")
if db.execute("select count(*) from toDo").fetchone()[0]:
    sys.exit("The database already has to-dos; refusing to seed it twice.")


def insert(table, **cols):
    keys = ", ".join(f'"{k}"' for k in cols)
    marks = ", ".join("?" for _ in cols)
    return db.execute(f'insert into "{table}" ({keys}) values ({marks})', list(cols.values())).lastrowid


def setting(key, value):
    db.execute("insert or replace into setting(key, value) values (?, ?)", (key, value))


# Settings: setup finished, so the main window opens.
setting("setupComplete", "true")
setting("onboardingComplete", "true")
setting("intro.shown", "true")
setting("meetings.on", "on")

# To-dos. Source is one of ask, form, idea, brief, meeting, document.
todo = {}
for key, title, notes, due, source, created, done in [
    ("flights", "Book flights for the Lisbon trip", "Window seat if possible.", day(0), "form", -3, None),
    ("budget", "Send Priya the Q1 budget draft", "", day(0), "ask", -2, None),
    ("dentist", "Call the dentist to move Thursday's appointment", "", day(0), "ask", -1, None),
    ("invoice", "Pay the electricity invoice", "Due last Friday.", day(-3), "form", -9, None),
    ("gift", "Buy a birthday gift for Mia", "", day(2), "form", -4, None),
    ("recipes", "Sort the recipe photos into one album", "", None, "ask", -6, None),
    ("plants", "Water the plants", "", day(0), "form", -1, ts(hours=-2)),
    ("notes", "Tidy up the demo-notes README", "", None, "idea", -5, None),
]:
    todo[key] = insert("toDo", title=title, notes=notes, due=due, source=source,
                       createdAt=ts(days=created), doneAt=done)

# Promises: direction mine or theirs, source ask, form or meeting.
promise = {}
promise["priya"] = insert("promise", direction="mine", who="Priya", title="Send the Q1 budget draft", notes="",
                          due=day(0), source="meeting", meetingID=None, createdAt=ts(days=-4), doneAt=None)
promise["sam"] = insert("promise", direction="theirs", who="Sam", title="Share the venue shortlist", notes="",
                        due=day(1), source="ask", meetingID=None, createdAt=ts(days=-3), doneAt=None)

# A document that expires.
insert("document", title="Passport", expires="2027-03-14", leadDays=60, path=None, createdAt=ts(days=-30),
       remindedFor=None)

# Ideas. All three are stored ready, with a plan, so Valet has nothing to think about.
idea1 = insert(
    "idea", title="A weekly photo book for the family",
    details="Pick the best photos each Sunday and lay out one page, so the year ends with a finished book.",
    createdAt=ts(days=-5), status="ready",
    plan=json.dumps({
        "summary": "Collect each week's best photos into a single album and lay out one page every Sunday, "
                   "so the year ends with a finished photo book instead of a backlog.",
        "steps": ["Create one album called Family 2027 and set it as the default for new photos",
                  "Pick a layout template and fix the page size",
                  "Put a 20-minute Sunday slot in the calendar for choosing photos",
                  "Order a test print of the first month before committing to the year"],
        "questions": ["Print it yourself or order a printed book?",
                      "Should the grandparents get a copy?",
                      "One page a week, or one spread a month?"]}),
    sessionID="demo-session-1", thoughtAt=ts(days=-5, hours=1), thoughtBy="idea", problem=None,
    inputTokens=0, outputTokens=0, addedSteps="[0]", seenAt=ts(days=-4), folderPath=None)
idea2 = insert(
    "idea", title="Plan a long weekend in Porto",
    details="Three days in March, trains rather than flights if possible.", createdAt=ts(days=-8), status="ready",
    plan=json.dumps({"summary": "A relaxed three-day trip by train with one fixed plan per day and room to wander.",
                     "steps": ["Check train times and prices for the second weekend of March",
                               "Shortlist two places to stay near the river"],
                     "questions": ["Who is coming?"]}),
    sessionID="demo-session-2", thoughtAt=ts(days=-8, hours=1), thoughtBy="idea", problem=None,
    inputTokens=0, outputTokens=0, addedSteps="[]", seenAt=ts(days=-7), folderPath=None)
idea3 = insert(
    "idea", title="Turn the demo-notes script into a small command line tool",
    details="It already summarises a folder of notes; it needs arguments and a help text.",
    createdAt=ts(days=-12), status="ready",
    plan=json.dumps({"summary": "Add a tiny argument parser, a --since flag and a README example.",
                     "steps": ["Add argparse with a folder argument", "Add a --since flag", "Write the README example"],
                     "questions": []}),
    sessionID="demo-session-3", thoughtAt=ts(days=-12, hours=1), thoughtBy="idea", problem=None,
    inputTokens=0, outputTokens=0, addedSteps="[0, 1, 2]", seenAt=ts(days=-11), folderPath=None)

# Memory facts. Category: files, work, rhythm, valet. Source: onboarding, inferred, stated, correction.
for key, text, cat, src, days_ago in [
    ("tidy.level", "Likes a light tidy: only obvious clutter moves.", "files", "onboarding", 30),
    ("files.invoices", "Invoices go into Documents/Invoices, one folder per year.", "files", "stated", 21),
    ("files.screens", "Screenshots older than a month can go to the Trash.", "files", "inferred", 14),
    ("work.role", "Works on a small team that plans events and trips.", "work", "stated", 28),
    ("work.people", "Priya and Sam are the people met most often.", "work", "inferred", 10),
    ("rhythm.morning", "Prefers the brief at 8:30 on weekdays.", "rhythm", "onboarding", 30),
    ("rhythm.focus", "Does focused work in the morning and calls after lunch.", "rhythm", "inferred", 9),
    ("valet.tone", "Wants short answers with no pleasantries.", "valet", "stated", 18),
]:
    insert("memoryFact", key=key, text=text, category=cat, source=src, confidence=1.0, createdAt=ts(days=-days_ago),
           lastUsedAt=ts(days=-1), confirmedAt=ts(days=-days_ago) if src != "inferred" else None)

# The brief for today. A stored row means no run is started.
brief = {
    "opener": "A calm Friday: three small things are due today, and one bill is overdue.",
    "lead": {"kind": "idea", "ref": idea1, "title": "A weekly photo book for the family",
             "detail": "The plan is ready: four small steps, and the first one takes ten minutes.",
             "offer": "Add the first step to your tasks.", "offerKind": "task",
             "offerTitle": "Create one album called Family 2027"},
    "todos": [{"id": todo["budget"], "note": "Priya is waiting on this one."},
              {"id": todo["flights"], "note": "Prices tend to rise over the weekend."},
              {"id": todo["dentist"], "note": "The office opens at 9."}],
    "updates": [
        {"key": f"idea:{idea1}", "source": "ideas", "title": "A weekly photo book for the family",
         "detail": "A draft plan with four steps and three questions is ready."},
        {"key": "tidy:1", "source": "tidy", "title": "Downloads has 6 files to sort",
         "detail": "Installers, a duplicate and some invoices."}],
    "promises": [{"id": promise["priya"], "note": "Due today."}, {"id": promise["sam"], "note": "Sam owes you this tomorrow."}],
}
insert("brief", day=day(0), createdAt=ts(hours=-1), trigger="scheduled", content=json.dumps(brief), leadState="open",
       inputTokens=0, outputTokens=0, seenAt=None)

# Overnight: one queued job and one finished result.
insert("overnightJob", title="Summarise the trip notes", instructions="One page, bullets, with the open questions at the end.",
       kind="summarise", files="[]", folderPath=None, harder=0, state="queued", position=0, result=None, problem=None,
       todoID=None, ideaID=None, ruleID=None, createdAt=ts(hours=-3), ranAt=None, openedAt=None, inputTokens=0,
       outputTokens=0, context=None)
insert("overnightJob", title="Draft a polite follow-up to Sam", instructions="Friendly, short, no pressure.",
       kind="draft", files="[]", folderPath=None, harder=0, state="done", position=0,
       result=json.dumps({
           "summary": "A short, friendly reminder asking Sam for the venue shortlist by Wednesday.",
           "body": "Hi Sam,\n\nHope the week is going well. When you get a moment, could you send over the venue "
                   "shortlist? Wednesday would be perfect, since Priya and I want to look at it together on Thursday.\n\n"
                   "No rush if it is a busy few days. Thank you!\n\nAlex",
           "nextSteps": ["Copy the draft into your email", "Move Sam's promise to Wednesday"]}),
       problem=None, todoID=None, ideaID=None, ruleID=None, createdAt=ts(days=-1, hours=-4), ranAt=ts(hours=-6),
       openedAt=None, inputTokens=0, outputTokens=0, context=None)

# Work: a made-up git repo, one worktree with a small change, and one ready action.
work_dir = data / "work" / "1"
if not repo.exists():
    repo.mkdir(parents=True)
    env = dict(os.environ, GIT_AUTHOR_NAME="Alex Demo", GIT_AUTHOR_EMAIL="alex@example.com",
               GIT_COMMITTER_NAME="Alex Demo", GIT_COMMITTER_EMAIL="alex@example.com")

    def git(*args, cwd=repo):
        return subprocess.run(["git", *args], cwd=cwd, env=env, check=True, capture_output=True, text=True).stdout.strip()

    git("init", "-q", "-b", "main")
    (repo / "notes.py").write_text(
        'def summarise(text):\n'
        '    """Return the first line of a note."""\n'
        '    return text.splitlines()[0]\n\n\n'
        'def word_count(text):\n'
        '    return len(text.split())\n')
    (repo / "README.md").write_text("# demo-notes\n\nA tiny helper that summarises notes.\n")
    git("add", ".")
    git("commit", "-q", "-m", "Add notes helpers")
    work_dir.parent.mkdir(parents=True, exist_ok=True)
    git("worktree", "add", "-q", "-b", "valet/1-handle-empty-notes", str(work_dir), "HEAD")
    (work_dir / "notes.py").write_text(
        'def summarise(text):\n'
        '    """Return the first line of a note, or an empty string for an empty note."""\n'
        '    lines = text.splitlines()\n'
        '    return lines[0] if lines else ""\n\n\n'
        'def word_count(text):\n'
        '    return len(text.split())\n')
    git("add", "-A", cwd=work_dir)
    git("commit", "-q", "-m", "Handle empty notes in summarise()", cwd=work_dir)
base = subprocess.run(["git", "rev-list", "--max-parents=0", "main"], cwd=repo, capture_output=True, text=True,
                      check=True).stdout.strip()
link = (work_dir / ".git").read_text().strip()
insert("workProject", path=str(repo), githubRepo=None, addedAt=ts(days=-10))
insert("workAction", projectPath=str(repo), kind="fix", title="Handle empty notes in summarise()",
       instructions="summarise() crashes on an empty note. Return an empty string instead.",
       source=json.dumps({"overnight": {}}), issueURL=None, state="ready", harder=0,
       branch="valet/1-handle-empty-notes", worktreePath=str(work_dir),
       result=json.dumps({
           "summary": "summarise() now returns an empty string for an empty note instead of raising an IndexError.",
           "changes": ["notes.py: check for an empty list before reading the first line",
                       "Updated the docstring to describe the empty case"],
           "doubts": ["There is no test suite in this project, so nothing was run."],
           "confidence": "high"}),
       problem=None, mergeCommit=None, createdAt=ts(hours=-8), ranAt=ts(hours=-7), endedAt=ts(hours=-7),
       background=0, denials=0, inputTokens=0, outputTokens=0, gitLink=link, startedAt=ts(hours=-8),
       mergedOn=None, baseCommit=base)

# Tidy: made-up files in a made-up Downloads folder, a waiting batch and one finished batch that can be undone.
for sub in ("Downloads", "Documents/Invoices", "Pictures"):
    (home / sub).mkdir(parents=True, exist_ok=True)
files = {
    "Zoom-installer.dmg": (210_000_000, "installers", "You already have this app installed."),
    "Notion-Setup.dmg": (180_000_000, "installers", "You already have this app installed."),
    "invoice-october.pdf": (84_000, "organise", "An invoice: it belongs with the other invoices."),
    "invoice-november.pdf": (79_000, "organise", "An invoice: it belongs with the other invoices."),
    "lisbon-hotel.pdf": (410_000, "organise", "A booking confirmation for the Lisbon trip."),
    "menu-draft (1).docx": (36_000, "duplicates", "An exact copy of menu-draft.docx."),
}
mtime = (now - timedelta(days=12)).timestamp()
for name, (size, _, _) in files.items():
    p = downloads / name
    if not p.exists():
        p.write_bytes(b"demo\n")
        os.utime(p, (mtime, mtime))
(home / "Documents" / "menu-draft.docx").write_bytes(b"demo\n")

folder = str(shown / "Downloads")


def batch(kind, title, status, ops, reasons="[]", decided=None, looked=14, left=8):
    b = insert("tidyBatch", kind=kind, folder=folder, title=title, status=status, askReasons=reasons, lookedAt=looked,
               leftInPlace=left, createdAt=ts(hours=-5), decidedAt=decided, decidedBy="user" if decided else None,
               inputTokens=None, outputTokens=None)
    for i, (name, action, dest, reason, state, result) in enumerate(ops):
        size = files[name][0]
        insert("tidyOperation", batchID=b, ordinal=i, action=action, source=str(shown / "Downloads" / name), sourceSize=size,
               sourceModified=mtime, destinationFolder=dest, reason=reason, confident=1, approvedRule=0, isFolder=0,
               state=state, resultPath=result, createdFolders="[]", note=None, newName=None, trashID=None)


inv = str(shown / "Documents" / "Invoices")
batch("organise", "Sort 3 files in Downloads", "waiting", [
    ("invoice-october.pdf", "move", inv, files["invoice-october.pdf"][2], "pending", None),
    ("invoice-november.pdf", "move", inv, files["invoice-november.pdf"][2], "pending", None),
    ("lisbon-hotel.pdf", "move", str(shown / "Documents" / "Trips"), files["lisbon-hotel.pdf"][2], "pending", None)],
      reasons=json.dumps(["Some of these files are less than a week old."]))
batch("installers", "Trash 2 installers you already used", "waiting", [
    ("Zoom-installer.dmg", "trash", None, files["Zoom-installer.dmg"][2], "pending", None),
    ("Notion-Setup.dmg", "trash", None, files["Notion-Setup.dmg"][2], "pending", None)])
batch("duplicates", "Trash 1 duplicate download", "applied", [
    ("menu-draft (1).docx", "trash", None, files["menu-draft (1).docx"][2], "done", None)],
      decided=ts(hours=-2))

# Older finished batches, so Activity has some history.
for kind, title, days_ago, names in [
        ("installers", "Moved 2 installers to Trash", 1, ["Zoom-installer.dmg", "Notion-Setup.dmg"]),
        ("organise", "Moved 3 files from Downloads into Documents", 3, ["invoice-october.pdf", "invoice-november.pdf", "lisbon-hotel.pdf"])]:
    b = insert("tidyBatch", kind=kind, folder=folder, title=title, status="applied", askReasons="[]", lookedAt=12,
               leftInPlace=6, createdAt=ts(days=-days_ago, hours=-1), decidedAt=ts(days=-days_ago), decidedBy="user",
               inputTokens=None, outputTokens=None)
    for i, name in enumerate(names):
        insert("tidyOperation", batchID=b, ordinal=i, action="trash" if kind == "installers" else "move",
               source=str(shown / "Downloads" / name), sourceSize=files[name][0], sourceModified=mtime,
               destinationFolder=None if kind == "installers" else inv, reason="", confident=1, approvedRule=0,
               isFolder=0, state="done", resultPath=None, createdFolders="[]", note=None, newName=None, trashID=None)

# Asks, so Activity shows what was typed.
for text, kind in [("remind me to pay the electricity invoice", "task"), ("water the plants", "task"),
                   ("a weekly photo book for the family", "idea"), ("where is my lisbon hotel booking", "search")]:
    insert("askEntry", text=text, kind=kind, recordID=None, createdAt=ts(days=-1), inputTokens=0, outputTokens=0)

db.commit()

# Meetings: one later today with a pack. The fake calendar file has the same event, so it is not marked as gone.
# (The "After ..." card and its Add selected list need a Claude run to make the follow-ups, so they are not seeded.)
def calendar_event(external_id, title, start, end, people):
    return {"externalID": external_id, "title": title, "start": start.isoformat(), "end": end.isoformat(),
            "isAllDay": False, "myStatus": "accepted",
            "attendees": [{"name": "Alex", "isMe": True}] + [{"name": n, "isMe": False} for n in people],
            "notes": "", "hasVideoLink": True}


local_now = datetime.now().astimezone()
start = local_now.replace(hour=14, minute=0, second=0, microsecond=0)
if start < local_now + timedelta(hours=1):
    start = local_now + timedelta(hours=3)
end = start + timedelta(minutes=45)
events = [calendar_event("demo-event-1", "Trip planning with Priya and Sam", start, end, ["Priya", "Sam"])]
(root / "calendar.json").write_text(json.dumps(events, indent=2))
pack = {"purpose": "Agree the dates and budget for the Lisbon trip.",
        "points": ["Compare the two venue options", "Confirm the budget ceiling", "Decide who books what"],
        "owed": [promise["priya"], promise["sam"]],
        "ask": ["Can Sam share the shortlist before Thursday?"]}
insert("meeting", eventKey=f"demo-event-1|{day(0)}", day=day(0), title=events[0]["title"], start=ts(start),
       end=ts(end), attendees=json.dumps(["Priya", "Sam"]), pack=json.dumps(pack), packState="ready", notifiedAt=ts(hours=-1),
       gone=0, followNotes="", followState="open", inputTokens=0, outputTokens=0)
db.commit()
print("Seeded", data)
