"""Build a private Win32 icon resource from the installed game's square artwork."""
from pathlib import Path
import os
import struct
import subprocess
import sys
import tempfile


def build(source, output):
    sizes = (16, 32, 48, 64, 128, 256)
    prefix = Path(os.environ.get("MINGW_PREFIX", "/opt/homebrew/opt/mingw-w64/toolchain-x86_64"))
    with tempfile.TemporaryDirectory() as temp:
        folder = Path(temp)
        directory = bytearray(struct.pack("<HHH", 0, 1, len(sizes)))
        pixels = bytearray()
        for size in sizes:
            image = folder / f"{size}.png"
            subprocess.run(["sips", "-z", str(size), str(size), source, "--out", image],
                           stdout=subprocess.DEVNULL, check=True)
            data = image.read_bytes()
            offset = 6 + 16 * len(sizes) + len(pixels)
            directory.extend(struct.pack("<BBBBHHII", size % 256, size % 256, 0, 0, 1, 32, len(data), offset))
            pixels.extend(data)
        (folder / "game.ico").write_bytes(directory + pixels)
        (folder / "game.rc").write_text('1 ICON "game.ico"\n')
        subprocess.run([prefix / "bin/x86_64-w64-mingw32-windres", "game.rc", "-O", "coff",
                        "-o", output.resolve()], cwd=folder, check=True)


if __name__ == "__main__":
    build(Path(sys.argv[1]), Path(sys.argv[2]))
