"""Local-only session summary and staged renderer checks."""
import json
import ctypes
import contextlib
import threading
import sys
import os
import math
from pathlib import Path
import re
from rates import plain_line


def stalled_draws(logs, pipelines):
    """Maximum single wait per previously drawn key, including multi-target and quad draws."""
    drawn = pipelines/"drawn-pipelines.txt"
    if not drawn.is_file():
        return {}
    known = set(drawn.read_text(errors="replace").splitlines())
    waits = {}
    for log in logs:
        if log.is_symlink() or not log.is_file():
            continue
        with log.open(errors="replace") as lines:
            for line in lines:
                if "pipeline: stall on draw/dispatch" not in line:
                    continue
                fields = dict(re.findall(r'\b(\w+)="?([\w.-]+)', plain_line(line)))
                key, ms = fields.get("key", ""), fields.get("ms", "")
                if (fields.get("kind") == "graphics_depth" and key in known
                        and re.fullmatch("[0-9a-f]{32}", key) and re.fullmatch("[0-9]{2,9}", ms)
                        and int(ms) >= 50):
                    waits[key] = max(waits.get(key, 0), int(ms))
    return {key: waits[key] for key in sorted(waits, key=lambda k: (-waits[k], k))[:64]}


def shader_count(directory):
    def inventory(folder):
        return {p.name for p in folder.glob("*.dxil") if p.is_file() and p.stat().st_size > 0}
    portable = inventory(directory)
    if not portable or portable != inventory(directory/"wide"):
        raise ValueError("Missing or mismatched Mac shader layouts. Rebuild before playing.")
    # The renderer skips retired hash.stage pairs before loading either layout.
    # Still check parity of the entire shipped pack above.
    source = Path(__file__).resolve().parents[2]/"crates/larp-gpu/src/retired_shaders.rs"
    retired = set(re.findall(r'^\s*"([0-9a-f]{16}\.\w+)",', source.read_text(), re.M))
    active = sum(Path(name).stem not in retired for name in portable)
    if not active:
        raise ValueError("No active Mac shader replacements.")
    return active


def summary(lines):
    samples, intervals = [], []
    busy = []
    recent = []
    frames = hits = misses = peak = 0
    seconds = 0.0
    pressure = None
    packs = []
    for raw in lines:
        line = plain_line(raw)
        if "macOS real frame samples" in line:
            match = re.search(r"interval_us=\[([\d, ]+)\]", line)
            if match:
                recent = [int(v) for v in re.findall(r"\d+", match[1]) if int(v) > 0]
                intervals.extend(recent)
        elif "macOS frame rates " in line:
            batch, recent = recent, []
            row = dict(re.findall(r"(\w+)=([\d.]+)", line))
            try:
                duration, real = float(row["seconds"]), int(row["real"])
                draws, generated = int(row.get("draws_per_frame", 0)), int(row.get("generated", 0))
                hitches = int(row.get("over_100ms", 0))
            except (KeyError, ValueError):
                continue
            if math.isfinite(duration) and duration > 0 and real:
                frames += real
                seconds += duration
                samples.append(1000 * duration / real)
                if draws >= 3000:
                    busy.append((duration, real, generated, hitches, batch))
        elif "macOS texture reuse" in line:
            row = {k: int(v) for k, v in re.findall(r"(\w+)=(\d+)", line)}
            hits += row.get("kept_hits", 0) + row.get("shown_hits", 0)
            misses += row.get("misses", 0)
            peak = max(peak, row.get("kept_bytes", 0))
            if "available_mb" in row:
                pressure = min(pressure if pressure is not None else row["available_mb"], row["available_mb"])
        elif "shader replacements: folder read" in line:
            match = re.search(r"\busable=(\d+)", line)
            if match:
                packs.append(int(match[1]))
    if not frames:
        return None
    # Exclude menus and loading from the gameplay comparison. Older renderers
    # omit real intervals during FG: never infer a 1% low from partial samples.
    presented = None
    if busy:
        seconds = sum(b[0] for b in busy)
        frames = sum(b[1] for b in busy)
        presented = (frames + sum(b[2] for b in busy))/seconds
        samples = [1000 * b[0]/b[1] for b in busy]
        intervals = [v for b in busy for v in b[4]] if all(b[4] for b in busy) else []
    slow = sorted(intervals, reverse=True)[:math.ceil(len(intervals)/100)]
    # Bound the chart without hiding spikes in long sessions.
    step = math.ceil(len(samples)/100)
    return dict(fps=frames/seconds, presented=presented, low=1e6*len(slow)/sum(slow) if slow else None,
                timeline=[max(samples[i:i+step]) for i in range(0, len(samples), step)],
                cache=100*hits/(hits+misses) if hits+misses else None, peak=peak/2**30,
                available=pressure, shaders=packs,
                hitches=sum(b[3] for b in busy) if busy else sum(v > 100000 for v in intervals),
                within30=100*sum(v <= 33333 for v in intervals)/len(intervals) if intervals else None,
                timely=100*sum(v <= 20000 for v in intervals)/len(intervals) if intervals else None)


@contextlib.contextmanager
def monitor(env, home, enabled):
    """Publish changes in Darwin pressure without spawning sysctl per sample."""
    levels = {1: "normal", 2: "warning", 4: "critical"}
    observed = []
    if not enabled or sys.platform != "darwin":
        yield observed
        return
    query = ctypes.CDLL(None).sysctlbyname
    stop = threading.Event()
    ready = threading.Event()
    path = home/f"host-pressure-{os.getpid()}"
    env["LARP_MACOS_PRESSURE_FILE"] = "Z:" + str(path).replace("/", "\\")

    def watch():
        last = None
        while not stop.is_set():
            value = ctypes.c_int()
            size = ctypes.c_size_t(ctypes.sizeof(value))
            ok = query(b"kern.memorystatus_vm_pressure_level", ctypes.byref(value),
                       ctypes.byref(size), None, 0) == 0
            level = value.value if ok and value.value in levels else 0
            if level != last:
                if level:
                    observed.append(levels[level])
                try:
                    pending = path.with_suffix(".tmp")
                    pending.write_text(str(level))
                    pending.replace(path)
                    last = level
                except OSError:
                    pass
            ready.set()
            stop.wait(2)

    worker = threading.Thread(target=watch, daemon=True)
    worker.start()
    try:
        ready.wait(1)
        yield observed
    finally:
        stop.set()
        worker.join()
        env.pop("LARP_MACOS_PRESSURE_FILE", None)
        with contextlib.suppress(OSError):
            path.unlink()


def save(log, home, pressure=()):
    with log.open(errors="replace") as lines:
        result = summary(lines)
    if result:
        result["pressure"] = next((v for v in ("critical", "warning", "normal") if v in pressure), None)
        path = Path(home)/"last-session.json"
        pending = path.with_suffix(".tmp")
        pending.write_text(json.dumps(result, allow_nan=False))
        pending.replace(path)
