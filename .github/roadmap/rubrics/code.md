# Rubric: code

> **Status:** Current · **Updated:** 2026-12-24

For a critic scoring a change to code, tests or documentation. Score on the scale in [LOOP.md](../LOOP.md).
You did not build this and you have not been told why it was built this way: judge what is there.

**You are given** the diff, each item's *Done when*, the output of the gate, and a checkout you may break.
Without a gate you can run, 6 is the highest score you may give.

**Look at**

1. **Correctness.** Run it. Try the empty, the huge, the concurrent, the interrupted and the hostile input.
2. **The done-when.** Every clause of it, not most of it.
3. **Honesty.** Something unread, unknown or skipped must say so. It must never appear as zero, quiet or passing.
4. **Tests.** Each would fail without the change. No assertion was loosened to get a pass.
5. **Fit.** The least code that does the job, in the repository's own style.
6. **Truth.** Documentation, roadmap and help text match what the code does now.

**Severity**

| | Means | Example |
|---|---|---|
| Blocker | Loses data, breaks a working path, opens a security hole, or leaves the done-when generally unmet | A refused command still writes |
| Major | Breaks the done-when, or is wrong, in a case real use will meet, or a test that cannot fail | A source that failed to load is shown as empty |
| Minor | Real, but rare or cosmetic, and nobody is misled | An error message names the wrong option |

A case you can only build by hand, that harms nothing and that nobody would meet, is a minor however neat it is.
So is a wrong answer that puts itself right within a time the documentation states, or a wrong detail beside
a right main fact.

A limit the documentation states is part of the behaviour: score whether it is reasonable, and report a
done-when that promises more. If you ran only part of the gate, score what you saw and name the rest.

A defect older than the change counts when the done-when fails because of it. Otherwise report it apart, unscored.

**Severity and score.** Any blocker means 4 or less. One major means 7, two mean 6, more
mean 5. Minors worth fixing before it ships mean 8. A 9 has trivial minors at most.

**Report**, per item: the score, blockers, majors and minors. Each finding has a file and line, what goes
wrong for whom, and how you confirmed it. Say what you did not check.
