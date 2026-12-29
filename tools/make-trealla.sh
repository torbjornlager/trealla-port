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
# Trealla accepts a port's own builtin table through PORT_BIFS_OBJECT.
# Our object includes the unmodified WebSocket translation unit for its
# internal frame helpers, so do not link a second copy of that unit.
mkdir -p library/tmp
cp "$tools/wp_websocket.c" library/tmp/wp_port.c
make "$@" PORT_BIFS_OBJECT=library/tmp/wp_port.o BIF_WEBSOCKET_OBJECT=
TPL_LIBRARY_PATH="$PWD/library" ./tpl -q -g \
    "(predicate_property('\$wp_ws_read'(_,_,_,_,_), built_in)->halt(0);halt(1))"
