# `chief usage`

> **Status:** Current · **Updated:** 2026-12-27 · **Owner:** chief

`chief usage` reads existing event logs and reports one row per run. It never calls a
provider or writes state.

```text
chief usage [--days N] [--repo PATH|--scope PATH] [--json|--prometheus|--otlp]
```

`--days N` keeps events from the last N days. `--repo PATH` (also `--scope`) includes
that repository and repositories below it, which makes a parent-directory report
possible. Without it, all logs on the host are included.

The JSON form is one document on stdout:

```json
{
  "chief": "usage",
  "scope": {"repo": null, "days": 7},
  "runs": [{
    "run_id": "…", "turns": 2,
    "usage": {"input_tokens": 10, "output_tokens": 5, "total_tokens": 15, "cost_usd": 0.25},
    "limits": {"incidents": 1, "wait_seconds": 60, "last_reset_eta": 180}
  }],
  "total": {"turns": 2, "input_tokens": 10, "output_tokens": 5,
    "total_tokens": 15, "cost_usd": 0.25, "limit_incidents": 1,
    "wait_seconds": 60, "last_reset_eta": 180}
}
```

Unavailable provider measurements are `null` in JSON and empty in the fixed-width
human table; they are never reported as zero. `wait_seconds` is `null` too when there was a limit and no wait of
known length. The table, the JSON and the figures below count the same turns, limits and waits.

## For a dashboard: `--prometheus` and `--otlp`

`--prometheus` prints the figures in Prometheus's text format, by repository and provider. **Chief serves and sends
nothing**: write them to a file, and let what you already run pick it up. For the textfile collector of Prometheus's
node_exporter, every five minutes from cron:

```sh
*/5 * * * * $HOME/.local/bin/chief usage --days 7 --prometheus > /var/lib/node_exporter/chief.tmp && mv /var/lib/node_exporter/chief.tmp /var/lib/node_exporter/chief.prom
```

It has to be the crontab of whoever runs chief, with a folder that they may write to. Cron does not look in `~/.local/bin` by
itself, so the line has the whole path; `jq` and `git` have to be on cron's `PATH`. When the command fails, or there are no logs, the
last good figures stay. `time() - node_textfile_mtime_seconds{file=~".*chief.prom"} > 900` tells you that they are old.

`--otlp` prints the same figures as OpenTelemetry metrics in OTLP/JSON, which a collector takes at `/v1/metrics`. One run as
a trace is [`chief events --otlp`](events.md#as-an-opentelemetry-trace-chief-events---otlp). Both need jq 1.6 or later.

| Figure | What it is | Also by |
|---|---|---|
| `chief_runs` | runs, by how they ended: the state of `run.finished`, or `running`, or `unfinished` for one that was killed, or that goes on where chief cannot see it, as in another container | `outcome` |
| `chief_tasklists` | tasklists that were started, by the last end each came to in a run: `merged`, `verify-failed`, `rate-limited` and so on | `outcome` |
| `chief_run_seconds` | time that finished runs took | |
| `chief_last_run_end_timestamp_seconds` | when a run last finished | |
| `chief_agent_turns` | turns that an agent took; a request that the provider refused, with nothing reported as spent and no story passed, is none | `model` |
| `chief_agent_turns_unmeasured` | those for which the provider did not report `of`: `tokens`, `cost` or `time` | `model`, `of` |
| `chief_agent_seconds` | time that turns took | `model` |
| `chief_input_tokens`, `chief_output_tokens`, `chief_total_tokens` | tokens | `model` |
| `chief_cost_usd` | cost | `model` |
| `chief_usage_limit_hits` | times that a provider said its limit was reached; an account with nothing left to spend is not one, and shows as the tasklist outcome `provider-unavailable` | |
| `chief_usage_limit_wait_seconds` | time that tasklists waited, up to when chief meant to try again, added up: four that wait an hour side by side make four hours | |
| `chief_usage_limit_retry_timestamp_seconds` | the latest time at which chief meant to try again | |
| `chief_unreadable_lines` | lines of the logs that could not be read, for the whole host and only when there are any | |

- **Every figure** has `repo`, the name of the repository's folder; `path`, because two folders can share a name; and
  `provider`, where the log says which.
- **A figure that was not reported has no line.** It is never a zero. Where only some turns were measured, the sum is of
  those, and `chief_agent_turns_unmeasured` says how many are not in it.
- **A turn that was stopped midway is in no figure**, and neither is what it cost: chief writes a turn down when it is over.
  After Ctrl-C or a kill, look for `chief_tasklists{outcome="unfinished"}`. So the cost of such a day is a lower limit.
- **A provider that prints no usage** leaves no way to tell a turn that hit a limit after an hour's work from a request that was
  refused at once. Chief counts neither, unless a story was passed in it.
- **When chief tries again is not when the limit lifts.** Chief takes the time from the provider's message where it can read
  one, and a time of its own where it cannot, and never waits more than six hours at once.
- **A wait can last longer than its figure.** Chief starts a tasklist again once nothing else is running, and that extra time is
  not in it. A wait of unknown length, as when the run was killed in the middle, is in `chief_usage_limit_hits` only.
- **`chief_input_tokens` is what the provider prints as input.** Claude prints what it read from or wrote to its cache
  elsewhere, and chief does not record that, so the figure can be far below what was sent. The cost has it all.
- **`--days N` counts what happened in those days.** Of a run or a wait that began before them, only the part inside counts.
  A run or a tasklist counts whole, by how it ended.
- **They are gauges, not counters**: each is a sum over the logs that chief still has, 14 days of them unless
  `CHIEF_EVENTS_KEEP_DAYS` says otherwise, or over `--days N`. So they can go down. Compare the figure itself, and do not
  take its `rate()`.

An alert on what a week cost, with `--days 7` as above:

```yaml
- alert: ChiefSpend
  expr: sum by (repo) (chief_cost_usd) > 100
```
