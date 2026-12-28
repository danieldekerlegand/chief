# forge — each phase of a change on its own model

> **Status:** Current · **Updated:** 2026-12-28 · **Owner:** chief · **Verified against:** `apps/forge/forge`, `test/forge.sh`

`forge` takes one change through six phases: scope, research, architect, plan, execute and review. Each phase reads one
file, writes one file, and can use a different model. The idea is that a strong model earns its cost on research,
architecture and review, and is wasted on carrying out a well-specified plan. **That idea has not been measured yet.**

It works between runs of `chief`, never inside one: phase 3 must produce a roadmap that `chief gen` accepts as it is.

Write what you want in `.forge/my-change/00-intent.md`, which is what phase 0 would produce, and start from phase 1:

```bash
apps/forge/forge run --run-id my-change --provider <command> --profile balanced --profiles my-profiles.json --from 1
```

`chief` has to be on your `PATH`. A profile names a model for each phase. Those in `apps/forge/profiles.json` say only `free` and
`strong`, so copy the file and put your provider's own model names in it, or use `--model <name>` for every phase.

It stops after the plan, so that you can read it. To go on without paying for the first phases again:

```bash
apps/forge/forge run --run-id my-change --provider <command> --profile balanced --profiles my-profiles.json --from 4 --approve
```

The provider is a command that takes `--model <name>`, reads the prompt on standard input and writes the answer to standard output.
Everything goes in `.forge/<run-id>/`, with one line per call in `invocations.ndjson`: phase, model, time, exit status, and tokens
where the provider reports them. They are never estimated.

## What it will not do

- **Spend on a gate that cannot fail.** Before phase 4 it breaks each toolchain on purpose and runs the project's gate. A
  gate that still passes stops the run. So does a test suite that cannot be found. So does a line `exit 0` in
  `.chief/verify.sh`, even as its last one, which is how the one from `chief init` ends: leave that line out.
  `--allow-unproven-gate` overrides all three, and the override is recorded.
- **Send your files anywhere without being told to.** See [the supporting-material contract](../reference/forge-supporting-material-contract.md).
- **Act as an LLM gateway.** Subscriptions are signed in through each provider's own command-line tool, and a gateway that
  routes API keys cannot carry them.

## The experiment, not yet run

Profiles in `apps/forge/profiles.json` are guesses until this is done. Six tiers across five phases is 7,776 combinations,
so the ladder changes one thing at a time:

| Step | What | What it answers |
|---|---|---|
| E1 | Phase 3 alone, on every model | Which models can write a roadmap that `chief gen` accepts. Cheap: nothing is executed |
| E2 | The whole run twice: everything on the cheapest tier, then everything on the strongest | Whether the range is wide enough to matter |
| E3 | From the cheapest, one phase at a time on a stronger tier | Which phase's upgrade buys the most |
| E4 | The best choice per phase, as one profile | Whether the parts still work together |

The expectation, written down first so that the result can contradict it: phases 2 and 3 matter most, and phase 4 hardly at all
above some floor. If no phase shows a real gap, the profiles should become one.

- **Every measure needs a judge that is not a model:** does `chief gen` accept it, does the gate fail when broken, did it merge
  without help, does `chief quality ratchet` pass. Phase 5's findings are left out for that reason.
- **Say how a run failed, not only that it did.** Claiming to be complete with stories open is a broken rule, and waiting for a
  test suite nobody asked for is a wasted turn. Only the same story failing the same way again and again says that the model is too weak.
- **Models on one account share one limit,** so times are not comparable across runs that shared it.
- **Use three kinds of change:** a bug fix, something new, and a refactor. A ranking that differs between them is a result too.
