# Chief Portfolio

The portfolio console is a read-only projection over repository-owned roadmaps, Chief tasklists,
Git activity, private research records, and external agent-run trackers. It is intentionally not a
second project manager: it does not edit a project's roadmap or schedule work.

The Gauntlets view projects Rosetta's compendium as run history and proposed backlog. Proposed
loops remain approval-required; live execution state continues to come from trackers and Chief's
event stream.

```sh
cp collectors/portfolio/portfolio.example.json collectors/portfolio/portfolio.json
npm run portfolio:collect
npm run portfolio:serve
```

`npm run portfolio:board` writes the same snapshot as one Markdown page, `apps/portfolio/board/README.md`:
every repository's roadmap bar, the open loops with how long ago each reported, the decisions waiting on
the operator and the latest before/after images. The page quotes private repositories, so that directory is
ignored by Git; pass `--out` a directory in a private repository to read it on GitHub. A repository joins
the board by having a [README tracker](../../docs/reference/readme-tracker.md). A tracker that cannot be
read is listed with the reason and question marks, never as zero.

`private.loopRuns` is one glob or a list of them, each relative to `private.root` unless it is absolute
or starts with `~`. A matching file that is not a valid `chief.loop-run/v1` manifest is named, with the
reason, on the Sources page.

`portfolio.json` is local configuration and may point at private repositories. Generated
`snapshot.json` contains local paths and private summaries and is ignored by Git.
