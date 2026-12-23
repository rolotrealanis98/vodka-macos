"""Exercise the comparison launcher without Wine, game data or a GPU."""
from pathlib import Path
import json
import os
import plistlib
import subprocess
import struct
import tempfile
import unittest
from unittest.mock import patch

import translator as t


class Comparison(unittest.TestCase):
    def test_trainer_is_scoped_to_one_copy_and_rejects_unverified_adapters(self):
        home = self.root/"play"
        copy = self.root/"copies"/"drive"
        (copy/"vise").mkdir(parents=True)
        (copy/"vise/xinput1_4.dll").write_bytes(b"unrecognized")
        self.assertEqual(t.play_bin(home, None, False), home/"bin")
        self.assertEqual(t.play_bin(home, copy.parent/"other/data", False), home/"bin")
        with self.assertRaisesRegex(ValueError, "verified VISE"):
            t.play_bin(home, copy/"data", False)
        with self.assertRaisesRegex(ValueError, "x64"):
            t.play_bin(home, copy/"data", True)
        self.assertFalse((home/"bin/xinput1_4.dll").exists())

    def test_full_preload_orders_only_drawn_depth_keys_by_maximum_wait(self):
        a, b, c, d = [ch * 32 for ch in "abcd"]
        (self.root/"drawn-pipelines.txt").write_text(f"{a}\n{b}\n{c}\n")
        log = self.root/"play.log"
        log.write_text("".join(
            f'pipeline: stall on draw/dispatch ms={ms} kind="{kind}" rts={rts} key={key}\n'
            for key, ms, kind, rts in [(a, 70, "graphics_depth", 1), (b, 90, "graphics_depth", 6),
                                       (a, 71, "graphics_depth", 1), (c, 404, "compute", 0),
                                       (d, 600, "graphics_depth", 1)]))
        self.assertEqual(list(t.session_report.stalled_draws([log], self.root).items()), [(b, 90), (a, 71)])

    def test_native_host_rejects_live_play_and_mixed_dll_modes(self):
        for args in (["crossarch", "--play"], ["rosetta", "--run", "test"],
                     ["crossarch", "--run", "test", "--arm64ec"]):
            with self.assertRaises(SystemExit):
                t.main([*args, "--native-host"])

    def test_native_trial_replays_private_history_without_driver_blobs(self):
        exe = self.root/"vodka.exe"
        exe.write_bytes(b"MZ" + bytes(58) + struct.pack("<I", 64) + b"PE\0\0\x64\x86"
                        b"ARM64EC host executable VODKA_COMPARE_TRANSLATOR LARP_MACOS_EXACT_DRAWS")
        self.config.write_text(json.dumps({"game": "game", "gptk": "lib"}))
        (self.root/"data").mkdir()
        base = self.root/"translator-comparison"
        prev = base/".play/crossarch"
        cache = Path("cache/d3dmetal-4.0b4/pipelines")
        (prev/cache).mkdir(parents=True)
        key = "a"*32
        (prev/cache/"drawn-pipelines.txt").write_text(key + "\n")
        (prev/cache/"driver.bin").write_bytes(b"private")
        (prev/"play-1.log").write_text(f"pipeline: stall on draw/dispatch ms=80 kind=graphics_depth key={key}\n")
        with patch.object(t, "NATIVE_HOST", exe), patch("builtins.print"), \
                patch.object(t.setup, "wine_path", return_value=self.wine), \
                patch.object(t.setup, "resolve_game", return_value=self.root/"game"), \
                patch.object(t.setup, "gptk_path", return_value=self.lib), \
                patch.object(t.setup, "digest", return_value="digest"), \
                patch.object(t.setup, "compiler", return_value=self.root/"fxc"), \
                patch.object(t, "validate", return_value="4.0b4"), \
                patch.object(t, "probe", return_value="passed"), patch.object(t.subprocess, "run") as run:
            t.main(["crossarch", "--wine", "arm", "--run", "native", "--native-host", "--prewarm"])
        home = base/"native/crossarch-native"
        self.assertEqual(run.call_args_list[0].args[0][2], "prewarm")
        env = run.call_args.kwargs["env"]
        self.assertEqual(env["LARP_MACOS_EXACT_DRAWS"], key)
        self.assertEqual(env["LARP_LAZY_PIPELINES"], "0")
        self.assertEqual(env["WINEPREFIX"], str(home/"prefix"))
        self.assertFalse((home/cache/"driver.bin").exists())
        self.assertEqual((home/cache/"drawn-pipelines.txt").read_text(), key + "\n")

    @unittest.skipUnless(os.uname().sysname == "Darwin", "Darwin pressure bridge")
    def test_pressure_bridge_reads_host_and_cleans_up(self):
        env = {}
        with t.session_report.monitor(env, self.root, True) as observed:
            signal = self.root/f"host-pressure-{os.getpid()}"
            self.assertIn(signal.read_text(), ("1", "2", "4"))
            self.assertTrue(observed)
            self.assertIn("LARP_MACOS_PRESSURE_FILE", env)
        self.assertFalse(signal.exists())
        self.assertFalse(env)

    def test_summary_uses_real_frames_and_slowest_intervals_across_samples(self):
        session = t.session_report.summary([
            "shader replacements: folder read usable=109 refused=0",
            "macOS frame rates seconds=1 real=50 generated=0",
            "macOS real frame samples interval_us=[20000, 16000, 125000]",
            "macOS texture reuse kept_hits=3 shown_hits=1 misses=1 kept_bytes=1073741824 available_mb=4096",
            "macOS frame rates seconds=2 real=70 generated=0",
            "macOS real frame samples interval_us=[25000, 16000]",
            "macOS frame rates seconds=",
        ])
        self.assertEqual((session["fps"], session["low"], session["timely"]), (40, 8, 60))
        self.assertEqual((session["cache"], session["peak"], session["hitches"]), (80, 1, 1))
        self.assertEqual(session["shaders"], [109])
        self.assertIsNone(t.session_report.summary(["shader replacements: folder read usable=0"]))

    def test_busy_summary_uses_actual_generated_counts_and_excludes_menus(self):
        lines = [
            "macOS real frame samples interval_us=[16667]",
            "macOS frame rates seconds=1 real=60 generated=0 draws_per_frame=120 over_100ms=0",
            "macOS frame rates seconds=2 real=50 generated=48 draws_per_frame=8000 over_100ms=2",
            "macOS frame rates seconds=1 real=31 generated=29 draws_per_frame=3100 over_100ms=0",
        ]
        report = t.session_report.summary(lines)
        self.assertEqual((report["fps"],report["presented"],report["hitches"]), (27,158/3,2))
        self.assertIsNone(report["low"])
        self.assertIsNone(report["within30"])
        self.assertEqual(report["timeline"], [40,1000/31])

    def test_shader_inventory_rejects_empty_and_mismatched_layouts(self):
        pack = self.root/"pack"
        (pack/"wide").mkdir(parents=True)
        with self.assertRaises(ValueError):
            t.session_report.shader_count(pack)
        (pack/"a.dxil").write_bytes(b"portable")
        (pack/"wide/b.dxil").write_bytes(b"wide")
        with self.assertRaises(ValueError):
            t.session_report.shader_count(pack)
        (pack/"wide/b.dxil").rename(pack/"wide/a.dxil")
        self.assertEqual(t.session_report.shader_count(pack), 1)
        for layout in (pack, pack/"wide"):
            (layout/"6697dff15287e544.compute.dxil").write_bytes(b"retired")
            (layout/"6697dff15287e544.pixel.dxil").write_bytes(b"active")
        self.assertEqual(t.session_report.shader_count(pack), 2)

    def test_fullscreen_matches_wine_monitor_below_notch(self):
        for display in ((1728, 1117), (1512, 982), (1920, 1200)):
            for output, mode, expected, height in (("1080p", "960p", "1920x1200", 960),
                                                   ("1080p", "quality", "1920x1200", 720),
                                                   ("1440p", "960p", "2560x1600", 960)):
                size, scale = t.fullscreen_output(t.OUTPUT_SIZES[output], t.RENDER_SCALES[output][mode], display)
                self.assertEqual(size, expected)
                self.assertAlmostEqual(int(size.split("x")[1]) * float(scale), height, places=3)
            self.assertEqual(t.fullscreen_output("1920x1080", "1.0", display), ("1920x1200", "1.0"))
        for display in ((0, 0), (3840, 2160), (3440, 1440)):
            self.assertEqual(t.fullscreen_output("2560x1440", "0.75", display), ("2560x1440", "0.75"))

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.wine = self.root/"Wine with spaces/bin/wine"
        self.lib = self.root/"Apple GPTK/redist/lib"
        self.data = self.root/"normal/data"
        self.data.mkdir(parents=True)
        (self.data/"slot").write_bytes(b"original")
        self.config = self.root/"launcher.json"
        self.config.write_text("{}")
        for target in [patch.object(t.setup, "CONFIG", self.config), patch.object(t, "HOME", self.root),
                       patch.object(t.setup, "HOME", self.root), patch.object(t.platform, "mac_ver", return_value=("27.2.1",))]:
            target.start()
            self.addCleanup(target.stop)

    def test_learn_only_drawn_slow_single_target_geometry(self):
        log = self.root/"play-1.log"
        hints = self.root/"macos-hitch-pipelines.txt"
        hints.write_text("a"*32)
        (self.root/"drawn-pipelines.txt").write_text("\n".join(x*32 for x in "abcd"))
        def stall(key, ms, targets):
            return (f'pipeline: stall on draw/dispatch \033[3mms\033[0m={ms} '
                    f'kind="graphics_depth" rts={targets} key={key*32}\n')
        log.write_text(stall("a", 520, 1) + stall("b", 100, 1)*2 + stall("c", 99, 1)*3
                       + stall("d", 340, 6) + stall("e", 333, 1))
        self.assertEqual(t.learn_stalls(log, self.root), 1)
        self.assertEqual(t.learn_stalls(log, self.root), 0)
        self.assertEqual(hints.read_text().splitlines(), ["a"*32, "b"*32])

    def test_separate_seed_and_reject_stale_or_repeated_runs(self):
        pair = self.root/"pair"
        a = t.pair_home(pair, "rosetta", {"binary":"same"}, self.data)
        a.mkdir()
        # A failed probe can be retried in the same private prefix.
        self.assertEqual(t.pair_home(pair, "rosetta", {"binary":"same"}, self.data), a)
        (a/"data").mkdir()
        (self.data/"slot").write_bytes(b"changed")
        b = t.pair_home(pair, "crossarch", {"binary":"same"}, self.data)
        self.assertNotEqual(a, b)
        self.assertEqual((pair/"seed/slot").read_bytes(), b"original")
        with self.assertRaisesRegex(ValueError, "Already recorded"):
            t.pair_home(pair, "rosetta", {"binary":"same"}, self.data)
        with self.assertRaisesRegex(ValueError, "changed"):
            t.pair_home(pair, "crossarch", {"binary":"new"}, self.data)

    def test_prefix_and_paths_cannot_inherit_session(self):
        with patch.dict(os.environ, WINE_THREAD_QOS="2", WINEPREFIX="regular", LARP_DATA_DIR="regular", LARP_CACHE_DIR="regular",
                        LARP_RESOLUTION="640x360", LARP_HEAP_SCATTER="1", ROSETTA_ADVERTISE_AVX="1"):
            env = t.settings(self.root, "crossarch", self.wine, self.lib)
        self.assertEqual(env["WINEPREFIX"], str(self.root/"prefix"))
        for key in ("WINE_THREAD_QOS", "LARP_DATA_DIR", "LARP_CACHE_DIR", "ROSETTA_ADVERTISE_AVX", "LARP_HEAP_SCATTER"):
            self.assertNotIn(key, env)
        self.assertEqual(env["LARP_RESOLUTION"], "1280x720")
        self.assertEqual(env["LARP_PERF_OVERLAY"], "1")
        self.assertEqual(env["VODKA_VIEW_TREE"], "0")
        self.assertEqual(env["WINE_4K_PAGES"], "1")
        self.assertEqual(env["D3DMETAL_RUNTIME_DIR"], str(self.lib))
        self.assertNotIn("WINE_4K_PAGES", t.settings(self.root, "rosetta", self.wine, self.lib))

    def test_wrong_loader_or_old_gptk(self):
        loader = self.wine.with_name("wineloader")
        loader.parent.mkdir(parents=True)
        loader.touch()
        with patch.object(t.subprocess, "run", return_value=subprocess.CompletedProcess([], 0, "x86_64")):
            with self.assertRaisesRegex(ValueError, "arm64"):
                t.validate("crossarch", self.wine, self.lib)
            with patch.object(t.setup, "metal_version", return_value="4.0b3"):
                with self.assertRaisesRegex(ValueError, "beta 4"):
                    t.validate("rosetta", self.wine, self.lib)

    def test_crossarch_components(self):
        with patch.object(t, "check_slice") as check, patch.object(t.setup, "metal_version", return_value="4.0b4"):
            with self.assertRaisesRegex(ValueError, "client"):
                t.validate("crossarch", self.wine, self.lib)
            dll = self.lib/"wine/aarch64-windows"/t.DLL
            dll.parent.mkdir(parents=True)
            dll.touch()
            self.assertEqual(t.validate("crossarch", self.wine, self.lib), "4.0b4")
            check.assert_any_call(self.lib/"wine/aarch64-unix/libcrossarchitecture.so", "arm64")
            check.assert_any_call(self.lib/"external/CrossArchitecture.framework/CrossArchitecture", "arm64|arm64e")

    def test_arm_bundle_and_signed_framework_slice(self):
        app = self.root/"Wine App.app/Contents"
        wine = app/"MacOS/wine"
        wine.parent.mkdir(parents=True)
        wine.touch(mode=0o755)
        lib = app/"share/metalsharp/runtime/d3dmetal-gptk4-beta4"
        resources = lib/"external/D3DMetal.framework/Versions/A/Resources"
        resources.mkdir(parents=True)
        (resources/"Info.plist").write_bytes(plistlib.dumps({"CFBundleShortVersionString": "4.0b4"}))
        (resources/"libdxcompiler.dylib").touch()
        (resources.parent/"D3DMetal").touch()
        for name in ["external/libd3dshared.dylib", "external/CrossArchitecture.framework/CrossArchitecture",
                     "wine/aarch64-windows/d3d12.dll", "wine/aarch64-windows/dxgi.dll",
                     "wine/aarch64-windows/libcrossarchitecture.dll", "wine/aarch64-unix/libcrossarchitecture.so",
                     "wine/aarch64-unix/d3d12.so", "wine/aarch64-unix/dxgi.so"]:
            (lib/name).parent.mkdir(exist_ok=True, parents=True)
            (lib/name).touch()
        def lipo(cmd, **kwargs):
            self.assertEqual(cmd[:2], ["/usr/bin/lipo", "-archs"])
            arch = "arm64e" if cmd[-1].name == "CrossArchitecture" else "arm64"
            return subprocess.CompletedProcess(cmd, 0, arch)
        with patch.object(t.subprocess, "run", side_effect=lipo), patch("builtins.print"):
            t.main(["crossarch", "--wine", str(app.parent)])
        self.assertIsNone(t.setup.metal_version(lib))

    def test_arm64ec_requires_explicit_crossarch_launch(self):
        for args in [["rosetta", "--play"], ["crossarch", "--probe"]]:
            with self.assertRaises(SystemExit), patch("sys.stderr"):
                t.main([*args, "--arm64ec"])
        with patch.object(t, "KERNELS", self.root/"missing.dll"), self.assertRaisesRegex(ValueError, "build.sh"):
            t.main(["crossarch", "--arm64ec", "--run", "test"])

    def test_launch_uses_verified_prefix_and_snapshot(self):
        binary = self.root/"vodka.exe"
        binary.write_bytes(b"VODKA_COMPARE_TRANSLATOR")
        game = self.root/"game"
        self.config.write_text(json.dumps({"game": str(game), "wine": "wine", "gptk": "lib"}))
        (self.root/"data").mkdir()
        (self.root/"data/save").write_bytes(b"save")
        with patch.object(t, "BINARY", binary), patch("builtins.print"), \
                patch.object(t.setup, "wine_path", return_value=self.wine), \
                patch.object(t.setup, "resolve_game", return_value=game), \
                patch.object(t.setup, "gptk_path", return_value=self.lib), \
                patch.object(t.setup, "digest", return_value="digest"), \
                patch.object(t.setup, "compiler", return_value=self.root/"fxc"), \
                patch.object(t, "validate", return_value="4.0b4"), \
                patch.object(t, "probe", return_value="passed") as probe, \
                patch.object(t.subprocess, "run") as run:
            t.main(["rosetta", "--thread-qos", "--run", "test"])
            self.assertEqual(run.call_args.kwargs["env"]["WINE_THREAD_QOS"], "1")
            with self.assertRaisesRegex(ValueError, "settings changed"):
                t.main(["crossarch", "--wine", "arm", "--run", "test"])
            with self.assertRaisesRegex(ValueError, "settings changed"):
                t.main(["crossarch", "--wine", "arm", "--thread-qos", "--output", "1080p", "--run", "test"])
            home = self.root/"translator-comparison/test/rosetta"
            self.assertEqual((home/"data/save").read_bytes(), b"save")
            env = run.call_args.kwargs["env"]
            self.assertEqual(Path(env["VODKA_COMPARE_BIN"]), home/"bin")
            self.assertEqual((home/"bin/vodka.exe").read_bytes(), binary.read_bytes())
            self.assertTrue((home/"bin/nvngx_dlss.dll").is_file())
            self.assertFalse((binary.parent/"nvngx_dlss.dll").exists())
            self.assertEqual(env["WINEPREFIX"], str(home/"prefix"))
            self.assertEqual(env["WINEPREFIX"], probe.call_args.args[0]["WINEPREFIX"])
            self.assertIn("series-s", run.call_args.args[0])
            self.assertIn("passed", (home/"probe.txt").read_text())
            self.assertEqual(json.loads(self.config.read_text())["wine"], "wine")
            self.assertNotIn("LARP_DATA_DIR", env)
            self.assertEqual(env["LARP_MACOS_MUTE"], "1")
            self.assertNotIn("LARP_MACOS_WARM_REQUEST", env)
            self.assertNotIn("LARP_MACOS_OVERLAP_PREWARM", env)
            self.assertEqual(env["VODKA_SWITCH_PAD"], "0")

            motion = ["crossarch", "--wine", "arm", "--run", "route", "--real-frames", "--streaming", "--motion"]
            with self.assertRaisesRegex(ValueError, "hidden motion"):
                t.main(motion + ["control"])
            binary.write_bytes(b"VODKA_COMPARE_TRANSLATOR LARP_MACOS_MOTION")
            t.main(motion + ["control"])
            first = run.call_args.kwargs["env"]
            self.assertEqual(first["LARP_MACOS_MOTION"], "control")
            (Path(first["LARP_MACOS_HOME"])/"data/save").write_bytes(b"autosaved")
            t.main(motion + ["candidate"])
            second = run.call_args.kwargs["env"]
            self.assertEqual(second["LARP_MACOS_MOTION"], "candidate")
            self.assertEqual(first["LARP_CACHE_DIR"], second["LARP_CACHE_DIR"])
            self.assertEqual((Path(second["LARP_MACOS_HOME"])/"data/save").read_bytes(), b"save")
            self.assertEqual((self.root/"data/save").read_bytes(), b"save")
            binary.write_bytes(b"VODKA_COMPARE_TRANSLATOR LARP_MACOS_MOTION LARP_FULL_REFLECTIONS")
            with patch.object(t, "reflection_trial", return_value=binary):
                t.main(["crossarch", "--wine", "arm", "--run", "route4k", "--motion", "candidate",
                        "--console", "series-x", "--reflection-trial", "--full-reflections", "--real-frames",
                        "--streaming", "--output", "4k", "--render-mode", "native", "--gpu-times", "--prewarm"])
            bench = run.call_args.kwargs["env"]
            self.assertNotEqual(bench["LARP_CACHE_DIR"], second["LARP_CACHE_DIR"])
            self.assertEqual(bench["LARP_CARD_TIMES"], "1")
            self.assertEqual(bench["VODKA_RETINA"], "Y")
            self.assertEqual(bench["LARP_LAZY_PIPELINES"], "0")
            self.assertNotIn("LARP_DATA_DIR", bench)
            self.assertEqual((Path(bench["LARP_MACOS_HOME"])/"data/save").read_bytes(), b"save")
            mid = ["crossarch", "--wine", "arm", "--motion", "candidate", "--reflection-trial",
                   "--full-reflections", "--streaming", "--output", "1620p", "--render-mode", "native"]
            with self.assertRaises(SystemExit):
                t.main(mid + ["--run", "series-s"])
            mid += ["--console", "series-x", "--run", "midpoint"]
            with self.assertRaisesRegex(ValueError, "intermediate output"):
                t.main(mid)
            binary.write_bytes(binary.read_bytes() + b" LARP_MACOS_EXPECT_SHADERS 2880x1620")
            with patch.object(t.session_report, "shader_count", return_value=95):
                t.main(mid)
            fg = run.call_args.kwargs["env"]
            self.assertEqual(fg["D3DM_MTL4"], "1")
            self.assertEqual(fg["LARP_RESOLUTION"], "2880x1620")
            self.assertEqual(fg["LARP_UPSCALER_SCALE"], "1.0")
            self.assertEqual(fg["LARP_FRAME_GENERATION"], "2x")
            self.assertEqual(fg["VODKA_RETINA"], "Y")
            binary.write_bytes(b"VODKA_COMPARE_TRANSLATOR")

            dll = self.root/"vodka_arm64ec.dll"
            dll.write_bytes(b"native")
            with patch.object(t, "KERNELS", dll):
                args = ["crossarch", "--wine", "arm", "--thread-qos", "--run", "test"]
                with self.assertRaisesRegex(ValueError, "Rebuild the macdev"):
                    t.main([*args, "--arm64ec"])
                binary.write_bytes(b"VODKA_COMPARE_TRANSLATOR VODKA_ARM64EC")
                with patch.dict(os.environ, VODKA_ARM64EC="1"):
                    t.main(args)
                self.assertNotIn("VODKA_ARM64EC", run.call_args.kwargs["env"])
                t.main([*args, "--arm64ec"])
                candidate = home.parent/"crossarch-ec"
                self.assertEqual(run.call_args.kwargs["env"]["VODKA_ARM64EC"], "1")
                self.assertEqual((candidate/"bin"/dll.name).read_bytes(), b"native")
                self.assertEqual((candidate/"arm64ec.sha256").read_text().strip(), "digest")
                self.assertEqual((candidate/"data/save").read_bytes(), b"save")
                self.assertFalse((home.parent/"crossarch/bin"/dll.name).exists())
            for output, size, scale in [("4k", "3840x2160", "0.33333334"),
                                        ("1080p", "1920x1080", "0.66666667"),
                                        ("720p", "1280x720", "1.0")]:
                sync = ["--vsync"] if output == "4k" else []
                t.main(["crossarch", "--wine", "arm", "--thread-qos", "--output", output, "--play", *sync])
                env = run.call_args.kwargs["env"]
                self.assertEqual(env["D3DM_MTL4"], "1")
                self.assertEqual(env["LARP_RESOLUTION"], size)
                self.assertEqual(env["LARP_UPSCALER_SCALE"], scale)
                self.assertEqual([round(int(n) * float(scale)) for n in size.split("x")], [1280, 720])
                self.assertEqual(env["LARP_PERF_OVERLAY"], "1")
                self.assertEqual(env["LARP_FRAME_GENERATION"], "2x")
                for key in ("LARP_VSYNC", "LARP_NO_TEARING"):
                    self.assertEqual(env.get(key), "1" if sync else None)
                play = self.root/"translator-comparison/.play/crossarch"
                self.assertEqual(env["WINEPREFIX"], str(play/"prefix"))
                self.assertEqual(env["LARP_MACOS_QUICK_START"], "1")
                self.assertEqual(run.call_args.args[0][-2:], ["--", "-skipToIIS"])
                self.assertEqual(env["LARP_MACOS_OVERLAP_PREWARM"], "extended")
                log = Path(run.call_args.kwargs["stdout"].name)
                self.assertEqual(env["LARP_MACOS_WARM_REQUEST"], "Z:" + str(log.with_suffix(".warm")).replace("/", "\\"))
                self.assertEqual(env["LARP_DATA_DIR"], "Z:" + str(self.root/"data").replace("/", "\\"))
                self.assertNotIn("LARP_MACOS_MUTE", env)
                self.assertNotIn("VODKA_SWITCH_PAD", env)
                self.assertEqual(env["WINE_THREAD_QOS"], "1")
                self.assertNotIn("LARP_MACOS_FRAME_PRIORITY", env)
                self.assertEqual((self.root/"data/save").read_bytes(), b"save")
            self.assertNotIn("LARP_MACOS_DRAW_HISTORY", env)
            history = self.root/"past session"/"pipelines"
            history.mkdir(parents=True)
            (history/"drawn-pipelines.txt").write_text("a"*32)
            args = ["crossarch", "--wine", "arm", "--play", "--draw-history", str(history)]
            with self.assertRaisesRegex(ValueError, "Rebuild"):
                t.main(args)
            binary.write_bytes(b"VODKA_COMPARE_TRANSLATOR LARP_MACOS_DRAW_HISTORY")
            probed = {}
            probe.side_effect = lambda env: probed.update(env) or "passed"
            t.main(args)
            env = run.call_args.kwargs["env"]
            self.assertEqual(env["LARP_MACOS_DRAW_HISTORY"], "Z:" + str(history.resolve()).replace("/", "\\"))
            self.assertNotIn("LARP_MACOS_DRAW_HISTORY", probed)
            self.assertEqual(len(list(play.glob("play-*.log"))), 4)
            self.assertFalse((play/"data").exists())

            t.main([*args, "--output", "1080p", "--render-mode", "ultra-quality", "--real-frames",
                    "--thread-qos", "--frame-priority"])
            ultra = run.call_args.kwargs["env"]
            self.assertEqual(ultra["LARP_MACOS_FRAME_PRIORITY"], "1")
            self.assertEqual(ultra["WINE_THREAD_QOS"], "1")
            self.assertNotIn("LARP_MACOS_FAST_WAIT", ultra)
            self.assertEqual(ultra["LARP_UPSCALER_SCALE"], "0.77")
            self.assertEqual(ultra["LARP_FRAME_GENERATION"], "off")
            self.assertEqual(ultra["LARP_MACOS_DRAW_HISTORY"], env["LARP_MACOS_DRAW_HISTORY"])
            t.main([*args, "--output", "1080p", "--render-mode", "900p", "--real-frames", "--learn-stalls"])
            smooth = run.call_args.kwargs["env"]
            self.assertEqual(smooth["LARP_UPSCALER_SCALE"], "0.83333333")
            self.assertEqual(smooth["LARP_MACOS_CACHED_DRAWS"], "1")
            self.assertEqual(smooth["LARP_MACOS_OVERLAP_PREWARM"], "extended")
            self.assertNotIn("LARP_MACOS_PREWARM", smooth)
            t.main([*args, "--output", "1080p", "--render-mode", "native", "--real-frames", "--learn-stalls"])
            native = run.call_args.kwargs["env"]
            self.assertEqual(native["LARP_MACOS_PREWARM"], "traversal")
            self.assertEqual(native["LARP_UPSCALER_SCALE"], "1.0")
            self.assertEqual(native["LARP_FRAME_GENERATION"], "off")
            self.assertEqual(native["LARP_DATA_DIR"], smooth["LARP_DATA_DIR"])
            for output, size in [("1080p", "1920x1080"), ("1440p", "2560x1440")]:
                matched = [*args, "--output", output, "--render-mode", "960p", "--learn-stalls"]
                t.main([*matched, "--real-frames"])
                trial = run.call_args.kwargs["env"]
                self.assertEqual(trial["LARP_RESOLUTION"], size)
                scale = float(trial["LARP_UPSCALER_SCALE"])
                self.assertEqual([round(int(n)*scale/16)*16 for n in size.split("x")], [1712, 960])
                self.assertEqual(trial["LARP_DATA_DIR"], native["LARP_DATA_DIR"])
                self.assertEqual(trial["LARP_FRAME_GENERATION"], "off")
                self.assertEqual(trial["LARP_MACOS_PREWARM"], "traversal")
            t.main(matched)
            fg = run.call_args.kwargs["env"]
            self.assertEqual(fg["LARP_FRAME_GENERATION"], "2x")
            self.assertEqual(fg["LARP_MVFG_FALLBACK"], "0")
            self.assertEqual(fg["LARP_UPSCALER_SCALE"], trial["LARP_UPSCALER_SCALE"])
            self.assertEqual(fg["LARP_FRAME_RATE"], "30")
            self.assertEqual(fg["VODKA_FULLSCREEN_CAPTURE"], "N")
            self.assertNotIn("LARP_KEPT_MIPS_MB", fg)
            for gb in (2, 4, 8, 12, 16, 24, 32):
                with patch.object(t.setup, "main_display_size", return_value=(1728, 1117)):
                    t.main([*args, "--fullscreen", "--output", "1080p", "--render-mode", "960p",
                            "--real-frames", "--fps", "40", "--line-aa", "--pipeline-cache",
                            "--texture-cache-gb", str(gb), "--prewarm",
                            *(["--fine-textures"] if gb == 16 else [])])
                hd = run.call_args.kwargs["env"]
                self.assertEqual(hd["LARP_KEPT_MIPS_MB"], str(gb * 1024))
                self.assertEqual(hd["LARP_RESOLUTION"], "1920x1200")
                self.assertAlmostEqual(float(hd["LARP_UPSCALER_SCALE"]), 0.8)
                self.assertEqual(hd["LARP_FRAME_GENERATION"], "off")
                if gb == 16:
                    self.assertEqual(hd["LARP_MIP_BIAS"], "-0.25")
                else:
                    self.assertNotIn("LARP_MIP_BIAS", hd)
            with patch("sys.stderr"), self.assertRaises(SystemExit):
                t.main([*args, "--soft-textures", "--fine-textures"])
            with patch("sys.stderr"), self.assertRaises(SystemExit):
                t.main([*args, "--texture-cache-gb", "64"])
            for display, output, mode, expected in [
                ((1728, 1117), "1920x1200", "1008p", [1616, 1008]),
                ((1728, 1117), "1920x1200", "1080p", [1728, 1088]),
                ((1728, 1117), "1920x1200", "native", [1920, 1200]),
                ((1920, 1080), "1920x1080", "1080p", [1920, 1080]),
            ]:
                with patch.object(t.setup, "main_display_size", return_value=display):
                    t.main([*args, "--fullscreen", "--output", "1080p", "--render-mode", mode,
                            "--real-frames", "--fps", "40", "--line-aa", "--fine-textures",
                            "--texture-cache-gb", "24", "--learn-stalls"])
                env = run.call_args.kwargs["env"]
                self.assertEqual(probe.call_args.args[0]["VODKA_FULLSCREEN_CAPTURE"], "N")
                self.assertEqual(env["LARP_DISPLAY_MODE"], "borderless")
                self.assertEqual(env["LARP_RESOLUTION"], output)
                if mode == "native":
                    self.assertEqual(env["LARP_KEPT_MIPS_MB"], "24576")
                    self.assertEqual(env["LARP_FRAME_GENERATION"], "off")
                    self.assertEqual(env["LARP_LINE_AA"], "1")
                    self.assertEqual(env["LARP_MIP_BIAS"], "-0.25")
                    self.assertEqual(env["LARP_RT"], "hardware")
                    self.assertEqual(env["LARP_FRAME_RATE"], "40")
                scale, = struct.unpack("f", struct.pack("f", float(env["LARP_UPSCALER_SCALE"])))
                grid = 1 if scale == 1 else 16
                self.assertEqual([int(int(n)*scale/grid + 0.5)*grid for n in output.split("x")], expected)
                self.assertEqual(env["LARP_MACOS_PREWARM"], "traversal")
                self.assertNotIn("LARP_MACOS_EXACT_1080P", env)
            t.main([*args, "--output", "4k", "--render-mode", "1080p", "--real-frames",
                    "--fps", "60", "--line-aa", "--fine-textures", "--learn-stalls"])
            uhd = run.call_args.kwargs["env"]
            self.assertEqual(probe.call_args.args[0]["VODKA_RETINA"], "Y")
            self.assertEqual(uhd["LARP_RESOLUTION"], "3840x2160")
            self.assertEqual(uhd["LARP_UPSCALER_SCALE"], "0.5")
            self.assertEqual(uhd["LARP_FRAME_GENERATION"], "off")
            self.assertEqual(uhd["LARP_FRAME_RATE"], "60")
            for mode, fps, size in [("960p", "40", [1712,960]), ("quality", "40", [1280,720]),
                                    ("960p", "60", [1712,960])]:
                t.main([*args, "--output", "1080p", "--render-mode", mode, "--real-frames",
                        "--fps", fps, "--line-aa", "--soft-textures", "--learn-stalls"])
                perf = run.call_args.kwargs["env"]
                self.assertEqual(probe.call_args.args[0]["VODKA_RETINA"], "N")
                self.assertEqual(perf["LARP_FRAME_RATE"], fps)
                self.assertEqual(perf["LARP_FRAME_GENERATION"], "off")
                self.assertEqual(perf["LARP_RT"], "hardware")
                self.assertEqual(perf["LARP_RESOLUTION"], "1920x1080")
                self.assertEqual([round(n*float(perf["LARP_UPSCALER_SCALE"])/16)*16 for n in (1920,1080)], size)
            for flags, generation in [([], "2x"), (["--real-frames"], "off")]:
                t.main([*args, "--output", "1440p", "--render-mode", "1080p", "--no-effects", "--learn-stalls", *flags])
                clean = run.call_args.kwargs["env"]
                self.assertEqual(clean["LARP_FRAME_GENERATION"], generation)
                self.assertEqual(clean["LARP_RESOLUTION"], "2560x1440")
                self.assertEqual(clean["LARP_UPSCALER_SCALE"], "0.75")
                self.assertEqual(clean["LARP_MACOS_EXACT_1080P"], "1")
                self.assertEqual(clean["LARP_SHARPENING"], "0")
                for key in ("DEPTH_OF_FIELD", "VIGNETTE", "AIM_VIGNETTE", "DARK_EDGES", "HEAT_HAZE"):
                    self.assertEqual(clean["LARP_" + key], "off")
                    self.assertNotIn("LARP_" + key, native)
            self.assertNotIn("LARP_CARD_TIMES", clean)
            t.main([*args, "--output", "1440p", "--render-mode", "1080p", "--no-effects",
                    "--learn-stalls", "--real-frames", "--gpu-times"])
            profile = run.call_args.kwargs["env"]
            self.assertEqual(profile["LARP_CARD_TIMES"], "1")
            self.assertNotIn("LARP_CARD_TIMES", probed)
            self.assertEqual(len(list(play.glob("gpu-times-*.log"))), 1)
            for key in ("LARP_RESOLUTION", "LARP_UPSCALER_SCALE", "LARP_FRAME_GENERATION", "LARP_RT"):
                self.assertEqual(profile[key], clean[key])
            with patch("sys.stderr"), self.assertRaises(SystemExit):
                t.main([*args, "--output", "1440p", "--render-mode", "native"])
            qhd = [*args, "--output", "1440p", "--render-mode", "native", "--real-frames",
                   "--fps", "60", "--fullscreen", "--prewarm"]
            with patch.object(t.setup, "main_display_size", return_value=(1728, 1117)):
                t.main(qhd)
            env = run.call_args.kwargs["env"]
            self.assertEqual(env["LARP_RESOLUTION"], "2560x1440")
            self.assertEqual(env["LARP_UPSCALER_SCALE"], "1.0")
            self.assertEqual(env["LARP_UPSCALER"], "dlss")
            self.assertEqual(env["LARP_FRAME_GENERATION"], "off")
            self.assertEqual(env["VODKA_RETINA"], "Y")
            trial = self.root/"trial"/"vodka.exe"
            trial.parent.mkdir()
            (trial.parent/"shader-replace").mkdir()
            trial.write_bytes(binary.read_bytes() + b" LARP_FULL_REFLECTIONS")
            with patch.object(t, "reflection_trial", return_value=trial):
                t.main([*qhd, "--reflection-trial", "--full-reflections", "--draw-distance", "125"])
            grid = run.call_args.kwargs["env"]
            self.assertNotIn("LARP_DRAW_SCALE", env)
            self.assertEqual(grid["LARP_DRAW_SCALE"], "125%")
            self.assertNotIn("LARP_CROWD_DENSITY", grid)
            self.assertNotIn("LARP_TRAFFIC_DENSITY", grid)
            self.assertEqual(grid["LARP_FULL_REFLECTIONS"], "1")
            self.assertEqual(grid["LARP_DATA_DIR"], env["LARP_DATA_DIR"])
            self.assertNotEqual(grid["WINEPREFIX"], env["WINEPREFIX"])
            self.assertTrue(grid["LARP_SHADER_REPLACE"].endswith(r"trial\shader-replace"))
            self.assertEqual((Path(grid["VODKA_COMPARE_BIN"])/"vodka.exe").read_bytes(), trial.read_bytes())
            with patch.object(t, "reflection_trial", return_value=trial):
                t.main([*qhd, "--reflection-trial", "--full-reflections", "--draw-distance", "125",
                        "--console", "series-x"])
            x = run.call_args.kwargs["env"]
            self.assertEqual(run.call_args.args[0][3:5], ["--console", "series-x"])
            self.assertNotEqual(x["WINEPREFIX"], grid["WINEPREFIX"])
            self.assertNotEqual(x["VODKA_COMPARE_BIN"], grid["VODKA_COMPARE_BIN"])
            copy = self.root/"visual-copy"
            copy.mkdir()
            (copy/"visuals-3773650d").touch()
            with patch.object(t, "reflection_trial", return_value=trial), \
                    patch.object(t.save_sync, "roam_data", return_value=copy/"data"), \
                    patch.object(t, "checked_renderer", return_value=trial) as visual:
                t.main([*qhd, "--reflection-trial", "--full-reflections", "--draw-distance", "125",
                        "--console", "series-x", "--free-roam", "a"*32, "--prewarm"])
                visual.assert_called_once()
                for call in run.call_args_list[-2:]:
                    env = call.kwargs["env"]
                    self.assertEqual(env["LARP_WEATHER_FIX"], "1")
                    self.assertEqual(Path(env["VODKA_COMPARE_BIN"]), copy/"bin")
                    self.assertNotEqual(env["LARP_DATA_DIR"], x["LARP_DATA_DIR"])
                    self.assertEqual(env["LARP_RESOLUTION"], x["LARP_RESOLUTION"])
                self.assertNotIn("LARP_WEATHER_FIX", x)
            with patch.object(t, "PORTABLE", trial.parent), patch.object(t, "BINARY", trial), \
                    patch.object(t.save_sync, "roam_data", return_value=copy/"data"), \
                    patch.object(t, "checked_renderer", return_value=trial) as portable:
                for mode, distance, flags in [("900p", "70", ["--real-frames"]), ("quality", "60", [])]:
                    t.main([*args, "--output", "1080p", "--render-mode", mode, "--draw-distance", distance,
                            "--free-roam", "b"*32, "--prewarm", *flags])
                    for call in run.call_args_list[-2:]:
                        env = call.kwargs["env"]
                        self.assertEqual(env["LARP_WEATHER_FIX"], "1")
                        self.assertEqual(Path(env["VODKA_COMPARE_BIN"]), copy/"bin")
                        self.assertEqual(env["LARP_FRAME_GENERATION"], "off" if flags else "2x")
                        self.assertEqual(env["LARP_DRAW_SCALE"], distance+"%")
                        self.assertNotIn("LARP_FULL_REFLECTIONS", env)
                self.assertEqual(portable.call_count, 2)
            for key in ("LARP_RESOLUTION", "LARP_UPSCALER_SCALE", "LARP_FRAME_GENERATION",
                        "LARP_FULL_REFLECTIONS", "LARP_DRAW_SCALE", "LARP_SHADER_REPLACE", "LARP_DATA_DIR"):
                self.assertEqual(x[key], grid[key])
            uhd = [*args, "--output", "4k", "--render-mode", "native", "--fps", "60",
                   "--reflection-trial", "--full-reflections", "--draw-distance", "125", "--prewarm"]
            with patch("sys.stderr"), self.assertRaises(SystemExit):
                t.main(uhd)
            with patch.object(t, "reflection_trial", return_value=trial):
                t.main([*uhd, "--console", "series-x"])
            x4k = run.call_args.kwargs["env"]
            self.assertEqual(x4k["LARP_RESOLUTION"], "3840x2160")
            self.assertEqual(x4k["LARP_UPSCALER_SCALE"], "1.0")
            self.assertEqual(x4k["LARP_FRAME_GENERATION"], "2x")
            self.assertEqual(x4k["LARP_FRAME_GENERATOR"], "dlss")
            self.assertEqual(x4k["VODKA_RETINA"], "Y")
            self.assertEqual(x4k["WINEPREFIX"], x["WINEPREFIX"])
            self.assertNotIn("LARP_MACOS_CACHED_DRAWS", ultra)
            with patch("sys.stderr"), self.assertRaises(SystemExit):
                t.main([*args, "--render-mode", "ultra-quality"])

            run.reset_mock()
            t.main(["crossarch", "--wine", "arm", "--prepare-only", "--real-frames"])
            run.assert_called_once()
            self.assertEqual(run.call_args.args[0][2], "prewarm")
            self.assertEqual(run.call_args.kwargs["env"]["WINEPREFIX"], ultra["WINEPREFIX"])
            self.assertNotIn("LARP_DATA_DIR", run.call_args.kwargs["env"])
            self.assertTrue(run.call_args.kwargs["check"])
            run.reset_mock()
            args = ["crossarch", "--wine", "arm", "--output", "1080p", "--vsync", "--play", "--prewarm"]
            t.main(args)
            self.assertEqual(run.call_count, 2)
            warm, launch = run.call_args_list
            self.assertEqual(warm.args[0], ["sh", "tools/macos/vodka.sh", "prewarm", str(game.parent)])
            self.assertTrue(warm.kwargs["check"])
            self.assertEqual(launch.args[0][2:], ["run", "--console", "series-s", str(game),
                                                  "--execute", "--", "-skipToIIS"])
            game_env = launch.kwargs["env"]
            self.assertEqual(game_env, dict(warm.kwargs["env"], LARP_LAZY_PIPELINES="0"))
            self.assertEqual(game_env["LARP_RESOLUTION"], "1920x1080")
            self.assertEqual(game_env["LARP_UPSCALER_SCALE"], "0.66666667")
            self.assertEqual(game_env["LARP_MACOS_QUICK_START"], "1")
            self.assertEqual(game_env["LARP_VSYNC"], "1")
            self.assertNotIn("LARP_MACOS_WARM_REQUEST", game_env)
            self.assertNotIn("LARP_MACOS_OVERLAP_PREWARM", game_env)
            metal = {"LARP_MACOS_NATIVE_F16": "1", "LARP_ANISOTROPY": "16",
                     "LARP_MACOS_STREAMING": "1", "LARP_MACOS_FAST_WAIT": "1"}
            self.assertTrue(metal.keys().isdisjoint(game_env))
            self.assertNotIn("LARP_FULL_REFLECTIONS", game_env)
            run.reset_mock()
            ultra_args = ["crossarch", "--wine", "arm", "--play", "--output", "1080p",
                          "--render-mode", "1080p", "--fullscreen", "--real-frames", "--fps", "40",
                          "--texture-cache-gb", "24", "--line-aa", "--fine-textures", "--anisotropy", "16",
                          "--native-half", "--streaming", "--fence-probe"]
            with self.assertRaisesRegex(ValueError, "full-detail reflections"):
                t.main([*ultra_args, "--full-reflections"])
            t.main([*ultra_args, "--learn-stalls"])
            self.assertEqual(run.call_args.kwargs["env"]["LARP_MACOS_HITCH_REPLAY"], "1")
            run.reset_mock()
            binary.write_bytes(binary.read_bytes() + b" LARP_FULL_REFLECTIONS macos-recent-depth-v1.txt")
            pack = binary.parent/"shader-replace"
            pack.mkdir()
            with patch.object(t.setup, "main_display_size", return_value=(1728, 1117)):
                t.main([*ultra_args, "--prewarm", "--parallel-render", "--pipeline-cache", "--full-reflections"])
            warm, launch = run.call_args_list
            for step in (warm, launch):
                env = step.kwargs["env"]
                self.assertEqual(env["D3DM_MTL4"], "1")
                self.assertLessEqual(metal.items(), env.items())
                self.assertEqual(env["LARP_FULL_REFLECTIONS"], "1")
                self.assertEqual(env["LARP_SHADER_REPLACE"], "Z:" + str(pack.resolve()).replace("/", "\\"))
                self.assertEqual(env["LARP_P78_SPLIT"], "1")
                self.assertEqual(env["LARP_SUBRENDER_WORKERS"], "5")
                self.assertEqual(env["LARP_THIN_BOOST"], "highest")
                self.assertEqual(env["LARP_DSTORAGE_YIELD_MS"], "1")
                self.assertEqual(env["LARP_HEAP_PASS_HELPERS"], "4")
                self.assertEqual(env["METALSHARP_PIPELINE_CACHE"], "1")
                self.assertEqual(env["LARP_RESOLUTION"], "1920x1200")
                self.assertEqual(env["LARP_FRAME_GENERATION"], "off")
                self.assertEqual(env["LARP_KEPT_MIPS_MB"], "24576")
                self.assertNotIn("LARP_BARRIER_PRUNE", env)
            t.main([*ultra_args, "--learn-stalls", "--pipeline-cache"])
            serial = run.call_args.kwargs["env"]
            self.assertEqual(serial["LARP_HEAP_PASS_HELPERS"], "0")
            self.assertEqual(serial["METALSHARP_PIPELINE_CACHE"], "1")
            self.assertTrue({"LARP_P78_SPLIT", "LARP_THIN_BOOST", "LARP_DSTORAGE_YIELD_MS"}.isdisjoint(serial))
            self.assertEqual(run.call_args.kwargs["env"]["LARP_MACOS_HITCH_REPLAY"], "depth")
            self.assertNotIn("LARP_MESH_DECLARED_PRUNE", serial)
            with self.assertRaisesRegex(ValueError, "mesh pruning support"):
                t.main([*ultra_args, "--prewarm", "--mesh-prune"])
            binary.write_bytes(binary.read_bytes() + b" LARP_MESH_DECLARED_PRUNE")
            run.reset_mock()
            t.main([*ultra_args, "--prewarm", "--mesh-prune", "--pipeline-cache"])
            warm, launch = run.call_args_list
            for step in (warm, launch):
                env = step.kwargs["env"]
                self.assertEqual(env["LARP_MESH_DECLARED_PRUNE"], "1")
                for key in ("LARP_HEAP_PASS_HELPERS", "LARP_RT", "LARP_FRAME_GENERATION", "METALSHARP_PIPELINE_CACHE"):
                    self.assertEqual(env[key], serial[key])
            request = t.HOME/"mesh-prune-next"
            request.touch()
            with patch.object(t.subprocess, "run", side_effect=subprocess.CalledProcessError(1, "prewarm")):
                with self.assertRaises(subprocess.CalledProcessError):
                    t.main([*ultra_args, "--prewarm"])
            self.assertTrue(request.exists())
            t.main([*ultra_args, "--prewarm"])
            self.assertFalse(request.exists())
            for step in run.call_args_list[-2:]:
                self.assertEqual(step.kwargs["env"]["LARP_MESH_DECLARED_PRUNE"], "1")
            t.main(ultra_args)
            self.assertNotIn("LARP_MESH_DECLARED_PRUNE", run.call_args.kwargs["env"])
            timing = t.HOME/"gpu-times-next"
            timing.touch()
            with patch("sys.stderr"), self.assertRaises(SystemExit):
                t.main([*ultra_args, "--mesh-prune"])
            self.assertTrue(timing.exists())
            t.main([*ultra_args, "--prewarm", "--no-play-log"])
            warm, launch = run.call_args_list[-2:]
            self.assertNotIn("LARP_CARD_TIMES", warm.kwargs["env"])
            self.assertEqual(launch.kwargs["env"]["LARP_CARD_TIMES"], "1")
            self.assertNotIn("LARP_MESH_DECLARED_PRUNE", launch.kwargs["env"])
            self.assertTrue(Path(launch.kwargs["stdout"].name).name.startswith("gpu-times-"))
            self.assertFalse(timing.exists())
            t.main(ultra_args)
            self.assertNotIn("LARP_CARD_TIMES", run.call_args.kwargs["env"])
            previous_logs = set(play.glob("*.log"))
            for hud in ("off", "mini", "full", "metal"):
                run.reset_mock()
                with patch.object(t.setup, "main_display_size", return_value=(1728, 1117)):
                    t.main(["crossarch", "--wine", "arm", "--play", "--output", "1440p",
                            "--render-mode", "960p", "--real-frames", "--prewarm", "--fullscreen",
                            "--hud", hud, "--no-play-log"])
                prepare, start = run.call_args_list
                self.assertNotIn("LARP_LOG", prepare.kwargs["env"])
                env = start.kwargs["env"]
                self.assertEqual(env["LARP_DISPLAY_MODE"], "borderless")
                self.assertEqual(env["LARP_RESOLUTION"], "2560x1600")
                self.assertAlmostEqual(float(env["LARP_UPSCALER_SCALE"]), 0.6)
                self.assertEqual(env["LARP_PERF_OVERLAY"], "off" if hud == "metal" else hud)
                self.assertEqual(env["MTL_HUD_ENABLED"], "1" if hud == "metal" else "0")
                self.assertEqual(env["LARP_FRAME_GENERATION"], "off")
                self.assertEqual(env["LARP_LAZY_PIPELINES"], "0")
                self.assertEqual(env["LARP_LOG"], "off")
                self.assertEqual(env["LARP_HITCH_MS"], "0")
                self.assertEqual(start.kwargs["stdout"].name, os.devnull)
            t.main([*matched, "--no-play-log"])
            quiet = run.call_args.kwargs["env"]
            self.assertEqual(quiet["LARP_MACOS_PREWARM"], "traversal")
            self.assertNotIn("LARP_MACOS_WARM_REQUEST", quiet)
            self.assertEqual(set(play.glob("*.log")), previous_logs)
            with patch("sys.stderr"), self.assertRaises(SystemExit):
                t.main([*matched, "--no-play-log", "--gpu-times"])
            run.reset_mock()
            run.side_effect = subprocess.CalledProcessError(1, "prewarm")
            with self.assertRaises(subprocess.CalledProcessError):
                t.main(args)
            self.assertEqual(run.call_count, 1)
            self.assertEqual(run.call_args.args[0][2], "prewarm")

            run.side_effect = None
            run.reset_mock()
            paired = ["--output", "1080p", "--run", "native", "--prewarm"]
            def create_data(cmd, **kwargs):
                if cmd[2] == "prewarm-balanced":
                    (Path(kwargs["env"]["LARP_MACOS_HOME"])/"data").mkdir(exist_ok=True)
            run.side_effect = create_data
            t.main(["rosetta", "--real-frames", *paired])
            warm, launch = run.call_args_list
            prepared = Path(launch.kwargs["env"]["LARP_MACOS_HOME"])
            self.assertEqual((prepared/"data/save").read_bytes(), b"save")
            self.assertTrue((prepared/"prepared.ok").is_file())
            with self.assertRaisesRegex(ValueError, "Already recorded"):
                t.main(["rosetta", "--real-frames", *paired])
            # Simulate a stop after preparation, before the save copy.
            (prepared/"game.log").unlink()
            (prepared/"data/save").unlink()
            run.reset_mock()
            t.main(["rosetta", "--real-frames", *paired])
            self.assertEqual(run.call_count, 1)
            self.assertEqual(run.call_args.args[0][2], "run")
            self.assertEqual((prepared/"data/save").read_bytes(), b"save")
            self.assertEqual(warm.args[0][2], "prewarm-balanced")
            self.assertEqual(warm.kwargs["env"], launch.kwargs["env"])
            self.assertEqual(launch.kwargs["env"]["LARP_FRAME_GENERATION"], "off")
            self.assertEqual(launch.kwargs["env"]["LARP_LAZY_PIPELINES"], "1")
            self.assertEqual(launch.kwargs["env"]["LARP_UPSCALER_SCALE"], "0.66666667")
            with self.assertRaisesRegex(ValueError, "settings changed"):
                t.main(["crossarch", "--wine", "arm", *paired])
            t.main(["crossarch", "--wine", "arm", "--real-frames", *paired])
            self.assertNotEqual(run.call_args.kwargs["env"]["WINEPREFIX"], launch.kwargs["env"]["WINEPREFIX"])

    def test_pair_replays_frozen_history_without_driver_blobs(self):
        history = self.root/"history"
        history.mkdir()
        (history/"drawn-pipelines.txt").write_text("original")
        (history/"created-pipelines.bin").write_bytes(b"records")
        (history/"driver.blob").touch()
        pair = self.root/"pair"
        t.pair_home(pair, "crossarch", {}, self.data, history)
        (history/"drawn-pipelines.txt").write_text("changed")
        t.pair_home(pair, "rosetta", {}, self.data, history)
        self.assertEqual((pair/"history/drawn-pipelines.txt").read_text(), "original")
        self.assertEqual((pair/"history/created-pipelines.bin").read_bytes(), b"records")
        self.assertFalse((pair/"history/driver.blob").exists())

    def test_prewarm_requires_launch(self):
        with patch("sys.stderr"), patch.object(t, "probe") as probe:
            for mode in [["--check"], ["--probe"], []]:
                with self.assertRaises(SystemExit):
                    t.main(["crossarch", "--prewarm", *mode])
            probe.assert_not_called()

    def test_history_requires_play_and_an_existing_draw_list(self):
        with patch("sys.stderr"), patch.object(t, "probe") as probe:
            for mode in [["--check"], ["--run", "pair"], ["--probe"], ["--play"]]:
                with self.assertRaises(SystemExit):
                    t.main(["crossarch", "--draw-history", str(self.root), *mode])
            probe.assert_not_called()

    def test_check_and_default_never_launch(self):
        for extra in ([], ["--check"]):
            with patch.object(t.setup, "wine_path", return_value=self.wine), \
                    patch.object(t.setup, "gptk_path", return_value=self.lib), \
                    patch.object(t, "validate", return_value="4.0b4"), patch.object(t, "probe") as probe, \
                    patch.object(t.subprocess, "run") as run, patch("builtins.print"):
                t.main(["crossarch", "--wine", "arm", "--gptk", "B4", *extra])
                probe.assert_not_called()
                run.assert_not_called()
        self.assertFalse((self.root/"translator-comparison").exists())

    def test_probe_rejects_fallback_missing_dxr_or_missing_readback(self):
        env = t.settings(self.root, "crossarch", self.wine, self.lib)
        ok = ("CPU translator: crossarch (CPU)\n4 KiB write watch passed (7.3 us per first write)\n"
              "DXR tier: 1.1\nD3D12 copy, fence and readback passed\n")
        with patch("builtins.print"), patch.object(t.subprocess, "run") as run:
            for text in [ok.replace("crossarch", "rosetta"), ok.replace("4 KiB", "16 KiB"),
                         ok.replace("1.1", "0.0"), ok.split("D3D12")[0]]:
                run.return_value = subprocess.CompletedProcess([], 0, text)
                with self.assertRaisesRegex(ValueError, "No game launched"):
                    t.probe(env)
            run.return_value = subprocess.CompletedProcess([], 0, ok)
            t.probe(env)

    def test_reject_traversal(self):
        with patch("sys.stderr"), self.assertRaises(SystemExit):
            t.main(["crossarch", "--run", "../ordinary"])


if __name__ == "__main__":
    unittest.main()
