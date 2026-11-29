# Run 1 (2026-11-29 15:33 HKT) — kept for the record

The first live loop: it proved the mechanism end to end, and it also taught us two things we then
fixed in the contracts and the demo.

* It fired on a **second-venue quote that became credible again** after the execution venue moved
  (BETA was dumped for the control run, then ALPHA fell far enough that BETA came back inside the
  10% band). The model was right; the README's first write-up of it was not. Run 2 below records a
  clean trigger where ALPHA's own price crosses the stop.
* It exposed three contract-level gaps that run 2 fixes: a callback could execute a *re-armed* rule
  (now bound by a rule version nonce), settled rules kept occupying the 32-rule mirror cap (now
  freed), and only our own `Sync` shape was understood (now also Uniswap-V2's `Sync(uint112,uint112)`).

`deployments.json` and `evidence.json` in this folder are the untouched files from that run.
