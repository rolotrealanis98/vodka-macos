"""Compare x64 VODKA on two Wine hosts or play using a separate Wine prefix."""
import argparse
import hashlib
import json
import mmap
import os
from pathlib import Path
import platform
import re
import shutil
import subprocess
import sys
import tempfile
import time

import setup
import save_sync
import session_report
from rates import plain_line

ROOT = setup.ROOT
HOME = setup.HOME
PROFILE = "macdev"
MIDPOINTS = {"1512p": "2688x1512", "1620p": "2880x1620", "1800p": "3200x1800"}
OUTPUT_SIZES = {**setup.OUTPUT_SIZES, "1440p": "2560x1440", **MIDPOINTS}
# Both 960p profiles round to 1712x960 on the same 16-pixel tile grid.
RENDER_SCALES = {
    "1080p": {**setup.RENDER_SCALES, "900p": "0.83333333", "960p": "0.88888889",
              "1008p": "0.93333333", "1080p": "1.0"},
    "1440p": {"960p": "0.66666667", "1080p": "0.75", "native": "1.0"},
    **{mode: {"native": "1.0"} for mode in MIDPOINTS},
    "4k": {"1080p": "0.5", "native": "1.0"},  # Half scale rounds to 1920x1088.
}
BINARY = ROOT / "target/x86_64-pc-windows-gnullvm" / PROFILE / "vodka.exe"
PORTABLE = ROOT.parent/"builds/vodka/2aa3b5f0-977ac3cc"
if not save_sync.STUDIO and PORTABLE.is_dir():
    BINARY = PORTABLE/"vodka.exe"
KERNELS = ROOT / "target/macos/arm64ec/vodka_arm64ec.dll"
NATIVE_HOST = ROOT / "target/arm64ec-pc-windows-msvc" / PROFILE / "vodka.exe"
CROSS = "crossarch"
DLL = "libcrossarchitecture.dll"
SETTINGS = dict(D3DM_MTL4="1", D3DM_ENABLE_METALFX="1", D3DM_SUPPORT_DXR="1",
                LARP_RT="hardware", LARP_RT_MISS="faulting", LARP_FRAME_RATE="30",
                LARP_MACOS_RESOLVE_TABLES="1",
                LARP_PERF_OVERLAY="1", LARP_DISPLAY_MODE="windowed",
                LARP_RESOLUTION="1280x720", LARP_UPSCALER_SCALE="1.0",
                LARP_FRAME_GENERATOR="dlss", LARP_FRAME_GENERATION="2x",
                LARP_MACOS_INLINE_FG="0", LARP_MACOS_PACING="refresh", LARP_SUBRENDER_WORKERS="5",
                LARP_MACOS_QUICK_START="1", LARP_MACOS_MUTE="1",
                VODKA_VIEW_TREE="0", VODKA_SWITCH_PAD="0", VODKA_SKIP_BUILD="1",
                VODKA_PROFILE=PROFILE, MTL_HUD_ENABLED="0")


def reflection_trial(midpoint=False):
    if BINARY == PORTABLE/"vodka.exe":
        return checked_renderer(PORTABLE, "2cd6c23e0f996ffdc2e9a34d8b6dbd27499ba38107405841eef618eda70b9f53")
    revision = "427c07c1" if midpoint else "ca8c4c3a"
    expected = ("e1154a94eb81ff33d3c186df2532d0075bbd2a1d6750b0526c0262844953a49e" if midpoint else
                "6c56f55d6654af1d03a07c64526ee109459b9c5cf8b4723c4cf957728b2ec189")
    folder = ROOT.parent/"builds/vodka"/revision
    if midpoint and (folder.parent/"bc7bf8fc"/"build.json").is_file():
        folder = folder.parent/"bc7bf8fc"
        expected = "3b40b2294cd184c0b42a8a013787b869bc4a3d314cd99163730e0a0101f96dd7"
    elif midpoint and (folder.parent/"159662e1-ui"/"build.json").is_file():
        revision = "159662e1-ui"
        folder = folder.parent/revision
        expected = "117ddd2d224cd14f5596cbc2dd0e13f107bdbc20e3527dde0a266a4b607af282"
    return checked_renderer(folder, expected)


def checked_renderer(folder, expected):
    manifest = folder/"build.json"
    if setup.digest(manifest) != expected:
        raise ValueError("Reflection trial manifest changed.")
    package = json.loads(manifest.read_text())
    exe = folder/"vodka.exe"
    pack = folder/"shader-replace"
    if (setup.digest(exe) != package["sha256"] or
            {str(p.relative_to(folder)): setup.digest(p) for p in pack.rglob("*") if p.is_file()} != package["files"]):
        raise ValueError("Reflection trial executable or matching shaders changed.")
    print(f"Reflection trial: x64 {folder.name}, {session_report.shader_count(pack)} active shaders per layout.", flush=True)
    return exe


def lighting_pack():
    folder = ROOT.parent/"builds/vodka/af9f0e27"
    pack = folder/"shader-replace"
    hashes = {str(p.relative_to(folder)): setup.digest(p) for p in pack.rglob("*") if p.is_file()}
    if hashlib.sha256(json.dumps(hashes, sort_keys=True).encode()).hexdigest() != (
            "f05dfbe1e817cfc0883828fe5fa43eb7dc12b91819e9fbce97c7b8704666e9ce"):
        raise ValueError("Lighting comparison package missing or changed.")
    return pack


def play_bin(home, data, arm64ec):
    """Keep the VISE controller adapter next to a copy-specific runner only."""
    normal = home/"bin"
    if data is None or not (data.parent/"vise").is_dir():
        return normal
    folder = data.parent/"vise"
    if arm64ec:
        raise ValueError("The Free Roam trainer requires the x64 renderer.")
    for name, digest in {
        "xinput1_4.dll": "08359304fa3d924b9d0a73d32f9c16ebe27b3843f3f2a52a190901f6ac3a843e",
        "vise_core.dll": "8e641290aebf516e4e10d52fa46ba48d5a5fdf8c528e8936376d9a52ed12a1e4",
    }.items():
        if not (folder/name).is_file() or setup.digest(folder/name) != digest:
            raise ValueError("Free Roam requires the verified VISE 0.9.8 runner files.")
    bindings = normal/"bindings.ini"
    if bindings.is_file() and not (folder/"bindings.ini").exists():
        shutil.copy2(bindings, folder/"bindings.ini")
    return folder


