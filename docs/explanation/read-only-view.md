# The read-only view — design

> **Status:** Approved · **Updated:** 2026-12-28 · **Owner:** chief · **Verified against:** `apps/view/`

`chief-view` shows the loops of every machine on one page and can change none of them. This is its design, approved by
the operator on 2026-12-25 for Chief Cloud and moved here with the code on 2026-12-28 ([why](../decisions/chief-cloud-folded-in.md)).
It is built: [how to set it up](../guides/chief-view.md). The operator's three answers are at the end.

## In short

- A new program, **`chief-view`**, runs on every machine. It publishes one JSON document about that
  machine, and answers only `GET`.
- One machine that is always on is also the **host**: it collects the other machines' documents, keeps
  the last one from each, and serves the web page.
- It contains no code that starts, stops or edits runs.
- Chief already collects sessions, runs and loops on each machine. `chief-view` does not collect them
  again; it carries what Chief wrote and shows it.

```text
 laptop                               always-on machine (the host)              phone or laptop
 chief's snapshot.json ─┐
 .github/roadmap/*.json ┴─ chief-view ──GET /machine──▶ chief-view ──GET /view──▶ browser
 cloud session ── git push ─▶ GitHub ◀── the host asks for the trackers
```

## Why a copy

A page could ask each machine itself, and there would be no central one to lose. That cannot answer the question
this view exists for, "where did every loop get to?", because the machine that knows is often a closed laptop.

The host is a copy and never an authority. Nothing is decided there, no machine reads from it, and
losing it loses only the last-seen documents, which the next round of collection rebuilds for every
machine that is awake.

## What is shown, and where it comes from

| What | Source on each machine |
|---|---|
| Roadmap items, rounds, scores, loop rows | `.github/roadmap/roadmap.json` (`chief.readme-tracker/v1`, or `v0`) in each listed repo. chief's collectors do not read this file by default, so `chief-view` does |
| Sessions, chief runs, their events, loop runs | chief's `snapshot.json` (`chief.portfolio/v1`). chief's own read-only daemon writes it every 30 seconds and renames it into place |

Without a snapshot a machine still shows its trackers, and says chief's observer is not running there.
A version this build does not know is shown as "not supported" for that source alone.

**Copied field by field, never whole.** The snapshot also holds competitor notes, ideas, research, prompts
and absolute paths. Each record is rebuilt from the fields named here, so a field chief adds later stays on
the machine until someone adds it to this table.

| Record | Fields carried | How it is tied to a listed repo |
|---|---|---|
| Tracker | `title`, `updated`, `waves`; per item `id`, `wave`, `title`, `status`, `category`, `target`, `note`, `doneAt`, `rounds`, `shots`; per loop `id`, `title`, `status`, `item`, `stage`, `round`, `harness`, `machine`, `summary`, `updatedAt` | It is in the repo |
| Session: `observations` of kind `native-session` | `id`, `provider`, `status`, `title`, `startedAt`, `endedAt` | `projectPath` is the repo, inside it, or inside one of its worktrees (the `worktree` observations give both paths) |
| chief run: kind `legacy-run` | `id`, `status`, `title`, `startedAt`, `updatedAt`; from `attributes` `processAlive`, `lastEvent`, `model`, `tasklists` | `projectPath`, as above |
| Event: kind `activity-event` | `id`, `status`, `updatedAt`; from `attributes` `runId`, `event`, `tasklist`, `story`, `refusal` | Its `runId`, see below |
| Loop run: `loopRuns` | `id`, `title`, `status`, `observedAt`, `startedAt`, `startedAtPrecision`, `runtime` | `project` is the folder name of exactly one listed repo |
| … its lanes and stages | `id`, `title`, `status`, `estimate`, `dependsOn`; lane `summary`, `progress`; stage `roundSummary`, `result.summary` | Its loop run |
| … its rounds | `id`, `number`, `status`, `phase`, `startedAt`, `completedAt`, `summary` | Its loop run |
| … its findings | `id`, `kind`, `severity`, `status`, `title`, `summary`, `links` | Its loop run |
| … its operator decisions | `id`, `status`, `title`, `question`, `requestedAt`, `resolvedAt`, `links` | Its loop run |

