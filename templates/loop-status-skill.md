---
name: loop-status
description: Record what a long-running loop is doing in a status file, .github/loop-runs/<lane>-<time>.json, that Chief Observatory reads. Use it when a /loop, a workflow script or a gauntlet with stages and critic rounds starts, moves on, waits for the operator or ends, and the repository has no README tracker for it.
---

# Loop status

One run of a loop is one file, `.github/loop-runs/<lane>-<time>.json`, and the session that coordinates the loop
is its only writer. The commands below write it; never edit it by hand. Run them at the top of the repository:

```sh
node scripts/roadmap-tracker.mjs run start <lane> --title "What this run is for" --stages "map: Map the code; port: Port the screens"
node scripts/roadmap-tracker.mjs run round <lane> <stage> running               # a round begins …
node scripts/roadmap-tracker.mjs run round <lane> <stage> failed --score 6 --bar 9 --blockers 0 --majors 2 --note "One line"    # … and its verdict: passed, failed, void or capped
node scripts/roadmap-tracker.mjs run stage <lane> <stage> passed --summary "What came of it"      # or running, blocked, capped, failed, skipped
node scripts/roadmap-tracker.mjs run evidence <lane> <file> --stage <stage> --title "The new map" --caption "What it shows"    # a picture, a video, a log, a report
node scripts/roadmap-tracker.mjs run report <lane> --status paused --summary "Why, and what is next"     # or active, blocked
node scripts/roadmap-tracker.mjs run ask <lane> <question-id> --question "Which store?" --options "pg: Postgres; lite: SQLite" --stage <stage>
node scripts/roadmap-tracker.mjs run answer <lane> <question-id> <option>       # only what the operator said
node scripts/roadmap-tracker.mjs run finish <lane> complete --summary "What was done"    # or incomplete, cancelled
```

- A lane is lower-case letters, digits and dashes. Two loops at once need two lanes.
- `start` refuses while the lane's last run is open. A session that takes over goes on with that run. One that
  begins again ends it first, as `incomplete`, and asks again what was still unanswered: a question ends with its run.
- Report at the points where the loop stops to think anyway: a stage begins or ends, a round has its verdict, the
  loop waits or ends. Not on every step.
- Say only what you know. Leave out a score nobody gave. Pass `--active-seconds` to `report` or `finish` only
  when the loop measured its time at work; otherwise it stays unknown.
- Give evidence for what a stage or a verdict claims: the screenshot, the test's log, the critic's report. The command copies
  the file beside the record, up to 5 MB. A larger one goes to the project's own storage, if it has one, and you give its
  address with `--file <local copy>`. Look a log through for secrets first: Git carries it to everyone.
- Choose no answer for the operator. `ask`, then wait.
- Commit the file with the work, by its path, and push as you do anyway:
  `git add .github/loop-runs && git commit -m "…" -- .github/loop-runs`. Nothing else carries it.
- The file holds titles, notes and the session's id, and everyone who can read the repository can read them. Put nothing private in one that
  is public; `--session none` leaves the id out.
- Has the repository a tracker (`.github/roadmap/roadmap.json`), report there (`loop`, `round`, `set`) and use
  this only for a run that has stages of its own. The same work reported to both is shown twice.
