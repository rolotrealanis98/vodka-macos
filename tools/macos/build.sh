#!/bin/sh
set -eu
. "$(dirname "$0")/env.sh"
vodka_toolchain
cd "$ROOT"
profile="${VODKA_PROFILE:-release}"
# Cargo profiles select code generation. The diagnostic counters also
# require the matching feature, in their own output directory.
set -- --locked --profile "$profile" --target "$TARGET" -p larp --bin vodka
if [ "$profile" = diag ]; then
    set -- "$@" --features diagnostics
fi
if [ -n "${VODKA_GAME_ICON:-}" ]; then
    # Wine's Mac driver reads the first RT_GROUP_ICON from the main PE.
    # Keep the local artwork out of the repository and shared builds.
    mkdir -p "$ROOT/target/macos"
    icon="$ROOT/target/macos/game-icon.o"
    /usr/bin/python3 -B tools/macos/game_icon.py "$VODKA_GAME_ICON" "$icon"
    cargo rustc "$@" -- -C "link-arg=$icon"
else
    cargo build "$@"
fi