def fullscreen_output(output, scale, display):
    # Series S native pools cover 2560x1440 but not 2560x1600.
    if output == "2560x1440" and float(scale) == 1:
        return output, scale
    # Wine reports the 16:10 area below the camera housing on notched Macs.
    # Match that rectangle using supported game modes, not a stretched window.
    if setup.display_output(*display) not in ("3024x1964", "3456x2234", "1920x1200"):
        return output, scale
    mode = {"1280x720": "1280x800", "1920x1080": "1920x1200", "2560x1440": "2560x1600"}.get(output)
    if not mode:
        return output, scale
    # Keep the vertical rendering budget for upscaled presets. Native stays 1:1.
    return mode, scale if float(scale) == 1 else f"{float(scale) * 0.9:.8f}"


def check_slice(binary, arch):
    if not binary.is_file():
        raise ValueError(f"Missing {binary}")
    info = subprocess.run(["/usr/bin/lipo", "-archs", binary], text=True, capture_output=True)
    if info.returncode or not set(arch.split("|")).intersection(info.stdout.split()):
        raise ValueError(f"Need {arch} in {binary} (found {info.stdout.strip() or 'no Mach-O slice'})")


def validate(translator, wine, lib):
    arm = translator == CROSS
    if arm and int(platform.mac_ver()[0].split(".")[0] or 0) < 27:
        raise ValueError("CrossArch requires macOS 27 or newer")
    loader = next((wine.with_name(name) for name in ("wineloader", "wine-launcher")
                   if wine.with_name(name).is_file()), wine)
    arch = "arm64" if arm else "x86_64"
    check_slice(loader, arch)
    version = setup.metal_version(lib, "aarch64" if arm else "x86_64")
    if not version or re.fullmatch(r"4\.0b0*[0-3]", version):
        raise ValueError("Both arms require the same GPTK 4.0 beta 4 or newer. " + setup.GPTK_LINK)
    unix = lib / "wine" / ("aarch64-unix" if arm else "x86_64-unix")
    for path in (lib/"external/D3DMetal.framework/Versions/A/D3DMetal",
                 lib/"external/libd3dshared.dylib", unix/"d3d12.so", unix/"dxgi.so"):
        check_slice(path, arch)
    if arm:
        check_slice(lib/"external/CrossArchitecture.framework/CrossArchitecture", "arm64|arm64e")
        check_slice(unix/"libcrossarchitecture.so", arch)
        client = lib/"wine/aarch64-windows"/DLL
        if not client.is_file():
            raise ValueError(f"Missing CrossArch client {client}")
    return version


def settings(home, translator, wine, lib):
    # A private home also isolates the lighting cache, NGX aliases and Wine server.
    env = {k: v for k, v in os.environ.items() if not k.startswith(
        ("VODKA_", "WINE", "CX_", "LARP_", "D3DM_", "MTL_", "ROSETTA_"))}
    env.update(SETTINGS, GRAPHICS_BACKEND="d3dmetal", D3DMETAL_RUNTIME_DIR=str(lib))
    if translator == CROSS:
        env["WINE_4K_PAGES"] = "1"
    env.update(LARP_MACOS_HOME=str(home), WINEPREFIX=str(home/"prefix"),
               LARP_TEST_WINEPREFIX=str(home/"prefix"), WINE=str(wine),
               VODKA_GPTK_LIB=str(lib), VODKA_COMPARE_TRANSLATOR=translator)
    return env


def probe(env):
    # Use the exact env.sh Wine loader and prefix that vodka.sh will use.
    # reg.exe is native on ARM64 Wine. Never change the 32-bit x86 translator.
    script = r'''
. tools/macos/env.sh
if [ "$VODKA_COMPARE_TRANSLATOR" = crossarch ]; then
    "$WINE" reg.exe add 'HKLM\Software\Microsoft\Wow64\amd64' /ve /t REG_SZ /d libcrossarchitecture.dll /f
    if [ -n "${VODKA_FULLSCREEN_CAPTURE:-}" ]; then
        "$WINE" reg.exe add 'HKCU\Software\Wine\AppDefaults\vodka.exe\Mac Driver' \
            /v CaptureDisplaysForFullscreen /t REG_SZ /d "$VODKA_FULLSCREEN_CAPTURE" /f
        # Wine reads RetinaMode for the entire private prefix, not AppDefaults.
        "$WINE" reg.exe add 'HKCU\Software\Wine\Mac Driver' \
            /v RetinaMode /t REG_SZ /d "$VODKA_RETINA" /f
    fi
fi
exec "$WINE" "$1"
'''
    with tempfile.TemporaryDirectory(prefix="vodka-translator-") as temp:
        exe = Path(temp) / "probe.exe"
        subprocess.run(["x86_64-w64-mingw32-gcc", "-O2", "-Wall", "-Werror", ROOT/"tools/macos/probe.c",
                        "-o", exe, "-ld3d12", "-ldxgi"], env=env, check=True)
        result = subprocess.run(["/bin/sh", "-ec", script, "tools/macos/translator.py", exe],
                                cwd=ROOT, env=env, stdout=subprocess.PIPE, text=True, timeout=120)
    print(result.stdout, flush=True)
    marker = "CPU translator: " + env["VODKA_COMPARE_TRANSLATOR"] + " ("
    if (result.returncode or not any(line.startswith(marker) for line in result.stdout.splitlines())
            or not re.search(r"^4 KiB write watch passed ", result.stdout, re.M)
            or "D3D12 copy, fence and readback passed" not in result.stdout.splitlines()
            or not re.search(r"^DXR tier: [1-9]", result.stdout, re.M)):
        raise ValueError("Translator, write tracking, D3D12 readback or hardware RT check failed. No game launched.")
    return result.stdout


def pair_home(pair, translator, manifest, data, history=None):
    # Keep the seed immutable even if gameplay autosaves in the first run.
    pair.parent.mkdir(parents=True, exist_ok=True)
    if not pair.exists():
        if not data.is_dir():
            raise ValueError(f"Missing save directory {data}")
        with tempfile.TemporaryDirectory(dir=pair.parent) as tmp:
            new = Path(tmp)/"pair"
            new.mkdir()
            shutil.copytree(data, new/"seed")
            if history is not None:
                # Rebuild driver binaries separately. Only replay the same recorded
                # shaders, pipeline descriptions and draw decisions on both hosts.
                (new/"history").mkdir()
                for name in ("created-shaders.bin", "created-pipelines.bin",
                             "drawn-pipelines.txt", "quad-pipelines.txt"):
                    src = history/name
                    if src.is_file() and not src.is_symlink():
                        shutil.copyfile(src, new/"history"/name)
            (new/"manifest.json").write_text(json.dumps(manifest, indent=2))
            new.rename(pair)
    if json.loads((pair/"manifest.json").read_text()) != manifest:
        raise ValueError("Binary, game, GPTK or settings changed. Use a new comparison name.")
    home = pair/translator
    data_dir = home/"data"
    # vodka.sh creates an empty data directory even for prepare-shaders.
    # A completed preparation can resume, but never merge into a save.
    empty = (data_dir.is_dir() and not data_dir.is_symlink() and not any(data_dir.iterdir()))
    if (home/"game.log").exists() or (data_dir.exists() and not (history is not None and empty)):
        raise ValueError(f"Already recorded {home}. Use a new comparison name.")
    return home


