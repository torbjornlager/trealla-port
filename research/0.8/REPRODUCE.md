# Reproducing the 0.8 studies

Use a disposable local workspace, a full Git clone of this repository at the 0.8 tag and a separate clone of [swi-prolog-node](https://github.com/torbjornlager/swi-prolog-node) with history. Run from the port root. GitHub source ZIPs omit the historical Git objects that the comparison and decoder examples require. The commands below document future runs. The portable wrappers and instructions were prepared from archived work and have not been rerun for this publication.

## Engines and conformance

The ordinary [build helper](../../tools/build-trealla.sh) defaults to Trealla 4.2.12. For the historical native build and [conformance entry point](../../tools/test.sh), use the following in a fresh checkout. The full matrix needs SWI-Prolog, netcat (`nc`), Python 3 and loopback sockets. Check which groups are skipped and retain the output separately for each engine.

```sh
./tools/build-trealla.sh
export TPL="$PWD/.build/trealla-v4.2.12/tpl"
export TPL_LIBRARY_PATH="$(dirname "$TPL")/library"
export TRINITY_NODE_FILE="$PWD/../swi-prolog-node/prolog/web_prolog.pl"
TPL="$TPL" ./tools/test.sh all
```

The [reader build helper](../../tools/make-trealla.sh) only selects the port object for v4.2.12. For the bounded 4.2.18 study the engine sources were at [5ab5028](https://github.com/trealla-prolog/trealla-prolog/commit/5ab5028a998b7b2726e4760e3c0ebd6f96355294). Use two separate fresh upstream source trees at that commit, each with its own matching library. With PORT set to the absolute port checkout, these are the Linux build steps. The engine's normal build dependencies are required.

```sh
# In the stock tree
make -j3 NOFFI=1 NOTTY=1 tpl

# In the separate native tree
mkdir -p library/tmp
cp "$PORT/tools/wp_websocket.c" library/tmp/wp_port.c
make -j3 NOFFI=1 NOTTY=1 PORT_BIFS_OBJECT=library/tmp/wp_port.o BIF_WEBSOCKET_OBJECT= tpl
```

Record the Git commit, executable digest and version for each. Check the actual reader by querying `predicate_property('$wp_ws_read'(_,_,_,_,_), built_in)`. Expect success only on the custom build. For the full suite, select the executable and library together. Passing a version string to the normal helper alone will not enable this custom reader on 4.2.18.

## Historical SWI and Trealla mailbox comparison

Use Trealla 4.2.12 and SWI-Prolog 11.0.4. The Python runner requires Git, tar and patch and creates temporary source directories. The two compatibility patches for source text and paging are common to all Trealla variants. The initial port uses the actor implementation from [47b9e1d](https://github.com/torbjornlager/trealla-port/commit/47b9e1db8996749b09c11a3932d3016a1c4f96cc). The direct and saved-prefix variants respectively apply [actors.patch](mailbox/actors.patch) and [span.patch](mailbox/experiments/span.patch) independently to that revision. Do not apply either to the milestone checkout.

```sh
python3 research/0.8/mailbox/compare.py "$TPL" --swi ../swi-prolog-node --group core --output new-core.csv
python3 research/0.8/mailbox/compare.py "$TPL" --swi ../swi-prolog-node --group live --output new-live.csv
python3 research/0.8/mailbox/compare.py "$TPL" --swi ../swi-prolog-node --group depth --output new-depth.csv
```

Use new output filenames. Each case rotates the five implementations and reverses the second cycle. Group each CSV by case, variant and metric, then take the median across trials. Use `send_ms` for sends, `read_ms` for prequeued receives, `total_ms` for live tests and `burst_us` for selection plus drain. Keep the independent repeat separate. The [busy receiver](mailbox/busy.pl) checks sender order, payloads, skipped messages and the final mailbox. Trealla and SWI use different clocks and runtime bookkeeping.

## Incoming JSON

Use the same 4.2.12 executable and library for both trees. The driver labels each revision by its directory name. Run the following in a shell with pipeline failure detection, from the port root.

```bash
set -euo pipefail
work=$(mktemp -d)
mkdir "$work/before" "$work/after"
git archive 4de3d2b210c995ced3bea6fb0d08ab520e43e0b4 | tar -xf - -C "$work/before"
git archive 5b2c821ddafd64cbb9e1b6df980ae5130aedafa7 | tar -xf - -C "$work/after"
REPEAT=32 python3 research/0.8/decoder/bench.py "$TPL" new-decode.csv "$work/before" "$work/after"
```

The historical comparison pooled two files. Pair numbers restart in each file. Preserve the file identifier when pairing. Take the median of the per-call batch means by case and variant. The harness checks repeated decoding against each tree's first result. Cross-version equivalence needs separate semantic checks, including invalid input. See [json_wire_tests.pl](../../json_wire_tests.pl).

## Module creation and lifetime

Use each engine's own executable and adjacent library, starting with stock 4.2.17, then stock and native 4.2.18. The [wrapper](modules/run.py) places the port's top-level Prolog sources and three fixture files in a temporary directory. The fixtures use relative paths in place of the original container mount paths. The old error transcript retains its original path.

```sh
python3 research/0.8/modules/run.py "$TPL_4217_STOCK" observed-4217.txt
python3 research/0.8/modules/run.py "$TPL_4218_STOCK" observed-4218-stock.txt
python3 research/0.8/modules/run.py "$TPL_4218_NATIVE" observed-4218-native.txt
```

Run each independently. A failing control is possible on 4.2.17. The [workload](modules/watched.pl) requires a successful writer join. The wrapper requires exit zero, 18 ordered checkpoints, `writer_done` and `done(outcomes,1800,32,500)` with no other output. Preserve any error transcript. A single clean run cannot establish the absence of an intermittent failure.

## Archived data with narrower reproducibility

The compiler sweep and two-node resident-memory series are provided for reanalysis. The original experimental trees and deployment-specific orchestration are outside this collection. For the compiler sweep, group by case, unit and variant across both files and compare median duration. Keep the additional sampling of selected cases in mind.

For memory, the two nodes each launched two actors per batch at five batches per second. Each actor exchanged five tagged messages and terminated. One monitor was installed explicitly and one at spawn. The measurements use the mean of two process RSS samples, in MiB. The minute table uses the corresponding end-of-minute sample and the median batch duration during that minute. A missing final sample is not a zero. The [TODO list](../../TODO.md) gives the longer-run acceptance criteria.
