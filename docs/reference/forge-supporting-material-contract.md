# Forge supporting-material external contract

> **Status:** Current · **Updated:** 2026-12-28 · **Owner:** chief

This is forge's side of the external integration contract for phase 1's
`document_analysis` and `media_analysis` capabilities. It is an API boundary,
not composition with argos internals. Forge discovers a peer through KCB and
dials the returned address directly; forge does not proxy the request or vendor
argos code.

## Contract: `forge-supporting-material/v1`

A discovered peer may advertise a compatible contract identifier (for example,
`argos-supporting-material/v1`) and its data-sharing terms. The request is a
single JSON object:

- `contract`: the versioned contract advertised by the peer
- `data_sharing_terms`: the peer's terms, recorded for operator review
- `source`, `name`, `capability`: source metadata and the requested capability
- `submitted_at`, `size_bytes`: audit metadata
- `content_base64`: the file bytes, only after per-run approval

The response is JSON with `status: "ok"` and `analysis` (or `result`), or
`status: "refused"` with a `reason`. A missing or invalid response is recorded
as unavailable, never silently discarded.

## Data-sharing decision

`--supporting` identifies material but does not authorize sending it. Before
phase 1 sends any bytes across an ownership boundary, the operator must pass
`--allow-supporting-data-sharing` for that run. Forge writes
`.supporting-sharing-review-1.json` in the run directory in either case. The
record includes the requested paths, contract, terms, timestamp, and approval
boolean, so the decision is reviewable alongside the manifest. Without
approval, the manifest is retained but every source is explicitly recorded as
unavailable and no peer is contacted.

Supporting material can contain styleguides, competitor analysis, unpublished
research, or other sensitive material. Operators must review the run's material
and the peer's advertised terms before opting in. A run without supporting
material remains valid and phase 1 continues normally.
