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
no `.chief/config`. The vendored copy takes the same commands, except `vendor` and the drift half of
`--check`, as `node scripts/roadmap-tracker.mjs <command>`.

| Command | Does |
|---|---|
| `chief track` | Render the README section and the bars |
| `chief track --check` | Exit 1 when the section or a bar is stale, or when the vendored renderer has drifted from chief's |
| `chief track vendor` | Copy chief's renderer into the repository, byte for byte |
| `chief track set <id> <status> [--note …]` | Move an item |
| `chief track round <id> [--score N] [--blockers N] [--majors N] [--note …]` | Record a critic's round |
| `chief track loop <lane> [--status …] [--item <id>] [--round N] [--stage …] [--harness …] [--machine …] [--summary …] [--title …]` | Report what a loop is doing |
| `chief track shot <id> --before <path> --after <path> [--caption …]` | Show a before/after pair. The images may be anywhere: they are copied in, and shrunk when wider than 1400 px or larger than 2 MB (with `sips`, ImageMagick or ffmpeg) |
| `chief track add <id> --wave N --title … [--status …] [--category …] [--source …] [--note …] [--target N]` | Add an item |

A command that would leave the state unsound (an unknown status, a wave or item that does not exist, an
option it does not take) exits 2 and changes nothing.

A repository starts with a hand-written `.github/roadmap/roadmap.json` holding its `project`, `waves` and
`items`, as in the [fixture](../../packages/contracts/fixtures/readme-tracker.json). `chief track` then adds
the section to the README.

## Vocabulary

- **Items:** `todo` · `in-progress` · `review` · `decision` (waiting on the operator) · `blocked` · `parked` · `done`.
- **Loops:** the [`chief.lane/v1`](../../packages/contracts/lane.schema.json) words: `queued` · `active` ·
  `paused` · `blocked` · `complete` · `incomplete` · `cancelled`.

A loop's `updatedAt` is when it last *reported*. An `active` loop that stopped reporting is still `active`
in this file, so a reader shows the age beside the status rather than inferring that the loop died.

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
