#!/bin/sh
# SPDX-License-Identifier: MIT
# Build the pinned Web Prolog reader in the engine's generated-file directory.
# The files tracked by the Trealla checkout remain unchanged.
set -eu
tools=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
cd "$1"
shift
if [ "$TREALLA_VERSION" != v4.2.12 ]; then
    exec make "$@"
fi
if [ "$(git hash-object src/bif_websocket.c)" != 28a2804f04c44ad12862feea261ad9e2d22c87cc ]; then
    echo "Unexpected Trealla 4.2.12 WebSocket source. Review the node reader patch." >&2
    exit 1
fi
mkdir -p library/tmp
cp src/bif_websocket.c library/tmp/wp_websocket.c
git apply --no-index "$tools/websocket-v4.2.12.patch"
make "$@" BIF_WEBSOCKET_OBJECT=library/tmp/wp_websocket.o
TPL_LIBRARY_PATH="$PWD/library" ./tpl -q -g \
    "(predicate_property('\$wp_ws_read'(_,_,_,_,_), built_in)->halt(0);halt(1))"
