# Web Prolog on Trealla · 0.8 TODO

[Research findings](research/0.8/README.md) · [Reproduction guide](research/0.8/REPRODUCE.md) · [GitHub milestone](https://github.com/torbjornlager/trealla-port/milestone/1)

The 0.8 snapshot is experimental. This list records the open questions at publication. The linked issues track subsequent progress.

## First establish correctness

- [ ] [#26 · Conformance and performance](https://github.com/torbjornlager/trealla-port/issues/26). Run the full matrix with stock and native Trealla 4.2.18. Confirm the settings-test correction, account for skipped groups and compare against 4.2.12 under the same conditions.
- [ ] [#27 · Actor isolation and module lifetime](https://github.com/torbjornlager/trealla-port/issues/27). Distinguish actor-local facts from direct mutable imports. Check two actors, the owner and a fresh actor after each change. Require a successful writer join and all completion markers during module reuse.
- [ ] [#28 · SWI interoperability](https://github.com/torbjornlager/trealla-port/issues/28). Verify ordering, dual monitors, typed calls, promises, document loading, cleanup and supervision in both directions. Record the exact peer revisions and mixed-version behavior.

## Then establish reliability

- [ ] [#29 · Eight-hour endurance](https://github.com/torbjornlager/trealla-port/issues/29). Require clean 30-second and 15-minute trials on the same artifacts. Keep the unqualified echo and session diagnostics. In eight hours require 576,000 actors, 2,880,000 confirmed exchanges and 576,000 matching successful terminations. Check stale addresses, clean drain and stable process identity. Require zero failed batches, restarts, swap or memory-limit events. Each node’s hour-eight mean RSS may exceed hour two by at most 5 MiB. Report timing overruns separately.
- [ ] [#30 · Recovery and operational readiness](https://github.com/torbjornlager/trealla-port/issues/30). Demonstrate a clean restore, audit continuity, access decisions after revocation and rollback after new writes. Document capacity and a single-writer handover before considering production use.

For each result, publish the source revisions, build flags, platform, workload, sample count, expected and actual outcomes, and any limitations. Keep private operational records separate.
