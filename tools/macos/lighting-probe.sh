#!/bin/sh
# Run from a clean checkout with an unused output directory. No game launch.
# Arguments: container directory, Metal Shader Converter dylib, output directory.
set -eu
unset CDPATH
test "$#" = 3 || { echo "usage: $0 CONTAINERS CONVERTER NEW_DIRECTORY" >&2; exit 2; }
root=$(cd "$(dirname "$0")/../.." && pwd)
src=$(cd "$1" && pwd)
converter=$(realpath "$2")
mkdir "$3"
cd "$3"
cargo run --manifest-path "$root/Cargo.toml" --offline --locked -p larp-shader \
    --example metal_lighting -- "$src"
python3 - "$converter" <<'PY'
import ctypes as c
import pathlib
import sys

lib = c.CDLL(sys.argv[1])
ptr, size = c.c_void_p, c.c_size_t
def bind(name, result, *args):
    fn = getattr(lib, name)
    fn.argtypes, fn.restype = args, result
    return fn

for file in sorted(pathlib.Path.cwd().glob("*.dxil")):
    data = file.read_bytes()
    compiler = bind("IRCompilerCreate", ptr)()
    obj = bind("IRObjectCreateFromDXIL", ptr, c.c_char_p, size, c.c_int)(data, len(data), 0)
    if not compiler or not obj:
        sys.exit(f"Cannot prepare {file}")
    error = ptr()
    result = bind("IRCompilerAllocCompileAndLink", ptr, ptr, ptr, ptr, c.POINTER(ptr))(
        compiler, None, obj, c.byref(error))
    if not result:
        detail = bind("IRErrorGetPayload", c.c_char_p, ptr)(error) if error else None
        sys.exit(f"{file}: {detail}")
    stage = bind("IRObjectGetMetalIRShaderStage", c.c_int, ptr)(result)
    blob = bind("IRMetalLibBinaryCreate", ptr)()
    if not blob or not bind("IRObjectGetMetalLibBinary", c.c_bool, ptr, c.c_int, ptr)(result, stage, blob):
        sys.exit(f"Cannot extract {file}")
    n = bind("IRMetalLibGetBytecodeSize", size, ptr)(blob)
    buf = c.create_string_buffer(n)
    bind("IRMetalLibGetBytecode", size, ptr, ptr)(blob, buf)
    if not buf.raw.startswith(b"MTLB"):
        sys.exit(f"Invalid Metal library for {file}")
    file.with_suffix(".metallib").write_bytes(buf.raw)
PY
for tool in metal-lighting metal-denoise; do
    xcrun clang -O2 -fobjc-arc -Wall -Werror -framework Foundation -framework Metal \
        "$root/tools/macos/$tool.m" -o "$tool"
done
./metal-lighting 495c6013589afd60.metallib 5c9d6316a51968c5.metallib
./metal-denoise 0ea6fac38d096770.metallib
# For separate diagnostic runs, set MTL_CAPTURE_ENABLED=1 and append a new
# absolute .gputrace path to either executable's arguments.
