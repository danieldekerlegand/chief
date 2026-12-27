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
human table; they are never reported as zero.

## For a dashboard: `--prometheus` and `--otlp`

`--prometheus` prints the figures in Prometheus's text format, by repository and provider. **Chief serves and sends
nothing**: write them to a file, and let what you already run pick it up. For the textfile collector of Prometheus's
node_exporter, every five minutes from cron:

```sh
*/5 * * * * chief usage --days 7 --prometheus > /var/lib/node_exporter/chief.tmp && mv /var/lib/node_exporter/chief.tmp /var/lib/node_exporter/chief.prom
```

`--otlp` prints the same figures as OpenTelemetry metrics in OTLP/JSON, which a collector takes at `/v1/metrics`. One run as
a trace is [`chief events --otlp`](events.md#as-an-opentelemetry-trace-chief-events---otlp). Both need jq 1.6 or later.

| Figure | What it is | Also by |
|---|---|---|
| `chief_runs` | runs, by how they ended: the state of `run.finished`, or `running`, or `unfinished` for one that was killed | `outcome` |
| `chief_tasklists` | tasklists that were started, by the last end each came to in a run: `merged`, `verify-failed`, `rate-limited` and so on | `outcome` |
| `chief_run_seconds` | time that finished runs took | |
| `chief_last_run_end_timestamp_seconds` | when a run last finished | |
| `chief_agent_turns` | turns that an agent took | `model` |
| `chief_agent_turns_unmeasured` | those for which the provider reported neither tokens nor cost | `model` |
| `chief_agent_seconds` | time that turns took | `model` |
| `chief_input_tokens`, `chief_output_tokens`, `chief_total_tokens` | tokens | `model` |
| `chief_cost_usd` | cost | `model` |
| `chief_usage_limit_hits` | times that a provider said its limit was reached | |
| `chief_usage_limit_wait_seconds` | time spent waiting for it to lift, until the time that was named or until the work went on, whichever was first | |
| `chief_usage_limit_reset_timestamp_seconds` | the latest time that was named for it to lift | |

- **Every figure** has `repo`, the name of the repository's folder; `path`, because two folders can share a name; and
  `provider`, where the log says which.
- **A figure that was not reported has no line.** It is never a zero. Where only some turns were measured, the sum is of
  those, and `chief_agent_turns_unmeasured` says how many are not in it.
- **They are gauges, not counters**: each is a sum over the logs that chief still has, 14 days of them unless
  `CHIEF_EVENTS_KEEP_DAYS` says otherwise, or over `--days N`. So they can go down. Compare the figure itself, and do not
  take its `rate()`.

An alert on what a week cost, with `--days 7` as above:

```yaml
- alert: ChiefSpend
  expr: sum by (repo) (chief_cost_usd) > 100
```
