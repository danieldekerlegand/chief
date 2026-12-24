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
no `.chief/config`. The vendored copy takes the same commands, except `init`, `vendor`, `follow` and the drift half of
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
| `chief track shot <id> --before <path> --after <path> [--caption …]` | Show a before/after pair. The images may be anywhere: they are copied in, and shrunk when wider than 1400 px or larger than 2 MB (with `sips`, ImageMagick or ffmpeg) |
| `chief track add <id> --wave N --title … [--status …] [--category …] [--source …] [--note …] [--target N]` | Add an item |
| `chief track checks [--sha <commit>] [--dry-run]` | Show a pushed commit's loops [on GitHub](#on-github) |
| `chief track comment [--pr <number>] [--dry-run]` | Say on a pull request what it changes in the tracker, [in one comment](#on-a-pull-request) |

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
