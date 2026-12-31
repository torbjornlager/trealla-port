# Web Prolog on Trealla · 0.8 research milestone

**Experimental.** This snapshot asks how much of Web Prolog's actor semantics we can implement efficiently on Trealla. The strongest gain came from avoiding repeated scans of messages that a pattern cannot match. A guard may have effects, so it needs different treatment.

[Reproduce selected experiments](REPRODUCE.md) · [Remaining work](../../TODO.md) · [Implementation guide](../../README.md)

## Reading the evidence

The port at [fc3603a](https://github.com/torbjornlager/trealla-port/commit/fc3603aeeffd12d48f9a170545571b3ec697c4b0) contains the runtime changes. [9f9af7c](https://github.com/torbjornlager/trealla-port/commit/9f9af7c87762f4b2473256cc2942891ca8e62da2) adjusts only the settings test's callback context. The measurements below come from distinct experiments during development. Their ratios cannot be multiplied together or attributed to a complete run of this tag. No new runtime tests were run for publication.

## Mailboxes on two Prolog systems

Eight writers sent messages to one actor. The queued rows measure the receive loop after enqueue. The live rows include concurrent transmission and receipt. Lower medians are better. Each cell represents ten fresh processes on an Apple M3 with Trealla 4.2.12 and SWI-Prolog 11.0.4.

| Workload, milliseconds | Trealla port | Direct adapter | Saved prefix | SWI earlier | SWI later |
|---|---:|---:|---:|---:|---:|
| Blocking receive, 8,192 queued | 72.03 | 21.50 | 19.68 | 22.67 | 27.32 |
| Successful guard, 8,192 queued | 85.15 | 69.06 | 51.42 | 32.31 | 38.12 |
| 64-element payload, 2,048 queued | 24.77 | 8.19 | 7.24 | 20.24 | 20.77 |
| Live catch-all, 2,048 messages | 23.53 | 13.22 | 12.52 | 13.88 | 15.05 |
| Live pattern behind 64 | 175.50 | 591.92 | 14.36 | 41.56 | 47.33 |
| Live guard behind 64 | 233.69 | 649.84 | 88.91 | 62.97 | 68.90 |

The saved-prefix prototype was **12.22 times faster** than the initial port on the live pattern workload. It could rule out all 64 older messages by their structure. When the functor matched and only a guard could reject an older message, the later SWI revision finished first. Sending alone also had a cost. One writer placing 8,192 messages in one mailbox took 25.03 ms on the initial port and 31.40 ms on the saved-prefix prototype.

[Original measurements](measurements/comparison.csv) · [Independent live repeat](measurements/comparison_live.csv) · [Selection depth](measurements/comparison_depth.csv) · [Workload](mailbox/busy.pl)

The historical Trealla variants start at `47b9e1d`. The two SWI revisions are [186146c](https://github.com/torbjornlager/swi-prolog-node/commit/186146c9ef296b720119c36ea558888dd175b898) and [b1eeb7d](https://github.com/torbjornlager/swi-prolog-node/commit/b1eeb7dc774707933ee14b4ea380f5f0a4326dc6). These are local actor timings. The SWI snapshots predate later mailbox work.

### Literal receive compilation

[actors.pl](../../actors.pl) has specialized workers for eligible literal receives. A saved prefix can be skipped only with sufficient structural evidence. An uncertain match goes through normal selection. In particular, a previous rejection by a guard does not license suppressing its next invocation. The [saved-message tests](../../saved_tests.pl), [literal tests](../../literal_tests.pl) and [dispatch tests](../../dispatch_tests.pl) cover selection, bindings and control flow.

A separate Trealla 3.14.20 experiment compared direct checks of the saved prefix against dispatch. Of 53 workload medians, 13 improved by over 1%, 38 stayed within 1% and two regressed by over 1%. The threshold describes magnitude, without establishing significance. We pooled [six initial pairs](measurements/samples.csv) with [twelve further pairs for selected cases](measurements/repeat.csv) per workload. The variant labels use `old` for dispatch and `new` for direct checks. Neither is the earlier direct adapter in the table above.

## Transport and decoding

The [Prolog reader](../../websocket.pl) and [native port extension](../../tools/wp_websocket.c) retain interrupted reads and check size limits when a fragmented message resumes. See the [framing cases](../../websocket_framing_tests.pl). [Ordered delivery](../../delivery_order.pl) coordinates peer replies and monitor notifications. The [typed RPC cases](../../swi_rpc_interop.pl) exercise interoperability while preserving Web Prolog value conventions.

The [JSON decoder](../../json_wire.pl) checks what the loaded grammar already handles and retains compatibility processing for older grammars. With Trealla 4.2.12 the median decode time for a send command fell from 114.37 to 82.82 microseconds. A 1 KiB object fell from 1,457.59 to 763.67 microseconds. Escaped surrogate pairs improved only 3.0%, with a paired 95% bootstrap interval spanning zero. These timings measure decoding a ground atom, excluding WebSocket transport and goal execution. The [first run](measurements/decode.csv) and [repeat](measurements/decode-repeat.csv) contain 32 paired batch means per case together.

## Actor lifetime and memory

The [allocator](../../actors.pl) tracks progress through a finite PID space without retaining one fact per retired actor. Identity is scoped to the node process. Private module names can be leased again after destruction. The [isolation implementation](../../isolation.pl) checks their lifetime. Persistent writers can still retain routing information, and other paths can intern new names.

In a two-node Linux experiment with native Trealla 4.2.12, each node had a 1 GiB limit and no swap. At minute 15, mean resident memory across nodes was 79.72 MiB with the earlier changes and about 55.14 MiB with the combined allocator, module and writer changes. Median batch time during that minute fell from 107.10 to 71.74 ms. The combined run completed 12,000 batches in 20 minutes, with 24,000 matching terminations and 120,000 exchanges. Three batches exceeded their 200 ms slots. The intermediate allocator and module variant fell 48 batches short. These trials used development source overlays.

[Resident memory samples](measurements/rss.csv) · [Minute summaries](measurements/minutes.csv)

## An upstream failure and the limits of the fix

The [temporary module report](https://github.com/trealla-prolog/trealla-prolog/issues/1215) describes an intermittent creation failure. Stock Trealla 4.2.17 [failed in round 11](modules/stock-4.2.17.txt) while exiting with status zero. The writer exception and parent thread status revealed the failure. The upstream maintainer [synchronized import cleanup](https://github.com/trealla-prolog/trealla-prolog/commit/c966abe691f211576b4dedbe138facfbd2ced32f) and [separated the identity of reused modules](https://github.com/trealla-prolog/trealla-prolog/commit/5ab5028a998b7b2726e4760e3c0ebd6f96355294).

At the 4.2.18 commit, the [first stock run](modules/stock-4.2.18-1.txt), a [stock repeat](modules/stock-4.2.18-2.txt) and [one native run](modules/native-4.2.18.txt) completed 1,800 rounds each. A separate actor-local fixture preserved private changes. In a control using a direct mutable import, a retraction was visible across actors. The distinction matters for admission of shared code.

Earlier 4.2.12 endurance attempts included a missing fifth reply and a missing-module exit. The evidence does not establish a common cause. The bounded 4.2.18 results leave long-run reliability, complete actor isolation and mixed-runtime behavior open. See the [qualification checklist](../../TODO.md).
