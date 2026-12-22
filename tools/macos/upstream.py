"""Compare locally fetched upstream refs against the last reviewed revisions."""
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
REVIEWED = {
    "VODKA + launcher": ("vodka/latest", "e71f45ab"),
    "Mac": ("upstream/latest", "4cc60f91"),
    "WinMac": ("winmac/latest", "d58509e1"),
}


def git(*args):
    return subprocess.check_output(["git", *args], cwd=ROOT, text=True).strip()


def main():
    for name, (ref, last) in REVIEWED.items():
        head = git("rev-parse", "--verify", f"refs/remotes/{ref}^{{commit}}")
        print(f"{name}: reviewed {last}, fetched {head[:8]}", flush=True)
        if git("merge-base", last, head) != git("rev-parse", last):
            raise SystemExit(f"{ref} has diverged; review the history before moving the baseline.")
        print(git("log", "--first-parent", "--oneline", f"{last}..{head}") or "No unreviewed commits")


if __name__ == "__main__":
    main()
