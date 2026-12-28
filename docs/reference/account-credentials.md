# Account credentials — running under a designated provider account

> **Status:** Current · **Updated:** 2026-12-27 · **Owner:** chief

By default a chief run spends **whatever account the invoking shell already carries**:
`engine/agent.sh` execs the provider CLI (`claude`, `devin`, `opencode`, `amp`, `codex`) and it
inherits the environment, so it authenticates the same way it would if you had typed
the command yourself.

That is the right default for one account and the wrong one for somebody with several, a CI
job or a container. Those need to say **which account this run uses**, without
the credential ending up in a log, a registry entry, or an `argv` some other user can
read out of `ps`.

The **account credential seam** is that designation. One knob, applied at exactly one
place:

```bash
chief run --account-env ~/.chief/accounts/pool-a.env --account-label pool-a
```

A run has **one account** from its start to its end. You name it as above, or you
[list your accounts](#let-chief-pick) once and chief starts each run on one that is open.
Chief does not store a credential, move a run to another account or spread runs evenly.

## The knob

| Form | Where it comes from |
| --- | --- |
| `chief run --account-env <file>` | the command line (wins over everything below) |
| `CHIEF_ACCOUNT_ENV_FILE=<file>` in `.chief/config` | the project's setting (wins over the environment) |
| `CHIEF_ACCOUNT_ENV_FILE=<file>` | the environment — how a headless/parent process sets it |
| `chief run --account-label <name>` / `CHIEF_ACCOUNT_LABEL` | the name the account is **reported** under (defaults to the env file's basename minus `.env`) |

A **file**, never a value on the command line: `chief run --api-key sk-…` would put the
secret in `argv`, where every user on the box can read it with `ps`. A path is not a
secret; the file it names is, and its permissions are yours to set (`chmod 600`).

A relative path is resolved against the cwd you launched from — the driver and its
workers run inside worktrees elsewhere, so a path that stayed relative would mean
something different by the time it was read.

## The file format

`KEY=VALUE`, one per line. Blank lines and `#` comments are skipped, a leading
`export ` is tolerated, and one layer of surrounding `"` or `'` quotes is stripped.
There is no expansion and no line continuation: a value is the rest of the line,
verbatim.

```sh
# ~/.chief/accounts/pool-a.env      chmod 600
ANTHROPIC_API_KEY=sk-ant-…
CLAUDE_CONFIG_DIR=/var/lib/chief/accounts/pool-a
```

The file is **parsed, never sourced**. `.`-ing it would execute whatever it contains
under the agent's privileges, and an env file is *data* handed to chief by an operator
or a parent process. Lines that are not assignments — and keys that are not legal
environment names — are ignored rather than run. Values are exported with the `export`
builtin, so they are never spliced into a command line.

A file that parses to **zero** pairs is an error, not a silent no-op: a typo'd file
must not read as "designated, but nothing applied".

## Where it applies — and where it deliberately doesn't

The credential env is applied **inside the subshell that execs the provider**
(`_run_provider` in [`engine/agent.sh`](../../engine/agent.sh)) and nowhere else:

| Phase | Environment |
| --- | --- |
| the agent turn (the provider CLI) | inherited **+ the designated file** |
| git — checkout, commit, rebase, merge | chief's own, unchanged |
| `.chief/verify.sh` (and a tasklist's own `verify` commands) | chief's own, unchanged |
| the iteration hook, warmups | chief's own, unchanged |
| the driver, the scheduler, `chief ps`/`monitor`/`events` | chief's own, unchanged |

That boundary is the point. A credential that reached the verify hook or the iteration
hook would be one arbitrary project script away from a commit, a build log, or an
upload — and none of those phases need an account to do their job. `engine/driver.sh`
`export -n`s the designation so only the explicit hand-off to `agent.sh` carries it.

**With no designation, nothing changes.** The provider inherits the environment exactly
as it did before the seam existed.

## Loud failure, never a silent fallback

A designated file that is missing or unreadable **fails the launch**, before any
worktree, any agent turn, any commit:

```
--account-env: no readable credential env file at /etc/chief/pool-a.env
```

Both `bin/chief` (at launch) and `engine/driver.sh` (so a direct driver invocation
behaves identically) check it; `engine/agent.sh` re-checks before each turn, in case the
file went away mid-run.

The alternative — quietly falling back to the inherited account — is the failure worth
being loud about: it spends *someone else's* quota, and you would only find out from a
bill or an exhausted account.

## What is reported, and what never is

The **designation** is public; the **values** are not. Chief publishes which account a
run spends so an operator can see it, and never publishes what that account is:

| Surface | Carries |
| --- | --- |
| run registry (`$CHIEF_RUNS/<pid>.run`) | `account=<env-file path>` · `accountlabel=<label>` |
| `chief ps` / `chief monitor` | an `acct:<label>` segment on the run header |
| the event stream (`run.started`) | `run.account`, the label, and `run.account_env`, the env file's path; the label is in `detail` too |
| `chief run --headless` summary JSON | `account:{label,envFile}` (both `null` when undesignated) |
| `CHIEF_VERBOSE` / `chief run -V` trace | `account=<label> env=<path>`, plus the **count** of variables applied |
| per-iteration logs (`chief logs`), `*.live.json`, `.chief/state/`, commits | nothing about the account's values |

The one place a credential value exists in a chief variable is `_apply_account_env`,
which suppresses `xtrace` around its body — otherwise `bash -x` (or an inherited
`SHELLOPTS`) would echo every `export KEY=VALUE` into the per-iteration log that
`chief logs` serves.

[`test/account-env.sh`](../../test/account-env.sh) pins all of this: a scripted fake
provider reports the variables it actually received, the verify hook reports what *it*
saw, and a single token planted in both credential values is then grepped for across
the run registry, the live records, the logs, the worktrees and `.chief/state`.

## Per-provider credentials

Chief exports the names your file gives it, verbatim — it does not know or validate
what any provider CLI reads. The authoritative list is always that CLI's own
documentation. The common shapes:

| Provider | What a designated account usually means |
| --- | --- |
| `claude` | `CLAUDE_CONFIG_DIR` — point Claude Code at a **separate config/OAuth home**, which is how you switch between subscription logins; or `ANTHROPIC_API_KEY` for API-key billing |
| `opencode` | the provider credential its configured backend reads (`ANTHROPIC_API_KEY`, `OPENAI_API_KEY`, an OpenAI-compatible `OPENAI_BASE_URL` + key — see [`docs/guides/local-inference-preset.md`](../guides/local-inference-preset.md)), and/or `XDG_CONFIG_HOME` to swap its `opencode/` auth store |
| `devin` | its API/session credential, and/or the config home its `devin` CLI login is stored under |
| `amp` | its API key (`AMP_API_KEY`) and/or its config home |
| `codex` | its API key (`OPENAI_API_KEY`) and/or its config home (`CODEX_HOME`) |

Two rules make the "and/or config home" case work: put **every** variable that account
needs in one file (there is no merging of designations), and remember the seam only
sets environment — a CLI that stores auth in a fixed, unconfigurable path cannot be
switched this way, and needs one container or one user per account instead.

## Let chief pick

List the accounts of this machine in `~/.chief/accounts.list`, or `$CHIEF_PREFIX/accounts.list` where that is set, one on a line and the one you like best first: a name,
the provider, and the whole path of its env file. A `-` in place of the path is the login that is there anyway.

```
# name    provider  env file
main      claude    -
pool-b    claude    ~/.chief/accounts/pool-b.env
work      codex     /srv/keys/codex-work.env
```

`chief run` then starts on the first account of its provider that is open, and says so:

```
accounts: main is at its usage limit until about Tue 14:30
accounts: this run is on pool-b
```

- **What it knows** is what chief wrote down itself: the [event log](events.md) of a run has the run's account and every
  usage limit that it hit. A run that chief only suspects of having hit one does not count. Nobody is asked, so a limit that you hit outside chief is not known, and the run finds out.
- **Shut** is an account whose limit has not lifted yet, by the time at which chief meant to try again: the one the
  provider named, or an hour where it named none, and never more than six. So a weekly limit is tried again after six
  hours. An account that was refused because nothing is left to spend, or because its credential is wrong, is shut for six
  hours too. Work that went on afterwards, with a story passed or something spent, opens it earlier: on the same tasklist, or in a
  later run on that account.
- **When all are shut**, chief says which opens first and starts there. The run then waits as any run at its limit does.
  When all of them were refused, nothing says which opens first: the run tries the first again, and stops if it is refused.
- **An account that you name wins**, open or not. `--account-label pool-b` takes `pool-b` from the list; a name that is not
  listed is only a name, which chief says, and the run is on the login that is there. `--account-env` beats the list, and so
  does its setting, unless a flag names a listed account.
- **`--local`, or any other preset, does not use the list**: it brings an endpoint and a key of its own, and what
  happens there says nothing about an account.
- **Without a list, nothing changes.** The same holds when it has no account for the run's provider.
- **A list that cannot be used stops the run** before it begins, with the line that is wrong: chief never falls back to an
  account you did not choose. That includes an env file that is not there.
- **No credential is read here.** Chief looks whether the env file is there, and opens it only for the agent's turn, as above.
- **An account is known by its env file**, whatever name a run had and however its path was written: a link
  and what is behind it are one account. What counts is the file that was behind the link when the run
  began, so you may point the link at another account. Keep the files themselves where they are. Containers that share a runs folder share what is known,
  so give their accounts different paths. A run without an env file counts for the `-` line.
- **A run inside an agent's turn** keeps the account of the run around it, unless its own project names an env file. It uses
  the list only when the run around it had no account.
- The list can be elsewhere, with `CHIEF_ACCOUNTS_FILE`. `chief run -n` shows what would be picked.

Two runs that start at the same time pick the same account. A run that hits its limit stays on its account and waits.

## See also

- [`docs/guides/providers.md`](../guides/providers.md) — the provider seam this hangs off.
- [`docs/guides/headless-invocation.md`](../guides/headless-invocation.md) — the summary JSON that
  reports the account back.
- [`docs/reference/events.md`](events.md) — `run.started` and the rest of the stream.
- [`docs/guides/monitoring.md`](../guides/monitoring.md) — the run registry `chief ps` reads.
