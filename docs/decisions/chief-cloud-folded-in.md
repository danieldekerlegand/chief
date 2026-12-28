# Decision: Chief Cloud's features move into Chief

> **Status:** Current · **Updated:** 2026-12-28 · **Owner:** chief

> **Supersedes** the notes of 2026-12-25 and 2026-12-26 in
> [Chief is the development-operations monorepo](portfolio-monorepo.md), which kept the two repositories separate, and what
> [the desktop decision](desktop-gui-decision.md) says about a view across machines belonging to Chief Cloud.

**Phase:** decided by the operator, 2026-12-28

Everything that only Chief Cloud had moves into this repository, its open work moves onto this tracker, and Chief Cloud is
then archived.

| Chief Cloud had | Now |
|---|---|
| `chief-view`, the read-only page of every machine's loops | [`apps/view`](../../apps/view/README.md) |
| `forge`, each phase of a change on its own model | [`apps/forge`](../explanation/forge.md) |
| Open tasks and decisions | [the tracker](../../.github/roadmap/roadmap.json), wave 9 |
| The daemon with remote control, and the older app | not moved: the operator retired both on 2026-12-26 and 2026-12-27 |
| Team roles, and spreading runs over accounts by what is left of each quota | not moved: they were parts of that daemon |

One question ends with the move: Chief Cloud's checks never ran, because GitHub refused them for a private repository without
billing. A public one needs none.

**What it changes.** The code was proprietary and is now public, under this repository's licence. Its history and its
private records stay in the archived repository.

**What it does not change.** The Bash runner needs neither of them. `chief-view` stays read-only and is a separate program on
purpose: it links nothing else of Chief's, and its tests hold it to that. Remote control of runs is still not a feature.