- The folders on the disk decide, not chief, which looks for repos only one folder deep. From where the record's
  folder really is, the first folder upwards that holds a repo is the one, and the record leaves only if that repo
  is listed and could be read. So a repo inside a listed one, a submodule included, keeps its records unless it is
  listed too. A worktree counts as its repo's while git's own link between the two holds, because another repo can
  take the folder's place.
- A folder that is gone says nothing about whose it was, so its records stay. The exception is a worktree that git
  still knows.
- A loop run names a project and no folder. When chief or the config knows two folders of that name, it is left out.
- **A record that cannot be tied to a listed repo is not carried.** Only the number left out is shown.
  That will include Codex sessions whose index gives no folder.
- Each record is read by itself, so one that is broken is counted and hides no other.
- **An event's `runId` is a chief run's `id` without its `chief:` prefix.** Finished runs need a memory: the
  runner deletes a run's file when it ends, and chief's snapshot does not say which repo an event belongs
  to. So `chief-view` looks every 30 seconds, whether or not anyone asks, writes each live run's id and repo to
  `~/.chief-view/runs.json`, and forgets an id once no snapshot has mentioned it for a day. A run that starts and
  ends while `chief-view` is not running, or between two of chief's snapshots, is left out, and counted.
- Nothing else in the snapshot is carried. In particular not `nativeSessions` and `events`, which repeat the
  observations without the path that ties them to a repo, nor `projects`, `roadmap` and `runs`.
- Of `runtime` these are carried: `activeSeconds`, `activeApproximate`, `pausedSeconds`, `pausedSecondsKnown`,
  `pauseReasons`, `summary`; of `progress`: `metric`, `completed`, `total`, `percent`, `passed`, `capped`; of
  `roundSummary`: `observed`, `void`, `current`, `cap`; of `dependsOn` and `links`: `laneId`, `stageId`, `roundId`.
