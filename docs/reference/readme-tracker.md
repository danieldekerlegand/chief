# The README tracker (`chief track`)

> **Status:** Current · **Updated:** 2026-12-24 · **Owner:** chief

A repository's roadmap, its loops and their scores, drawn at the top of its own README. The state is one
JSON file; the section and its bars are rendered from it and never edited by hand.

| File, in the tracked repository | What it is |
|---|---|
| `.github/roadmap/roadmap.json` | The state, in the [`chief.readme-tracker/v1`](../../packages/contracts/readme-tracker.schema.json) contract |
| `.github/roadmap/*.svg` | One segmented bar per wave, and one overall |
| `README.md`, between the `roadmap:start` and `roadmap:end` markers | The rendered section |
| `scripts/roadmap-tracker.mjs` | The vendored renderer, so the repository's own CI can check the section without chief |

## Commands

`chief track <command>` runs chief's renderer on the repository you are in. It needs Node 18 or later and
no `.chief/config`. The vendored copy takes the same commands, except `init`, `vendor`, `skill`, `hooks`, `follow` and the drift half of
`--check`, as `node scripts/roadmap-tracker.mjs <command>`.

| Command | Does |
|---|---|
| `chief track` | Render the README section and the bars |
| `chief track --check` | Exit 1 when the section or a bar is stale, or when the vendored renderer has drifted from chief's |
| `chief track init` | Start a tracker: an empty state, the loop brief `LOOP.md`, the critics' rubrics, and the renderer. A file that exists is kept |
| `chief track vendor` | Copy chief's renderer into the repository, byte for byte |
| `chief track follow <folder>` | Have Chief Observatory read the repositories in that folder. It changes `workspace.root` in the observatory's own settings, and nothing in a repository |
| `chief track set <id> <status> [--note …]` | Move an item |
| `chief track round <id> [--score N] [--blockers N] [--majors N] [--note …]` | Record a critic's round |
| `chief track loop <lane> [--status …] [--item <id>] [--round N] [--stage …] [--harness …] [--machine …] [--summary …] [--title …]` | Report what a loop is doing |
| `chief track shot <id> --before <path> --after <path> [--caption …]` | Show a before/after pair, PNG or JPEG. The images may be anywhere: they are copied in, and shrunk when wider than 1400 px or larger than 2 MB (with `sips`, ImageMagick or ffmpeg) |
| `chief track add <id> --wave N --title … [--status …] [--category …] [--source …] [--note …] [--target N]` | Add an item |
| `chief track checks [--sha <commit>] [--dry-run]` | Show a pushed commit's loops [on GitHub](#on-github) |
| `chief track comment [--pr <number>] [--dry-run]` | Say on a pull request what it changes in the tracker, [in one comment](#on-a-pull-request) |
| `chief track link <id> [--issue <number\|none>] [--dry-run]` | Open an issue for an item, tie it to one that exists, or let go of it. Run again, it says which it is |
| `chief track sync [--dry-run]` | Bring linked items, their [issues and a board](#issues-and-a-board) in line, both ways |
| `chief track merge [--take ours\|theirs]` | Settle a git [merge conflict](#two-branches-one-tracker) in the tracker |
| `chief track run <start\|stage\|round\|evidence\|report\|ask\|answer\|finish> <lane> …` | Write [one status file per run](loop-runs.md) of a loop. It needs no tracker |
| `chief track skill` | Give the repository a Claude Code skill that writes those files |
| `chief track hooks` | Have Claude Code itself say when a loop's session [stops, fails or ends](loop-runs.md#when-the-session-stops) |

A command that would leave the state unsound (an unknown status, a wave or item that does not exist, an
option it does not take) exits 2 and changes nothing.

`chief track init` starts one with a single wave. Edit `waves` in `.github/roadmap/roadmap.json` by hand (the
[fixture](../../packages/contracts/fixtures/readme-tracker.json) shows every field), then `chief track add`
the items. `LOOP.md` is the standing brief a long-running loop follows: chief's own rules, with a last
section, *This repo*, for you to fill in. It hands each critic one of three rubrics, in
`.github/roadmap/rubrics/`: [code](../../.github/roadmap/rubrics/code.md),
[UI](../../.github/roadmap/rubrics/ui.md) or [research](../../.github/roadmap/rubrics/research.md).

## Vocabulary

- **Items:** `todo` · `in-progress` · `review` · `decision` (waiting on the operator) · `blocked` · `parked` · `done`.
- **Loops:** the [`chief.lane/v1`](../../packages/contracts/lane.schema.json) words: `queued` · `active` ·
  `paused` · `blocked` · `complete` · `incomplete` · `cancelled`.

A loop's `updatedAt` is when it last *reported*. An `active` loop that stopped reporting is still `active`
in this file, so a reader shows the age beside the status rather than inferring that the loop died.

## On GitHub

`chief track checks` puts one line per loop beside a commit's other checks: its status, item, stage and
round, the item's last score, and when the loop last reported. It reads the state **in that commit** (`HEAD` unless `--sha` names another), so what is not
committed is not shown, and the commit has to be pushed first. It goes through the
[`gh`](https://cli.github.com) CLI, whose sign-in decides who may do this.

It publishes to the repository whose remote holds the commit, `origin` before any other, so a fork's loops stay
on the fork. With several remotes, it has to know which one holds the commit: a shallow clone may not.
`GH_REPO=owner/repo` (or `host/owner/repo`) names the repository and decides over all of this, except in Actions, which publishes to
its own repository. Every line it prints says which it was.

| Run | Makes | A `complete` loop | Every other status |
|---|---|---|---|
| In GitHub Actions | A check run `loop/<lane>`, with the summary and the last ten rounds, newest first | success | neutral |
| Anywhere else | A commit status `loop/<lane>`, one line | success | pending |

No loop makes a commit red, a blocked one included; the workflow below fails only when the state in the
commit is one that `chief track` would refuse. A pending status leaves the commit's dot yellow. A
loop that is `complete` or `cancelled` is shown for a day after its last report, then left out.

### On a pull request

`chief track comment` keeps one comment on each open pull request that holds `HEAD`, or on `--pr <number>`. It compares the
tracker at the pull request's pushed head with the commit it branched from, and shows:

- each item that changed: its status, its note, its last five rounds, and the newest before/after pair added here;
- what the loops that reported there said last;
- the items that were added, still to do, or taken off.

In a very large pull request, items that no longer fit in a comment are only named, and past 200 of a kind counted.

Run again, it edits that comment if you wrote it. If you may write to the repository, it also edits one that a bot
wrote, or somebody else who may. A pull request that changes nothing in the tracker gets none. A note never notifies
anyone: `@name` and `#12` are shown as text, though a full link stays a link. `--dry-run` reads from GitHub, prints
the comment and sends nothing.

The workflow below runs it on every push that changes the state, and when a pull request is opened. It leaves out
pull requests from forks, and one that has conflicts when it is opened, until the next such push. Run the command by
hand for those; from a fork, as `GH_REPO=owner/repo chief track comment --pr <number>`.

### On every report

Commit this as `.github/workflows/loops.yml`. It needs the vendored renderer, not chief, and uses a minute of
Actions time per job each time the state changes:

```yaml
name: loops
on:
  push:
    branches: ['**']
    paths: ['.github/roadmap/roadmap.json']
  # Later pushes are seen above, also while the pull request has conflicts.
  pull_request:
    types: [opened, reopened]
    paths: ['.github/roadmap/roadmap.json']
permissions:
  contents: read
  checks: write
  pull-requests: write
jobs:
  checks:
    if: github.event_name == 'push'
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - run: node scripts/roadmap-tracker.mjs checks
        env:
          GH_TOKEN: ${{ github.token }}
  comment:
    # A pull request from a fork gets a token that may not write.
    if: github.event_name == 'push' || github.event.pull_request.head.repo.full_name == github.repository
    runs-on: ubuntu-latest
    concurrency: loops-comment-${{ github.head_ref || github.ref_name }}
    steps:
      - uses: actions/checkout@v4
      - run: node scripts/roadmap-tracker.mjs comment
        env:
          GH_TOKEN: ${{ github.token }}
```

On GitHub Enterprise Server, `gh` reads the token from `GH_ENTERPRISE_TOKEN` instead of `GH_TOKEN`.

## Issues and a board

An item is tied to a GitHub issue only when you ask for it, with `chief track link <id>`. `chief track sync` then
keeps the two in line. Run it by hand, or let a loop run it before it picks its next item; what it changes in the
tracker is yours to commit. Other issues are never touched.

| On GitHub | In the tracker |
|---|---|
| An open issue with the label `roadmap` that is no item yet | Becomes a `todo` item, `issue-<number>`, in the last wave: a `fix` when it is labelled `bug`, a `feature` otherwise. Its text is not copied |
| A person moves the card of a linked item | The item takes that status |
| The issue of a `todo` item has a card already when `sync` first sees it | The same. Any other item keeps its status, and the card moves |
| The card goes to *Done* or comes from there, or the issue is closed or opened again | Nothing changes: `sync` says so, and you decide. GitHub does all of it by itself, for one when a pull request that names the issue is merged |
| The issue is deleted, was transferred, or belongs to the repository this one was forked or copied from | The item is left alone, and `sync` exits 2, until `chief track link <id> --issue <number>` or `--issue none` settles it |

| In the tracker | On GitHub |
|---|---|
| The status, scores or note of a linked item change | The first part of an issue that `link` opened is rewritten. What people write above or below it stays, and so does all of an issue that was there before |
| An item is `done` | Its issue is closed, once: when somebody opens it again, `sync` says so and leaves it |
| An item has another status | Its card moves to that column; an issue without a card gets one. A card that you archive or take off the board is left alone until the item changes. Then one that is gone comes back, and one that GitHub still lists as archived stays so, and `sync` says it |

When a card was moved and the item changed as well since the last sync, the tracker decides, and `sync` says so.
Where neither changed, nothing is done. Many boards move a card that was just added into *Todo* by themselves, so the
first such move of a card that `sync` made is put back; the sync after that one notes that the card has settled.

`sync` runs on one branch, the default one, and only when it holds what GitHub has: two branches with two states of
an item would undo each other. Commit and push what it changed, since it remembers there what both sides last
agreed on. `link` works on any branch. An issue it opened is found again by its label, when who opened it may write to the repository, so an item may be linked on a branch
that is not merged yet. In a fork, name the repository that is meant, as `GH_REPO=owner/repo chief track link …`; `--dry-run`
says which it would be.

The board is optional. Name it, or another label, wave or branch, in `.github/roadmap/roadmap.json`:

```json
"extensions": { "github": { "label": "roadmap", "wave": 3, "board": "octocat/7", "branch": "main" } }
```

`octocat/7` is the Projects board at `github.com/users/octocat/projects/7` or `github.com/orgs/octocat/projects/7`.
`gh` needs leave for it once: `gh auth refresh -s project`; the token that Actions hands out never has it. Columns are the options of the board's *Status* field. Each
status goes to the first of these that the board has, whatever the case, and needs one of them:

| Status | Column |
|---|---|
| `todo` | *Todo*, *Backlog*, *Ready* |
| `in-progress` | *In progress*, *Doing* |
| `review` | *Review*, *In review*, else as `in-progress` |
| `decision`, `blocked` | *Decision*, *Blocked*, else as `in-progress` |
| `parked` | *Parked*, else as `todo` |
| `done` | *Done*, *Completed* |

So GitHub's own three columns are enough. A card moved to a shared column becomes the first status in this table that
goes there, and one moved to a column that no status goes to leaves the item as it is, and `sync` says so.

Anyone who may label an issue can add an item this way, and anyone who may edit the board can move one. Two
trackers in one repository need a label each. When a merge leaves two items on one issue, `sync` leaves both alone and
says so.

## Two branches, one tracker

Two branches that both report to the tracker conflict when they meet: each has drawn the section and the bars its
own way. In the middle of the merge, rebase or cherry-pick, run

```bash
chief track merge
```

It takes git's three versions of the state and joins them item by item. What only one side added or changed is kept.
Rounds and shots of both sides stay, in the order they happened, and of two reports on one loop the newer one counts.
Where both put waves or items in a new order, that of *ours* counts.
Then it draws the section and the bars anew and stages them, and you go on with `git merge --continue` or
`git rebase --continue`. A rebase stops once for every commit that conflicts, and takes the command each time.

Where both sides say something different of the same thing, such as two statuses for one item, or an item in a wave that
the other side removed, it names every such
place, changes nothing and exits 2. Then either settle `roadmap.json` by hand, `git add` it and run it again, or let `--take ours` or
`--take theirs` decide all of them. An item whose wave is gone then goes back to the wave the chosen side has it in;
one the chosen side never had goes with the wave, and the command says so. *Ours* is what `HEAD` has: in a rebase, that is the branch you rebase onto. A
conflict anywhere else, in the README too, is left to you, and so is a README that one side removed or that git was told not to join
(`README.md -merge`). So is whether to have a tracker at all, where only one side
does.

Where both sides start a tracker and git is set to `merge.conflictStyle=diff3`, the README's section is written twice, and
the command asks you to settle that by hand first.

GitHub cannot do this by itself. A pull request with such a conflict says so until its branch has taken in its base.

## Keeping copies identical

chief's `scripts/roadmap-tracker.mjs` is the original. A repository's copy is byte-identical or it is
drift: `chief track --check` compares the two and names the fix. Change the original here, then run
`chief track vendor` in each repository. In chief's own checkout the file is the original: `chief track`
runs that one, and `vendor` refuses.

A repository whose state still says `chief.readme-tracker/v0` needs no migration. The shape is the same,
and the next command that writes the file updates the version.

## Every repository on one page

The portfolio collector reads the tracker of each repository it scans into the snapshot's `trackers`, and
`npm run portfolio:board` renders them as one page. Both only read. Each item's critic rounds are also
there as [`chief.round/v1`](../../packages/contracts/round.schema.json) records, under `rounds`, so a score
reads the same whether a README tracker or a loop run reported it. A round whose score, target, blocker or
major count was not recorded is `unknown` unless one of the others already fails it.
See [the portfolio console](../../apps/portfolio/README.md).

## Validating

```sh
python3 collectors/gauntlet/validate_tracker.py path/to/.github/roadmap/roadmap.json
```