def learn_stalls(log, pipelines):
    """Feed the bounded variant predictor before the game's cache writer starts."""
    drawn = pipelines/"drawn-pipelines.txt"
    hints = pipelines/"macos-hitch-pipelines.txt"
    if not drawn.is_file() or hints.is_symlink() or log.is_symlink():
        return 0
    # Require a single long wait, not the sum of concurrent recording threads.
    # Only previously drawn single-target geometry can seed this predictor.
    slow = set()
    with log.open(errors="replace") as lines:
        for line in lines:
            if "stall on draw/dispatch" not in line:
                continue
            fields = dict(re.findall(r'\b(\w+)=("[^"]*"|\S+)', plain_line(line)))
            key = fields.get("key", "")
            if (fields.get("kind") == '"graphics_depth"' and fields.get("rts") == "1"
                    and re.fullmatch(r"[1-9][0-9]{2,}", fields.get("ms", ""))
                    and re.fullmatch(r"[0-9a-f]{32}", key)):
                slow.add(key)
    slow.intersection_update(drawn.read_text(errors="replace").splitlines())
    previous = hints.read_bytes() if hints.exists() else b""
    slow.difference_update(previous.decode(errors="replace").splitlines())
    if slow:
        with hints.open("ab") as f:
            if previous and not previous.endswith(b"\n"):
                f.write(b"\n")
            f.write("".join(key + "\n" for key in sorted(slow)).encode())
    return len(slow)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("translator", choices=("rosetta", CROSS))
    parser.add_argument("--wine", help="Wine root, bin/wine, MetalSharp Wine or CrossOver application")
    parser.add_argument("--gptk", help="GPTK 4 beta 4 redist/lib or containing directory")
    parser.add_argument("--console", choices=("series-s", "series-x"), default="series-s",
                        help="console model for the isolated reflection comparison")
    parser.add_argument("--output", choices=tuple(OUTPUT_SIZES), default="720p",
                        help="output size (1440p requires --render-mode 960p, 1080p or native)")
    parser.add_argument("--render-mode", choices=sorted(set().union(*RENDER_SCALES.values())),
                        help="select internal render scale; Series X intermediate sizes require native")
    parser.add_argument("--no-effects", action="store_true", help="disable screen effects and sharpening for this launch")
    texture = parser.add_mutually_exclusive_group()
    texture.add_argument("--soft-textures", action="store_true", help="reduce fine texture shimmer with a +0.5 mip bias")
    texture.add_argument("--fine-textures", action="store_true", help="favor finer texture detail with a -0.25 mip bias")
    parser.add_argument("--line-aa", action="store_true", help="smooth diagonal steps after MetalFX instead of sharpening")
    parser.add_argument("--fence-probe", action="store_true", help="probe near-ready Mac fences before sleeping")
    parser.add_argument("--anisotropy", type=int, choices=(2, 4, 8, 16), help="minimum filtering on eligible samplers")
    parser.add_argument("--full-reflections", action="store_true", help="trace water and glass at full detail without Ultra GI")
    parser.add_argument("--lighting-trial", action="store_true", help="one run with corrected material and shadow shaders")
    parser.add_argument("--free-roam", help="play an isolated local save copy")
    parser.add_argument("--draw-distance", type=int, choices=(50, 60, 70, 80, 90, 100, 125, 150),
                        help="object and grass detail distance as a percentage of the title default")
    parser.add_argument("--verified-renderer", action="store_true", help="use the pinned x64 rollback build for play")
    parser.add_argument("--reflection-trial", action="store_true", help="isolated x64 native 1440p or Series X 4K full-reflection trial")
    parser.add_argument("--validate-options", action="store_true", help=argparse.SUPPRESS)
    parser.add_argument("--benchmark-profile", choices=("city", "night", "rain", "water"),
                        help="use a matching private snapshot from benchmark-seeds with --motion")
    parser.add_argument("--streaming", action="store_true", help="prepare texture bursts and reuse matching warm pages")
    parser.add_argument("--native-half", action="store_true", help="experimental Metal half-precision shader arithmetic")
    parser.add_argument("--barrier-after", action="store_true", help="scope direct texture destination waits")
    parser.add_argument("--pipeline-cache", action="store_true", help="request MetalSharp classic pipeline caching")
    parser.add_argument("--mesh-prune", action="store_true",
                        help="CrossArch comparison: omit mesh outputs absent from the pixel signature")
    parser.add_argument("--parallel-render", action="store_true",
                        help="CrossArch Ultra: split RT preparation and prioritize blocked translators")
    parser.add_argument("--texture-cache-gb", type=int, choices=(2, 4, 8, 12, 16, 24, 32),
                        help="ceiling in GiB for reusing released textures (default: automatic)")
    parser.add_argument("--compact-hud", action="store_true", help="try the shared SDR HUD pass at 1440p")
    parser.add_argument("--fsr4", choices=setup.FSR4_MODES)
    parser.add_argument("--fsr4-src", type=Path, help="trusted fsr4-native-macos source checkout")
    parser.add_argument("--temporal-test", choices=("normal", "reverse"),
                        help="sample line stability with standard or reversed MetalFX jitter")
    parser.add_argument("--gpu-times", action="store_true", help="profile GPU passes during play (adds timestamp overhead)")
    parser.add_argument("--learn-stalls", action="store_true",
                        help="prioritize slow material variants and recover cached draws during play startup")
    parser.add_argument("--vsync", action="store_true",
                        help="synchronize presentation and disable tearing instead of refresh pacing")
    parser.add_argument("--fullscreen", action="store_true", help="start in borderless fullscreen")
    parser.add_argument("--hud", choices=("off", "mini", "full", "metal"),
                        help="initial performance display; Metal uses Apple's HUD instead of VODKA's")
    parser.add_argument("--no-play-log", action="store_true", help="skip gameplay tracing and the session log")
    parser.add_argument("--thread-qos", action="store_true",
                         help="request MetalSharp Wine's user-initiated thread QoS for both sides of a pair")
    parser.add_argument("--frame-priority", action="store_true",
                         help="request higher Wine priority for the GPU completion relay and presentation timer")
    parser.add_argument("--real-frames", action="store_true",
                        help="disable interpolation and use the small performance panel")
    parser.add_argument("--fps", choices=("30", "40", "60"), default="30",
                        help="game frame-rate cap before interpolation")
    parser.add_argument("--prewarm", action="store_true",
                        help="full preparation for play; balanced preparation from a shared snapshot for a pair")
    parser.add_argument("--draw-history", type=Path, metavar="DIR",
                        help="also queue exact pipeline keys from a prior pipelines directory during --play")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--check", action="store_true", help="check files only (default)")
    mode.add_argument("--probe", action="store_true", help="test translation and D3D12 without the game")
    mode.add_argument("--prepare-only", action="store_true",
                      help="fully prepare the private play cache without starting the game")
    mode.add_argument("--run", metavar="PAIR", help="launch one side of a named Series S comparison")
    mode.add_argument("--play", action="store_true",
                      help="play with your regular save, sound and controller in a private Wine prefix")
    parser.add_argument("--arm64ec", action="store_true",
                        help="use native batch operations in an isolated CrossArch profile")
    parser.add_argument("--native-host", action="store_true",
                        help="use the ARM64EC executable in a separate CrossArch prefix; play requires a package")
    parser.add_argument("--native-package", type=Path,
                        help="use a checksummed ARM64EC build directory with --native-host")
    parser.add_argument("--motion", choices=("control", "candidate"),
                        help="hidden CrossArch route on a copied --run save; control disables band and layout reuse")
    args = parser.parse_args(argv)
    binary_path = BINARY
    if args.native_package and not args.native_host:
        parser.error("--native-package requires --native-host")
    if args.native_host:
        if (args.translator != CROSS or args.arm64ec or args.verified_renderer
                or not (args.run or args.prepare_only or (args.play and args.native_package))):
            parser.error("--native-host needs CrossArch --run, --prepare-only or packaged --play without the helper DLL")
        binary_path = NATIVE_HOST
        if args.native_package:
            folder = args.native_package.expanduser().resolve()
            binary_path = folder/"vodka.exe"
            package = json.loads((folder/"build.json").read_text())
            files = [binary_path, *(p for p in (folder/"shader-replace").rglob("*") if p.is_file())]
            if (package.get("arch") != "arm64ec" or len(files) < 2
                    or {str(p.relative_to(folder)): setup.digest(p) for p in files} != package.get("sha256")):
                raise ValueError("Native executable or paired shader package changed.")
            session_report.shader_count(folder/"shader-replace")
    if args.verified_renderer:
        if not args.play or args.translator != CROSS or args.arm64ec:
            parser.error("Verified rollback requires CrossArch play")
        binary_path = ROOT.parent/"builds/vodka/750ac18a/vodka.exe"
        if setup.digest(binary_path) != "a613bb35322d456fb82e1503084ec8ee538f64fb65c41256742e26d27c531901":
            raise ValueError("Rollback executable does not match the verified build.")
        args.full_reflections = False
    if args.benchmark_profile and (not args.motion or args.output != "1080p" or args.render_mode not in ("1080p", "native")):
        parser.error("Benchmark profiles require --motion at native 1080p")
    midpoint = args.output in MIDPOINTS
    if midpoint and not (args.console == "series-x" and args.render_mode == "native"
                         and (args.motion or args.output in ("1512p", "1620p"))):
        parser.error("Intermediate sizes require Series X native rendering; play supports 1512p or 1620p")
    series_x_qhd = args.console == "series-x" and args.output == "1440p" and args.render_mode == "native"
    hd_fg = args.console == "series-s" and args.output == "1080p" and args.render_mode in (
        "quality", "900p", "960p", "1008p", "1080p")
    if args.motion and (args.translator != CROSS or not args.run or not (args.real_frames or midpoint or hd_fg or series_x_qhd)
                        or args.fullscreen or args.arm64ec or not args.streaming or args.hud == "metal"):
        parser.error("--motion needs windowed crossarch --run, --streaming and a supported real or generated mode")
    if args.arm64ec:
        if args.translator != CROSS or not (args.play or args.run or args.prepare_only):
            parser.error("--arm64ec requires crossarch with --play, --run or --prepare-only")
        if not KERNELS.is_file():
            raise ValueError("Build the ARM64EC DLL with tools/macos/arm64ec/build.sh first.")
    variant = "crossarch-ec" if args.arm64ec else args.translator
    if args.native_host:
        variant = "crossarch-native"
    native_4k = args.output == "4k" and args.render_mode == "native"
    if native_4k and args.console != "series-x":
        parser.error("native 4K requires Series X")
    if args.reflection_trial:
        if (args.translator != CROSS or args.verified_renderer or args.native_host or args.arm64ec
                or not (args.play or args.prepare_only or args.check or args.motion or ((midpoint or series_x_qhd) and args.probe)) or not args.full_reflections
                or args.output not in ("1440p", "4k", *MIDPOINTS) or args.render_mode != "native"):
            parser.error("--reflection-trial requires CrossArch, full reflections and native 1440p or Series X native 4K")
        variant = "crossarch-reflections"
        # The pinned reflection renderer predates these output choices.
        if not args.validate_options and not (midpoint and args.motion):
            binary_path = reflection_trial(midpoint or series_x_qhd)
    if args.console == "series-x":
        if not args.reflection_trial:
            parser.error("Series X comparison requires --reflection-trial")
        variant += "-series-x"
    if args.motion:
        variant += "-" + args.motion
    if args.no_play_log and (not (args.play or args.check) or args.gpu_times or args.temporal_test):
        parser.error("--no-play-log requires play or check without diagnostics")
    if args.temporal_test and not ((args.play or args.check) and args.real_frames and
                                   args.output == "1440p" and args.render_mode == "1080p" and not args.gpu_times):
        parser.error("--temporal-test needs 1080p to 1440p real-frame play or check without GPU profiling")
    if args.gpu_times and not (args.play or args.check or args.motion):
        parser.error("--gpu-times requires --play, --motion or --check")
    if args.learn_stalls and (not args.play or args.prewarm):
        parser.error("--learn-stalls requires selective --play without --prewarm")
    if args.output == "1440p" and not args.render_mode:
        parser.error("--output 1440p requires --render-mode 960p, 1080p or native")
    if args.output == "1440p" and args.render_mode == "native" and not (args.real_frames or series_x_qhd):
        parser.error("Series S native 1440p requires --real-frames")
    if args.render_mode and args.render_mode not in RENDER_SCALES.get(args.output, {}):
        parser.error("unsupported render mode for this output size")
    if args.prewarm and not (args.play or args.run):
        parser.error("--prewarm requires --play or --run")
    history = None
    if args.draw_history is not None:
        if not args.play:
            parser.error("--draw-history requires --play and cannot affect comparison runs")
        history = args.draw_history.expanduser().resolve()
        if not (history/"drawn-pipelines.txt").is_file():
            parser.error("Choose a pipelines directory containing drawn-pipelines.txt")
    if args.run is not None and not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_-]{0,63}", args.run):
        parser.error("--run needs a new pair name using letters, numbers, underscores or hyphens")
    if args.free_roam is not None and not args.play:
        parser.error("--free-roam requires --play")
    roam = save_sync.roam_data(HOME, args.free_roam) if args.free_roam is not None else None
    visual = roam is not None and (roam.parent/"visuals-3773650d").is_file()
    if visual:
        if args.native_host or args.arm64ec or args.verified_renderer or args.translator != CROSS:
            parser.error("Lighting & Weather requires the current CrossArch x64 renderer.")
        if args.console == "series-x" and (midpoint or series_x_qhd):
            if binary_path.parent.name not in ("bc7bf8fc", PORTABLE.name):
                binary_path = checked_renderer(ROOT.parent/"builds/vodka/3773650d",
                                               "9fd87a1571cff059802044c901ef00db7ea003e64a2dc74a59a54a3a71bc6f6c")
        elif binary_path != PORTABLE/"vodka.exe":
            parser.error("Choose Quality or Smooth for the lighting and weather copy.")
        print("Free Roam: shadow tiles, local lighting and dynamic weather enabled.", flush=True)
    if args.lighting_trial and not (args.console == "series-x" and (midpoint or series_x_qhd)
                                    and (args.play or args.motion or args.check)):
        parser.error("--lighting-trial requires a native Series X play, check or motion run")
    trial_pack = lighting_pack() if args.lighting_trial and not args.validate_options and not visual else None
    if trial_pack:
        print("Lighting comparison: material curve and nine-sample shadow average (af9f0e27).", flush=True)
    if args.validate_options:
        if not args.check or args.play or args.run or args.prepare_only:
            parser.error("--validate-options requires --check")
        return
    saved = json.loads(setup.CONFIG.read_text()) if setup.CONFIG.exists() else {}
    arm = args.translator == CROSS
    mesh_request = HOME/"mesh-prune-next"
    one_shot = arm and args.play and mesh_request.is_file()
    if one_shot:
        args.mesh_prune = True
    timing_request = HOME/"gpu-times-next"
    time_next = arm and args.play and timing_request.is_file()
    if time_next:
        if args.mesh_prune or args.temporal_test:
            parser.error("The pending GPU baseline needs mesh pruning and temporal tests off")
        args.gpu_times = True
        args.no_play_log = False
    if args.mesh_prune and not (arm and (args.play or args.check)):
        parser.error("--mesh-prune requires crossarch play or check")
    if args.parallel_render and not arm:
        parser.error("--parallel-render requires crossarch")
    name = "MetalSharp-Wine.app" if arm else "MetalSharp-Wine-x86_64.app"
    local = ROOT/"target/macos"/name
    wine_arg = args.wine or (os.getenv("VODKA_ARM_WINE") if arm else None)
    if not wine_arg and local.is_dir():
        wine_arg = local
    if not wine_arg and arm:
        raise ValueError("Supply --wine with a native ARM64 Wine app that supports 4 KiB pages.")
    root = Path(wine_arg or saved.get("wine") or setup.default_wine()).expanduser()
    app_loader = root / "Contents/MacOS/wine"
    wine = setup.wine_path(app_loader.resolve() if app_loader.is_file() else root)
    pe_arch = "aarch64" if arm else "x86_64"
    toolkit = args.gptk or os.getenv("VODKA_COMPARE_GPTK")
    bundled = wine.parent.parent / "share/metalsharp/runtime/d3dmetal-gptk4-beta4"
    if not toolkit and bundled.is_dir():
        toolkit = bundled
    if not toolkit:
        try:
            toolkit = setup.gptk_path(wine.parent.parent, pe_arch)
        except ValueError:
            toolkit = saved.get("gptk")
    if not toolkit:
        raise ValueError("Supply --gptk with GPTK 4 beta 4. " + setup.GPTK_LINK)
    lib = setup.gptk_path(toolkit, pe_arch)
    version = validate(args.translator, wine, lib)
    print(f"Requested {args.translator} with {wine} and D3DMetal {version} from {lib}", flush=True)
    launch = bool(args.run or args.play or args.prepare_only)
    if not args.probe and not launch:
        print("Files checked. Use --probe to verify the loaded translator without opening the game.")
        return

    base = HOME/"translator-comparison"
    base.mkdir(parents=True, exist_ok=True)
    # Use the same scheduling request on both sides of a comparison. Never
    # inherit WINE_THREAD_QOS or change Wine's regular launcher environment.
    overrides = {"WINE_THREAD_QOS": "1"} if args.thread_qos else {}
    if visual:
        overrides["LARP_WEATHER_FIX"] = "1"
    if args.frame_priority:
        overrides["LARP_MACOS_FRAME_PRIORITY"] = "1"
    overrides["LARP_FRAME_RATE"] = args.fps
    if args.mesh_prune:
        overrides["LARP_MESH_DECLARED_PRUNE"] = "1"
    if args.fence_probe:
        overrides["LARP_MACOS_FAST_WAIT"] = "1"
    if args.anisotropy:
        overrides["LARP_ANISOTROPY"] = str(args.anisotropy)
    if args.draw_distance is not None:
        overrides["LARP_DRAW_SCALE"] = f"{args.draw_distance}%"
    if args.full_reflections:
        overrides["LARP_FULL_REFLECTIONS"] = "1"
    if args.streaming:
        overrides["LARP_MACOS_STREAMING"] = "1"
    if args.native_half:
        overrides["LARP_MACOS_NATIVE_F16"] = "1"
    if args.barrier_after:
        overrides["LARP_MACOS_BARRIER_AFTER"] = "1"
    if args.pipeline_cache:
        # Hold cache mode constant when comparing Wine or scheduler changes.
        overrides["METALSHARP_PIPELINE_CACHE"] = "1"
    if args.parallel_render:
        overrides.update(LARP_P78_SPLIT="1", LARP_SUBRENDER_LPT="dynamic",
                         LARP_LIGHTING_SPLIT="0", LARP_P11_SPLIT="0", LARP_LIGHTING_BOOST="0",
                         LARP_RT_PHASE_BOOST="1", LARP_HEAP_PASS_HELPERS="4",
                         LARP_THIN_PRIORITY="demand", LARP_THIN_BOOST="highest", LARP_DSTORAGE_YIELD_MS="1")
    else:
        # An unset helper count auto-starts a pool even on the serial path.
        overrides["LARP_HEAP_PASS_HELPERS"] = "0"
    if args.texture_cache_gb:
        overrides["LARP_KEPT_MIPS_MB"] = str(args.texture_cache_gb * 1024)
    if args.compact_hud:
        overrides["LARP_MACOS_COMPOSITE"] = "compact"
    if args.fsr4 and args.fsr4 != "off":
        if not args.fsr4_src:
            parser.error("--fsr4 requires --fsr4-src PATH")
        overrides.update(VODKA_FSR4=args.fsr4, VODKA_FSR4_SRC=str(args.fsr4_src.expanduser().resolve()))
    if args.real_frames:
        overrides.update(LARP_FRAME_GENERATION="off", LARP_PERF_OVERLAY="mini", LARP_PANEL_SCALE="75")
    if args.native_host and args.run and args.prewarm:
        overrides["LARP_LAZY_PIPELINES"] = "0"
    elif args.run and args.prewarm and not args.motion:
        overrides.update(LARP_LAZY_PIPELINES="1", LARP_MACOS_OVERLAP_PREWARM="extended")
    if args.output != "720p":
        scale = (RENDER_SCALES[args.output][args.render_mode] if args.render_mode
                 else setup.SERIES_S_SCALES[args.output])
        overrides.update(LARP_RESOLUTION=OUTPUT_SIZES[args.output], LARP_UPSCALER_SCALE=scale)
    if args.no_effects:
        overrides.update(LARP_DEPTH_OF_FIELD="off", LARP_VIGNETTE="off", LARP_AIM_VIGNETTE="off",
                         LARP_DARK_EDGES="off", LARP_HEAT_HAZE="off", LARP_SHARPENING="0")
    if args.soft_textures:
        overrides["LARP_MIP_BIAS"] = "0.5"
    elif args.fine_textures:
        overrides["LARP_MIP_BIAS"] = "-0.25"
    if args.line_aa:
        overrides.update(LARP_LINE_AA="1", LARP_SHARPENING="0", LARP_UPSCALER="dlss")
    if args.temporal_test:
        overrides["LARP_TEMPORAL_TEST"] = "1"
        if args.temporal_test == "reverse":
            overrides["LARP_DLSS_JITTER"] = "negate"
    if args.render_mode == "1080p" and args.output == "1440p":
        overrides.update(LARP_MACOS_EXACT_1080P="1", LARP_UPSCALER="dlss")
    if args.render_mode == "native" and args.output in ("1440p", "4k", *MIDPOINTS):
        overrides["LARP_UPSCALER"] = "dlss"
    if (native_4k or midpoint or series_x_qhd or hd_fg) and not args.real_frames:
        overrides.update(LARP_MVFG_FALLBACK="0", LARP_PANEL_SCALE="75")
    if args.render_mode in ("960p", "1008p", "1080p"):
        overrides.update(LARP_PERF_OVERLAY="mini", LARP_PANEL_SCALE="75")
        if not args.real_frames:
            overrides["LARP_MVFG_FALLBACK"] = "0"
    if args.vsync:
        overrides.update(LARP_VSYNC="1", LARP_NO_TEARING="1")
    if args.fullscreen:
        overrides["LARP_DISPLAY_MODE"] = "borderless"
        picture = {**SETTINGS, **overrides}
        size, scale = fullscreen_output(picture["LARP_RESOLUTION"], picture["LARP_UPSCALER_SCALE"],
                                        setup.main_display_size())
        if args.render_mode == "1080p" and size == "1920x1200":
            # Unlike native, the 1080p preset holds its vertical budget on 16:10.
            # 0.9 rounds down in f32, just below the 1072/1088 tile midpoint.
            scale = "0.9000001"
        overrides.update(LARP_RESOLUTION=size, LARP_UPSCALER_SCALE=scale)
    if args.hud:
        overrides.update(LARP_PERF_OVERLAY="off" if args.hud == "metal" else args.hud,
                         MTL_HUD_ENABLED="1" if args.hud == "metal" else "0")
    if launch:
        if binary_path == PORTABLE/"vodka.exe" and not args.reflection_trial:
            binary_path = reflection_trial()
        if not binary_path.is_file() or not saved.get("game"):
            raise ValueError("Run ./start-macos.sh --setup first to build the shared macdev binary.")
        # Older builds trust VirtualApple alone and can mislabel CrossArch.
        with binary_path.open("rb") as f, mmap.mmap(f.fileno(), 0, access=mmap.ACCESS_READ) as binary:
            if args.native_host:
                pe = int.from_bytes(binary[60:64], "little")
                # LLD's hybrid image uses AMD64 in the on-disk PE header.
                # Only the EC host compiles the architecture marker below.
                if (binary[:2] != b"MZ" or binary[pe:pe+4] != b"PE\0\0"
                        or binary[pe+4:pe+6] not in (b"\x64\x86", b"\x41\xa6")
                        or binary.find(b"ARM64EC host executable") < 0):
                    raise ValueError("Expected the ARM64EC VODKA host, not an x64 or helper build.")
            exact_preload = binary.find(b"LARP_MACOS_EXACT_DRAWS") >= 0
            strict_pack = binary.find(b"LARP_MACOS_EXPECT_SHADERS") >= 0
            if midpoint and (not strict_pack or binary.find(OUTPUT_SIZES[args.output].encode()) < 0):
                raise ValueError("Rebuild the x64 renderer with intermediate output sizes.")
            if args.benchmark_profile and binary.find(b"LARP_MACOS_ROUTE") < 0:
                raise ValueError("Rebuild for benchmark profile support.")
            if args.motion and binary.find(b"LARP_MACOS_MOTION") < 0:
                raise ValueError("Rebuild with hidden motion support before benchmarking.")
            if binary.find(b"VODKA_COMPARE_TRANSLATOR") < 0:
                raise ValueError("Rebuild with ./start-macos.sh --setup for in-process translator checks.")
            if args.full_reflections and binary.find(b"LARP_FULL_REFLECTIONS") < 0:
                raise ValueError("Rebuild the macdev executable for full-detail reflections.")
            depth_replay = binary.find(b"macos-recent-depth-v1.txt") >= 0
            if args.arm64ec and binary.find(b"VODKA_ARM64EC") < 0:
                raise ValueError("Rebuild the macdev executable with ARM64EC support first.")
            if history and binary.find(b"LARP_MACOS_DRAW_HISTORY") < 0:
                raise ValueError("Rebuild with ./start-macos.sh --setup for draw history support.")
            if args.mesh_prune and binary.find(b"LARP_MESH_DECLARED_PRUNE") < 0:
                raise ValueError("Rebuild with ./start-macos.sh --setup for mesh pruning support.")
        # Staging copies only the executable. Keep packaged replacements paired
        # with it instead of picking up a different build from the checkout.
        replacements = trial_pack or binary_path.parent / "shader-replace"
        if args.verified_renderer:
            # The verified control used translation only, even on wide heaps.
            replacements = HOME/"rollback-translated"
            replacements.mkdir(exist_ok=True)
            if replacements.is_symlink() or any(replacements.iterdir()):
                raise ValueError("Rollback shader folder must be empty.")
        elif strict_pack:
            if not replacements.is_dir():
                replacements = binary_path.parents[2]/"shader-replace"
            count = session_report.shader_count(replacements)
            overrides["LARP_MACOS_EXPECT_SHADERS"] = str(count)
            print(f"Verified matching shader layouts: {count} programs each.", flush=True)
        if replacements.is_dir():
            overrides["LARP_SHADER_REPLACE"] = "Z:" + str(replacements.resolve()).replace("/", "\\")
        seed = HOME/"data"
        if args.benchmark_profile:
            seed = HOME/"benchmark-seeds"/args.benchmark_profile
            if not seed.is_dir() or seed.is_symlink() or not any(seed.iterdir()) or any(p.is_symlink() for p in seed.rglob("*")):
                raise ValueError(f"Provide a private copied save for {args.benchmark_profile} in {seed}")
            overrides["LARP_MACOS_ROUTE"] = args.benchmark_profile
        game = setup.resolve_game(saved["game"], interactive=False)
        fxc = setup.compiler(True)
        manifest = dict(binary=setup.digest(binary_path), game=str(game), game_hash=setup.GAME_HASH,
                        version=version, shared=setup.digest(lib/"external/libd3dshared.dylib"),
                        d3dmetal=setup.digest(lib/"external/D3DMetal.framework/Versions/A/D3DMetal"),
                        fxc=setup.digest(fxc), settings={**SETTINGS, **overrides})
        if args.play or args.prepare_only:
            home = base/".play"/variant
        else:
            pair = base/args.run
            cache = Path("cache")/f"d3dmetal-{version}"/"pipelines"
            source = HOME/cache if args.prewarm and not args.motion else None
            if args.native_host and args.prewarm:
                previous = base/".play"/CROSS
                source = previous/cache
                if exact_preload:
                    keys = session_report.stalled_draws(sorted(previous.glob("play-*.log"), reverse=True)[:8], source)
                    if keys:
                        overrides["LARP_MACOS_EXACT_DRAWS"] = ",".join(keys)
                        manifest["settings"].update(overrides)
            home = pair_home(pair, variant, manifest, seed, source)
    else:
        home = base/".probes"/args.translator

    home.mkdir(parents=True, exist_ok=True)
    # setup.runtime stages private links without editing the selected application.
    env = settings(home, args.translator, setup.runtime(wine, lib, home=home), lib)
    env.update(overrides)
    if args.motion:
        bench = home if args.native_host else HOME/"motion16"
        if args.reflection_trial:
            bench = HOME/("motion-reflections-" + args.console)
            if args.prewarm:
                env["LARP_LAZY_PIPELINES"] = "0"
        if args.native_host and args.prewarm and not (bench/cache).exists():
            shutil.copytree(pair/"history", bench/cache)
        else:
            (bench/cache).mkdir(parents=True, exist_ok=True)
        env.update(LARP_MACOS_MOTION=args.motion, WINEPREFIX=str(bench/"prefix"),
                   LARP_TEST_WINEPREFIX=str(bench/"prefix"),
                   LARP_CACHE_DIR="Z:" + str((bench/cache).parent).replace("/", "\\"))
    if arm and (args.play or (args.motion and args.reflection_trial)):
        # Expose physical pixels on a 4K display running at 1920x1080 points.
        # Clear the persisted setting when returning to a lower output.
        high_res = midpoint or args.output == "4k" or (args.output == "1440p" and args.render_mode == "native")
        env["VODKA_RETINA"] = "Y" if high_res else "N"
        print(f"Wine Retina mode: {env['VODKA_RETINA']}", flush=True)
        # Keep borderless windows under macOS Spaces. Explicitly clear the
        # immersive capture setting persisted by earlier single-display launches.
        env["VODKA_FULLSCREEN_CAPTURE"] = "N"
        print(f"Wine fullscreen display capture: {env['VODKA_FULLSCREEN_CAPTURE']}", flush=True)
    if args.thread_qos:
        print("Requesting WINE_THREAD_QOS=1 (requires Wine support)", flush=True)
    evidence = probe(env)
    if not launch:
        return
    # Keep NGX detection markers, compiler DLL, bindings and mods separate from
    # the normal executable. A comparison never loads the user's mods.
    private_bin = roam.parent/"bin" if visual else play_bin(home, roam, args.arm64ec)
    trainer = not visual and private_bin != home/"bin"
    if trainer:
        env["WINEDLLOVERRIDES"] = "xinput1_4=b"  # Shader preparation only.
    private_bin.mkdir(exist_ok=True)
    if visual and (home/"bin/bindings.ini").is_file() and not (private_bin/"bindings.ini").exists():
        shutil.copy2(home/"bin/bindings.ini", private_bin/"bindings.ini")
    with tempfile.TemporaryDirectory(dir=private_bin) as temp:
        staged = Path(temp)/"vodka.exe"
        shutil.copy2(binary_path, staged)
        if setup.digest(staged) != manifest["binary"]:
            raise ValueError("Shared build changed during the probe. Retry with the finished build.")
        staged.replace(private_bin/"vodka.exe")
        if args.arm64ec:
            dll = Path(temp)/KERNELS.name
            shutil.copy2(KERNELS, dll)
            digest = setup.digest(dll)
            if digest != setup.digest(KERNELS):
                raise ValueError("ARM64EC DLL changed during staging. Retry after building.")
            dll.replace(private_bin/KERNELS.name)
            (home/"arm64ec.sha256").write_text(digest + "\n")
            env["VODKA_ARM64EC"] = "1"
    (private_bin/"nvngx_dlss.dll").touch(exist_ok=True)
    env["VODKA_COMPARE_BIN"] = str(private_bin)
    (home/"probe.txt").write_text(f"{wine}\n{lib}\n{evidence}")
    env["VODKA_FXC"] = str(fxc)
    if args.prepare_only:
        subprocess.run(["sh", "tools/macos/vodka.sh", "prewarm", str(game.parent)],
                       env=env, cwd=ROOT, check=True)
        return
    if args.play:
        # Only explicit play uses normal progress. Wine and caches stay private.
        if roam is not None:
            data = roam
            env["LARP_MODS_DIR"] = "Z:" + str(HOME/"free-roam/mods").replace("/", "\\")
        else:
            data = HOME/"data"
            data.mkdir(exist_ok=True)
        env["LARP_DATA_DIR"] = "Z:" + str(data).replace("/", "\\")
        if history:
            env["LARP_MACOS_DRAW_HISTORY"] = "Z:" + str(history).replace("/", "\\")
            print(f"Using read-only pipeline history from {history}", flush=True)
        env.pop("LARP_MACOS_MUTE")
        env.pop("VODKA_SWITCH_PAD")
        print(f"Using {'Free Roam' if args.free_roam else 'Story'} save folder {data}", flush=True)
        log = home/f"play-{time.time_ns()}.log"
        if args.temporal_test:
            log = home/f"temporal-{args.temporal_test}-{time.time_ns()}.log"
        if args.gpu_times:
            log = home/f"gpu-times-{time.time_ns()}.log"
            print("GPU timing run: compare pass costs, not overall FPS.", flush=True)
        stage = HOME/"launch.lock"/"stage"
        if stage.parent.is_dir():
            env["VODKA_PLAY_STAGE"] = str(stage)
        if args.prewarm:
            if "VODKA_PLAY_STAGE" in env:
                stage.write_text("preload")
            print("Prewarming shaders and pipelines before launch. This can take a long time.", flush=True)
            # The prewarm subcommand includes this prefix's captured shader containers.
            # Run it with the same executable, device, settings and cache as play.
            subprocess.run(["sh", "tools/macos/vodka.sh", "prewarm", str(game.parent)],
                           env=env.copy(), cwd=ROOT, check=True)
            env["LARP_LAZY_PIPELINES"] = "0"
            if arm and exact_preload and not args.verified_renderer:
                try:
                    logs = list(home.glob("play-*.log"))
                    if args.native_host:
                        logs.extend((base/".play"/CROSS).glob("play-*.log"))
                    logs = sorted(logs, key=lambda p: p.name, reverse=True)[:8]
                    keys = session_report.stalled_draws(logs, home/"cache"/f"d3dmetal-{version}"/"pipelines")
                    if keys:
                        env["LARP_MACOS_EXACT_DRAWS"] = ",".join(keys)
                        print(f"Prioritizing {len(keys)} previously stalled draws during full preload.", flush=True)
                except OSError as exc:
                    print(f"Skipping optional draw priority: {exc}", file=sys.stderr)
            print("Shader preparation finished. Starting with full pipeline preloading.", flush=True)
        else:
            env["LARP_MACOS_OVERLAP_PREWARM"] = "extended"
            if args.learn_stalls:
                env["LARP_MACOS_CACHED_DRAWS"] = "1"
                if arm and args.streaming:
                    env["LARP_MACOS_HITCH_REPLAY"] = "depth" if depth_replay else "1"
                if arm and (args.render_mode in ("960p", "1008p", "1080p") or (args.render_mode == "native" and args.real_frames)):
                    env["LARP_MACOS_PREWARM"] = "traversal"
                previous = max((p for p in home.glob("play-*.log") if p.is_file()), default=None)
                if previous:
                    count = learn_stalls(previous, home/"cache"/f"d3dmetal-{version}"/"pipelines")
                    print(f"Learned {count} new slow pipeline hints from {previous.name}", flush=True)
            if not args.no_play_log:
                env["LARP_MACOS_WARM_REQUEST"] = "Z:" + str(log.with_suffix(".warm")).replace("/", "\\")
        if args.gpu_times:
            env["LARP_CARD_TIMES"] = "1"
        if args.no_play_log:
            # Keep setup/probe failures visible. Disable tracing only for the game,
            # after shader preparation and learning from the last recorded drive.
            env.update(LARP_LOG="off", LARP_HITCH_MS="0", FSR4_HOOK_LOG=os.devnull)
    else:
        if args.motion and args.prewarm:
            with (home/"prepare.log").open("xb") as stream:
                subprocess.run(["sh", "tools/macos/vodka.sh", "prewarm", str(game.parent)],
                               env=env, cwd=ROOT, stdout=stream, stderr=subprocess.STDOUT, check=True)
        elif args.prewarm and not (home/"prepared.ok").is_file():
            # No driver cache from a previous probe or failed attempt may
            # advantage one side. Refuse to overwrite an existing cache.
            if (home/cache).exists():
                raise ValueError("Comparison cache already exists. Use a new pair name.")
            shutil.copytree(pair/"history", home/cache)
            print("Preparing compute and previously drawn graphics pipelines.", flush=True)
            with (home/"prepare.log").open("xb") as stream:
                mode = "prewarm" if args.native_host else "prewarm-balanced"
                subprocess.run(["sh", "tools/macos/vodka.sh", mode, str(game.parent)],
                               env=env, cwd=ROOT, stdout=stream, stderr=subprocess.STDOUT, check=True)
            (home/"prepared.ok").touch()
        elif args.prewarm:
            if not (home/cache).is_dir():
                raise ValueError("Prepared cache missing. Use a new comparison name.")
            print("Reusing completed pipeline preparation.", flush=True)
        if args.prewarm and (home/"data").exists():
            # rmdir fails closed if any file appeared during preparation.
            (home/"data").rmdir()
        shutil.copytree(pair/"seed", home/"data")
        log = home/"game.log"
        if args.gpu_times:
            env.update(LARP_CARD_TIMES="1", LARP_PASS_TIMES="1")
    if trainer:
        env["WINEDLLOVERRIDES"] = "xinput1_4=n,b"
        print("Free Roam: VISE 0.9.8 enabled for this copy only.", flush=True)
    if not args.no_play_log:
        print(f"Recording {variant} to {log}", flush=True)
    with (open(os.devnull, "wb") if args.no_play_log else log.open("xb")) as stream:
        # Consume only after the runtime probe and prewarm succeeded.
        if one_shot:
            mesh_request.unlink()
            print("Mesh pruning enabled for this launch only.", flush=True)
        if time_next:
            timing_request.unlink()
        with session_report.monitor(env, home, strict_pack and args.streaming) as pressure:
            subprocess.run(["sh", "tools/macos/vodka.sh", "run", "--console", args.console, str(game),
                            "--execute", "--", "-skipToIIS"], env=env, cwd=ROOT, stdout=stream,
                           stderr=subprocess.STDOUT, check=True)
    if args.play and not args.no_play_log:
        try:
            session_report.save(log, HOME, pressure)
        except (OSError, ValueError) as exc:
            print(f"Could not summarize session: {exc}", file=sys.stderr)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.SubprocessError) as exc:
        sys.exit(f"VODKA runtime comparison: {exc}")