- Any `id` containing `/` or `\` is replaced by its SHA-256, after a prefix like `chief:`, which stays. The same replacement is made wherever
  another record refers to it. Paths tie records to repos and go no further.
- `shots` are file names and captions. The images are not carried; the page links to them on GitHub.
- Never read: logs, progress notes, verify output, account files, `~/.chief/audit.log`.

Titles, notes and summaries are free text that people and agents wrote, and are carried as written. That is
why a repo must be listed before anything about it leaves the machine.

### The same repo on two machines

A repo is keyed by its `origin` address, reduced to `host/owner/name` in lower case with any user name or
token removed. A repo with no `origin` is keyed by machine and folder, and is never joined with another.

### Trackers on branches

A loop often commits its tracker to a branch: the one that wrote this page did. `chief-view` therefore
reads the tracker from the working tree, the local branches and the `origin/*` refs, without checking
anything out. A machine sends each different copy once, by content, with the branches that hold it: the
default branch and working tree always, and at most 20 others, newest commit first. The host does the choosing.

- **Items** come from one copy, the one with the newest `updated`; on a tie the default branch's, then the
  first branch by name. The view names its branch and says when the default branch differs. Two copies are
  never merged item by item: apart from `doneAt`, nothing records when an item's status last changed, so a merge would
  invent a state nobody wrote. `updated` also moves when only a loop row does, so with two active branches the
  view can switch between them; the branch name is what tells you.
- **Loop runs** can also arrive from two machines through git. The newest `observedAt` wins for each repo
  and `id`.
- **Loop rows** do carry a time. The newest `updatedAt` wins for each repo and lane, across every copy and
  every machine.
- **Every winning copy names the machine and branch it came from.** One machine could otherwise speak for
  another's repo without anyone noticing.

A cloud session cannot join the tailnet and its container disappears. It reaches the view by pushing to GitHub,
where the host reads the trackers itself:

- For each repo in `github`, once a minute, `GET /repos/{owner}/{name}` for the name of its default branch and
  `GET /repos/{owner}/{name}/branches`, 100 branches a page and five pages at most. Then the tracker file of each
  branch whose commit is new, the default branch first. GitHub answers `304` for what has not changed.
  A branch that could not be read keeps what was last read of it, and the repo's page says how many there are.
- A repo with more than 500 branches says on the page that some were not read. Its default branch always is.
- These copies join the others above, under the machine name `GitHub`. When there are more than 20 different ones
  it keeps the default branch and the 20 with the newest `updated`.
- It asks GitHub's API through `curl` rather than keeping a clone: a small host stores only the trackers, and `git`
  stays unable to use the network.
- The token is read from `~/.chief-view/github-token`, a file only its owner can read, and handed to `curl` on its
  standard input, so it is in no command line, log or document. It should be a fine-grained token with read-only
  access to the contents of the listed repos and nothing else. It is sent to `api.github.com` only.
- GitHub has no permission for one file, so **that token can read all the source code of every repo it lists**.
  Whoever takes over the host can too. Leave `github` empty to keep the source off it.

So the view needs no other machine to be awake to show the loops. A machine's own copies still show what was not
pushed.

### Time

Two kinds of time are kept apart, and the page says which it is showing.

- **When a machine was last heard from** is the host's own clock, so no other clock can affect it. A machine
  that stops answering keeps its last document, marked with when that was, never as live.
- **When the work last changed** is whatever clock wrote the record, which may be a cloud session's. It is
  shown as reported. A time more than five minutes ahead of the host's clock is marked as wrong, and that
  copy loses to every copy whose time is not.

A loop row that says `active` but has not changed for two hours is shown as "no update for 2 h", not as running.
A session or chief run is shown as running only from a snapshot less than two minutes old by the clock of the
machine that wrote it.

A session has no "last changed": for Claude, chief fills that field with the time it looked, so an old session
would always seem fresh. The page shows when a session started and ended.

## How it moves

The host asks. Every 30 seconds it sends `GET /machine` to each machine it lists, and builds its own
document in process. The document has a version, `chief.machine/v1`; the host shows a machine on
another version as "needs updating". chief rewrites its snapshot every 30 seconds even when nothing
happened, so the snapshot's age travels in a response header. The document changes only when a carried field
does, and otherwise answers `304`. The numbers left out are not news by themselves, so they can be a little old.

Asking was chosen over sending because it leaves no address that accepts data: no route takes a body, and no
machine holds a credential for another. A machine that has been taken over can still publish false records,
including for a repo that lives elsewhere, which is why the page names the source of each copy. Nothing in this
exchange lets it make another machine do anything; what it could do outside it is under "Three ways round".

It asks through `curl`, with fixed arguments: ignore any `.curlrc`, HTTPS only, follow no redirect, 10
seconds, 4 MB. Each machine is asked once at a time, and gives its repos six
seconds, all read at once: one on a disk that hangs is named and hides no other. A record of chief's whose folder
does not answer within a second, or whose repo's folder does not, is left out and counted, and that folder is not asked again until it answers. A machine sends the
newest 500 events of each repo. It keeps its document under 4 MB, and under 48 MB
once read into memory, by leaving out the oldest events first, then the
oldest sessions, runs and loop runs, then the oldest branch copies, and says how many it left out. A document that
is too long, half written, malformed or would take more memory than that is refused and the previous one stays, with
the reason shown. Many small values take far more memory than they take to send, so a host
adds up what a document would take before it reads it. A roadmap file is weighed too, wherever it comes from:
one over 8 MB in memory is not read, and a repo keeps its newest up to 32 MB.

The host keeps one file per machine, replaced by rename. It keeps no history: git has the trackers'
history and chief has the events'.

## Who can read it

Everything stays on the tailnet, as [remote-access.md](remote-access.md) describes. `chief-view` listens
on `127.0.0.1:8348` and is published with `tailscale serve --https=8443`, never Funnel. The tailnet policy
needs one new rule for that port.

Closed by default, in `~/.chief-view/config.json`, read on every request:

```json
{
  "repos": ["/Users/me/alpha"],
  "snapshot": "/Users/me/Library/Application Support/Chief Observatory/snapshot.json",
  "hosts": ["<the host's Tailscale node id>"],
  "readers": { "you@example.com": ["github.com/me/alpha"] },
  "github": ["me/alpha"],
  "machines": [{ "name": "laptop", "url": "https://laptop.tail1234.ts.net:8443" }]
}
```

- `repos`, `snapshot` and `hosts` belong to the machine being shown: what leaves it, and which devices may
  ask. `snapshot` defaults to where chief's desktop app writes it: the path above on a Mac, and
  `~/.local/share/chief-observatory/snapshot.json` on Linux. A chief run from a checkout writes it to
  `apps/portfolio/public/snapshot.json` there.
- `readers`, `github` and `machines` belong to the host: who sees which repo, and whom to ask. A repo with no `origin` is
  named `<machine>/<folder>`.

Identity comes from Tailscale's own lookup of the calling address. `hosts`
names a device, so the host may be a tagged server. **The host sees everything the machines send it**, and
a reader's repo list is enforced there, so the host must be a machine you would trust with all of it. A program
already on that machine can claim to be any reader. A web page cannot: a request whose
`Host` is not this machine's own name or `localhost` is refused, and no cross-origin header is ever sent.

| Route | For |
|---|---|
| `GET /health` | anyone who can reach it: up, and the version |
| `GET /machine` | the devices in `hosts` |
| `GET /view`, `GET /view/events` | the people in `readers`; the whole view, then a notice each time it changes |
| `GET` anything else | the web page, or `404` |

## Why it cannot reach a control verb

Starting a run, or saving a tasklist whose checks run later, is running code as you. Hiding buttons is not
isolation, and neither is a viewer role, because the code is still in the process that answers.
Each layer below holds without the others, and has a test that must fail when it is broken.

| Layer | Test |
|---|---|
| **The code is not there.** Of this repository's code `chief-view` links one other crate, `net/` (reading a request, caller lookup, SHA-256), which starts nothing and writes nothing. | `the_view_links_nothing_that_controls_runs`: `cargo tree` for `chief-view` holds those two and no other crate from this repo |
| **No route takes a write.** The method is checked before the path, and no request body is ever read. | `every_method_but_get_is_refused`, on every route |
| **It can start only `git`, `tailscale` and `curl`.** One module starts processes, from a list of those three. | `processes_start_in_one_place`: no other file in `chief-view` or the shared crate names a way to start one, and none opens a connection of its own: all it asks goes through `curl`. `only_these_programs_are_started`: a full collect and serve with recording stand-ins, `chief` among them and never called |
| **It writes only in `~/.chief-view`.** Git runs with `GIT_OPTIONAL_LOCKS=0` and an empty `GIT_ALLOW_PROTOCOL`, so it cannot fetch, and only as `for-each-ref`, `cat-file` and `config --get`, which run none of a repo's own helpers. | `the_machine_is_unchanged_afterwards`: a whole temporary home, repos included, hashes the same before and after, except `.chief-view` |
| **The page holds no control calls.** It is plain script inside the program. | `the_page_holds_no_control_calls`: it asks for `/view` and `/view/events` and nothing else, and names no way to send |

A page from a synced title cannot do more either: the view sends `Content-Security-Policy: default-src 'self';
frame-ancestors 'none'`, so text cannot become a script, and no other page can frame it.

What the layers cannot do is stop something else on the tailnet that runs code as you. Chief Cloud's old daemon, also
called `chiefd`, was that. It is retired, but [a machine that still has it installed](../guides/chief-view.md#remove-chief-clouds-old-chiefd)
still answers. An untagged device signed in as you counts as you to such a machine, so the host should be **tagged**, and
the tailnet policy should let that tag reach only port 8443. Chief's own `chiefd` listens on loopback only and has no
control route either.

Do not add a control route to `chief-view`: that it has none is the property this design is for.

## What this leaves out

- Starting, stopping, approving, merging or answering a decision from the page. A decision waiting on you
  is shown, with where to answer it.
- Notifications, history charts, and reading logs.
- Public access. `decide-relay` is still open and this does not answer it: the design uses the tailnet
  because it is what exists, and a relay would replace only how the host is published.

## The host

It will probably be a small thin client on the network. Nothing above depends on which machine it is, so the view is
built and tried without it: any one machine can be its own host. What a small one needs from the build:

- **No compiler on it.** `chief-view` is one self-contained Linux binary with the page inside, for x86-64 and ARM,
  copied over with its service file (`apps/view/build.sh`).
- **Few writes.** Documents are kept in memory and written at most every five minutes when they change, when a
  machine goes quiet (once a minute at most), and every 15 minutes otherwise, so that after a power cut "last heard from" is at most that
  far out. The log gets a line when a machine's state changes.
- **Its own tag,** as said above.

## What the operator decided (2026-12-25)

1. **Where the host runs:** probably a thin client on the network. It is not needed until the view is set up for real.
2. **Whether the host may ask GitHub:** yes. That puts a read-only token for the listed repos on it.
3. **Whether to delete the control verbs:** on 2026-12-27 the operator retired the daemon that had them, and
   they are gone.
