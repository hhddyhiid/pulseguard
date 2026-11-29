# Run 2 — 2026-11-29 16:55 HKT. Kept for the record.

This was the second live deployment, and the one that produced the earlier 1.60 s figure: the origin trade
landed in a Base Sepolia block, Lasna mirrored it, and the guard paid **eight Base blocks** later — 1.60 s by
block distance — on a *different* deployment from run 3's.

It is kept because it shows the loop closing on a second, independent deployment, and because it is honest
about what it did not yet have: no attempt identity on the callback (a duplicated delivery could spend the
user's attempt budget), a trigger that obeyed the execution venue's quote without asking the other venue to
agree, and a mirror that could discard a terminal event for a newer rule version. Run 3's contract fixes are
tested against every one of those paths in `test/`.

`deployments.json` and `evidence.json` in this folder are the untouched files from that run. Their numbers are
*not* the numbers quoted in the README or the submission: those come from the current `deployments.json` and
`evidence.json` at the repository root.
