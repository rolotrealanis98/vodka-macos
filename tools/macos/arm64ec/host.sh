#!/bin/bash
# Build only the isolated ARM64EC host. Adapted from vodka-macos cf86de43.
# Only the title and guest hooks stay x64.
set -euo pipefail
cd "$(dirname "$0")/../../.."
: "${VODKA_LLVM_MINGW:?Set VODKA_LLVM_MINGW to the LLVM-MinGW installation}"
: "${VODKA_ARM64EC_SDK:?Set VODKA_ARM64EC_SDK to the extracted Windows import libraries}"
profile=${1:-release}
case "$profile" in
    dev|macdev|release|test) ;;
    *) echo "usage: $0 [dev|macdev|release|test]" >&2; exit 2 ;;
esac

bin=$VODKA_LLVM_MINGW/bin
sdk=$VODKA_ARM64EC_SDK
export CC_arm64ec_pc_windows_msvc="$bin/arm64ec-w64-mingw32-clang"
export CXX_arm64ec_pc_windows_msvc="$bin/arm64ec-w64-mingw32-clang++"
export AR_arm64ec_pc_windows_msvc="$bin/llvm-lib"
export ARFLAGS_arm64ec_pc_windows_msvc="-machine:arm64ec"
# cc-rs otherwise splits the forced include at spaces in the checkout path.
export CC_SHELL_ESCAPED_FLAGS=1
printf -v CFLAGS_arm64ec_pc_windows_msvc '%s %q' -include "$PWD/tools/macos/arm64ec/arch.h"
export CFLAGS_arm64ec_pc_windows_msvc
export CARGO_TARGET_ARM64EC_PC_WINDOWS_MSVC_LINKER="$bin/lld-link"
args=()
for path in "$sdk/crt/lib/arm64ec" "$sdk/sdk/lib/um/arm64" "$sdk/sdk/lib/ucrt/arm64"; do
    test -d "$path" || { echo "Missing SDK directory $path" >&2; exit 1; }
    args+=(-L "native=$path")
done
# The Microsoft CRT owns ARM64EC dispatch. Only take the C++ support
# libraries from LLVM-MinGW, avoiding a second set of dispatch helpers.
for lib in libc++.a libc++abi.a libunwind.a libuuid.a; do
    args+=(-C "link-arg=$("$CXX_arm64ec_pc_windows_msvc" -print-file-name="$lib")")
done
args+=(-C link-arg=legacy_stdio_definitions.lib)
if [ "$profile" = test ]; then
    # CPU-only integration: require a private CrossArch prefix, no game data.
    : "${CARGO_TARGET_ARM64EC_PC_WINDOWS_MSVC_RUNNER:?Set the Wine runner}"
    : "${WINEPREFIX:?Set a private Wine prefix}"
    flags=${CARGO_TARGET_ARM64EC_PC_WINDOWS_MSVC_RUSTFLAGS:-}
    for arg in "${args[@]}"; do
        flags+="${flags:+ }$arg"
    done
    export CARGO_TARGET_ARM64EC_PC_WINDOWS_MSVC_RUSTFLAGS="$flags"
    if [ -n "${VODKA_HISTORY_CHECK:-}" ]; then
        cargo test --offline --locked --target arm64ec-pc-windows-msvc --lib \
            -p larp-gpu verify_stalled_draw_history -- --ignored --nocapture
        exit
    fi
    cargo test --offline --locked --target arm64ec-pc-windows-msvc --lib \
        -p larp-loader after_thunk_preserves_nested_arguments_returns_and_cookies -- --test-threads=1
    cargo test --offline --locked --target arm64ec-pc-windows-msvc --lib \
        -p larp-deflate -p larp-formats -- --test-threads=2
    exit
fi
cargo rustc --locked --offline --target arm64ec-pc-windows-msvc -p larp --bin vodka --profile "$profile" -- "${args[@]}"
