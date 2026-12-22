"""Local-only session summary and staged renderer checks."""
import json
import math
from pathlib import Path
import re
from rates import plain_line


def shader_count(directory):
    def inventory(folder):
        return {p.name for p in folder.glob("*.dxil") if p.is_file() and p.stat().st_size > 0}
    portable = inventory(directory)
    if not portable or portable != inventory(directory/"wide"):
        raise ValueError("Missing or mismatched Mac shader layouts. Rebuild before playing.")
    return len(portable)


def summary(lines):
    samples, intervals = [], []
    frames = hits = misses = peak = 0
    seconds = 0.0
    pressure = None
    packs = []
    for raw in lines:
        line = plain_line(raw)
        if "macOS real frame samples" in line:
            match = re.search(r"interval_us=\[([\d, ]+)\]", line)
            if match:
                intervals.extend(int(v) for v in re.findall(r"\d+", match[1]) if int(v) > 0)
        elif "macOS frame rates " in line:
            row = dict(re.findall(r"(\w+)=([\d.]+)", line))
            try:
                duration, real = float(row["seconds"]), int(row["real"])
            except (KeyError, ValueError):
                continue
            if math.isfinite(duration) and duration > 0 and real:
                frames += real
                seconds += duration
                samples.append(1000 * duration / real)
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
    slow = sorted(intervals, reverse=True)[:math.ceil(len(intervals)/100)]
    # Bound the chart without hiding spikes in long sessions.
    step = math.ceil(len(samples)/100)
    return dict(fps=frames/seconds, low=1e6*len(slow)/sum(slow) if slow else None,
                timeline=[max(samples[i:i+step]) for i in range(0, len(samples), step)],
                cache=100*hits/(hits+misses) if hits+misses else None, peak=peak/2**30,
                available=pressure, shaders=packs, hitches=sum(v > 100000 for v in intervals),
                timely=100*sum(v <= 20000 for v in intervals)/len(intervals) if intervals else None)


def save(log, home):
    with log.open(errors="replace") as lines:
        result = summary(lines)
    if result:
        path = Path(home)/"last-session.json"
        pending = path.with_suffix(".tmp")
        pending.write_text(json.dumps(result, allow_nan=False))
        pending.replace(path)
