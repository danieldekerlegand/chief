# Chief Portfolio

The portfolio console is a read-only projection over repository-owned roadmaps, Chief tasklists,
Git activity, private research records, and external agent-run trackers. It is intentionally not a
second project manager: it does not edit a project's roadmap or schedule work.

The first screen answers three questions: which loops run, which wait on you, and how far along each is.
Every loop opens to its lanes and stages, the score of each round against its bar, a timeline, and its
before/after pictures. Something a source does not report reads as "Not reported", never as zero, and a
loop that says it runs but has been silent for a day is listed as gone quiet.

`model.js` turns a snapshot into loops, decisions, sessions and projects; `parts.js` draws the pieces and
`observatory.js` the screens. There is no build step. Pictures come from chiefd, so a plain static server
shows everything else. A decision's page also gives the commands that answer it, to copy: Chief runs none of them. Keys: `/` finds anything, `j` and `k` move, `Enter` opens, `Esc` goes back.

To see it full without any of your own data:

```sh
node apps/portfolio/demo/demo.mjs /tmp/chief-demo
python3 -m services.chiefd --snapshot /tmp/chief-demo/snapshot.json --database /tmp/chief-demo/history.sqlite3 --no-collect
```

```sh
cp collectors/portfolio/portfolio.example.json collectors/portfolio/portfolio.json
npm run portfolio:collect
npm run portfolio:serve
```

`npm run portfolio:serve` collects once and starts [chiefd](../../services/chiefd/README.md) on port 4173, which keeps its history in a small
database in your user data folder.

`npm run portfolio:board` collects anew and writes the snapshot as one Markdown page, `apps/portfolio/board/README.md`:
every repository's roadmap bar, the open loops with how long ago each reported, the decisions waiting on
the operator and the latest before/after images. The page quotes private repositories, so that directory is
ignored by Git; pass `--out` a directory in a private repository to read it on GitHub. A repository joins
the board by having a [README tracker](../../docs/reference/readme-tracker.md). A tracker that cannot be
read is listed with the reason and question marks, never as zero, and a repository without one is named. The loops are
those of the trackers, the tracker sites, the run files, the `state.json` and `ledger.json` files below
`observers.trackerRoots` and chief's own live runs (`observers.chiefRuns`). A tasklist that a chief run parked for you
is listed as waiting, with its age, until a later run says something else of it. A tracker written as prose, such as
`RUNNING.md`, and folders whose name starts with a dot are not read, unless a pattern names the folder. Single
Claude, Codex and OpenCode sessions are in the observatory only.

The Market screen shows what changes around each project: its rivals with a verdict, the nearest threat (the one whose
work is most urgent), and what to do first. A project opens in place, with each question, its suggested answer and a
button that copies it. The feed lists
every verdict by day, new ones first, for one project, verdict or kind; the filters are in the address. Its own page adds what the project says of itself that a rival has made untrue or
contested. There each question lists its choices, the suggested one first, and picking one copies the question with that answer.
Claims and rivals carry the number of the work that answers them, and those of the open one are lit. The heading counts new verdicts, work, priorities and questions since you last marked it as
read, or since your first look, which your browser remembers. A question that is only reworded is not counted. It reads
`private.market`, one `chief.market/v1` file a private workspace writes, or `portfolio/market.json` in that workspace
when no file is named, and is empty without one. A record that breaks its format is not read in part: the last whole one stays, with its date, what is wrong and a repair to copy. `workspace.system`, a `name` and a list of `projects`, puts projects that work as one system above the rest.
`workspace.links`, a list of a `name` and a `url`, adds other tools below the views.

`trackers` names sites of `<page>/state.json` files. Each page is one entry, and so is every row of a
page's `runs`; a page takes its status from its rows. `project` says which project a site's loops belong to.
A status, a count or a file that cannot be read is reported as unknown or named on the Sources page.

`private.loopRuns` is one glob or a list of them, each relative to `private.root` unless it is absolute
or starts with `~`. Loops write such files with [`chief track run`](../../docs/reference/loop-runs.md). A matching file that is not a valid `chief.loop-run/v1` manifest is named, with the
reason, on the Sources page.

`portfolio.json` is local configuration and may point at private repositories. Generated
`snapshot.json` contains local paths and private summaries and is ignored by Git.
