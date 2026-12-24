# Rubric: UI

> **Status:** Current · **Updated:** 2026-12-24

For a design judge scoring screens. You see screenshots, never the code, and before and after come in random
order without labels. Score on the scale in [LOOP.md](../LOOP.md): a 9 means you were wowed.
An item scores what its lowest screen scores.

**You are given** each screen at every size the repository names, in light and dark, with realistic data. Ask
for a capture you are missing. A screen shown only empty cannot score above 6,
unless the empty state is what is being judged.

**Look at**

1. **First impression and craft.** Would you show it to someone? Alignment, spacing, type, weight of lines.
2. **Hierarchy.** The question the reader came with is answered first. What needs them stands out.
3. **Copy.** The reader's words, no internal names, nothing that has to be decoded.
4. **States.** Loading, empty, error, stale and very long data. Unknown looks unknown.
5. **Consistency.** One system of colour, type and spacing. The same thing looks the same everywhere.
6. **Charts.** The form fits the question, colour carries one meaning, values can be read exactly.
7. **Responsiveness.** Nothing is cut off, overlapping or scrolling sideways.
8. **Accessibility.** Contrast at AA, visible focus, everything reachable by keyboard, meaning never by colour alone.
9. **Delight.** Something you did not expect and would miss.

**Compare with** Linear, Vercel's deployments view, GitHub Actions' run graph and Grafana, or the benchmarks
the repository names. Say which one a screen falls short of, and in what.

**Severity**

| | Means |
|---|---|
| Blocker | The reader cannot do what they came for, or is told something false |
| Major | You notice it unprompted and it lowers your opinion of the product, or it fails AA |
| Minor | Polish you would mention only when asked |

**Severity and score.** Any blocker means 4 or less. One major means 7, two mean 6, more
mean 5. Minors worth fixing before it ships mean 8. A 9 has trivial minors at most.

A screenshot shows neither focus nor the keyboard: try them if you have the page, or say you could not.

**Report**, per screen and then for the item: the score, the findings by severity, and which of the pair you
prefer. If you are not wowed, name the one change that would do it.
