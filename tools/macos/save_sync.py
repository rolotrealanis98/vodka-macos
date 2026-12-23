"""Pull story progress from the other Mac, outside the offline game process."""
import base64
import ctypes
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import time
import uuid
from contextlib import contextmanager


PROFILES = Path.home()/".cache/vodka-macos/profiles"
STUDIO = (PROFILES/"m5-play/launcher.json").is_file()
PROFILE = PROFILES/("m5-play" if STUDIO else "crossarch-ultra")
PEER = "mbp-ts" if STUDIO else "m5"
SAVE = Path("data/7952987A/saves/0009000000000001/00000000-0000-0000-0000-00007952987a")
CONTAINER = re.compile(r"(SARC[0-9]{4}|Player)~[0-9a-f]{16}")


def require(ok, message="Incomplete or unexpected save data. No saves imported."):
    if not ok:
        raise ValueError(message)


@contextmanager
def idle(profile):
    lock = profile/"launch.lock"
    try:
        lock.mkdir()
    except FileExistsError:
        raise ValueError("Close the game on both Macs and try again.") from None
    try:
        require(subprocess.run(["/usr/bin/pgrep", "-ix", "vodka.exe|winmac.exe"],
                               stdout=subprocess.DEVNULL).returncode == 1,
                "Close the game on both Macs and try again.")
        yield
    finally:
        lock.rmdir()


def inspect(folder, payload=False, only=None):
    """Accept only complete versioned containers. Exclude device preferences."""
    require(folder.is_dir() and not folder.is_symlink(), "No local story save. Save in game first.")
    slots = {}
    for container in ([only] if only is not None else sorted(folder.iterdir())):
        if not container.name.startswith(("SARC", "Player")):
            continue
        match = CONTAINER.fullmatch(container.name)
        require(match and not container.is_symlink() and container.is_dir())
        versions = list(container.iterdir())
        require(len(versions) == 1)
        version = versions[0]
        require(re.fullmatch(r"v[0-9]+", version.name) and not version.is_symlink() and version.is_dir())
        files = {}
        for path in sorted(version.iterdir()):
            require(not path.is_symlink() and path.is_file() and path.stat().st_size <= 16*1024*1024)
            files[path.name] = path.read_bytes()
        require(len(files.get("blobs", b"")) == 4)
        count = int.from_bytes(files["blobs"], "little")
        require(0 < count <= 64 and set(files) == {"blobs", "manifest", *map(str, range(count))})
        record = files["manifest"]
        fields = []
        for _ in range(count + 2):
            size = int.from_bytes(record[:4], "little")
            require(len(record) >= size + 4)
            fields.append(record[4:4+size].decode())
            record = record[4+size:]
        require(not record and fields[0] == match[1] and files["0"])
        digests = {k: hashlib.sha256(v).hexdigest() for k, v in files.items()}
        slot = dict(version=version.name, modified=(version/"0").stat().st_mtime_ns, hashes=digests)
        if payload:
            slot["files"] = {k: base64.b64encode(v).decode() for k, v in files.items()}
        slots[container.name] = slot
    require(any(k.startswith("SARC") for k in slots), "No story save found. Save in game first.")
    return slots


def summary(slots):
    entries = {k: v["hashes"] for k, v in slots.items()}
    times = [v["modified"] for k, v in slots.items() if k.startswith("SARC")]
    return dict(id=hashlib.sha256(json.dumps(entries, sort_keys=True).encode()).hexdigest(),
                modified=max(times)/1e9, count=len(times))


def remote(action):
    result = subprocess.run(["/usr/bin/ssh", "-T", "-oBatchMode=yes", "-oConnectTimeout=5",
                             "-oStrictHostKeyChecking=yes", PEER, "/usr/bin/python3", "-B",
                             "~/Documents/GitHub/personal/vodka-macos-rolo/tools/macos/save_sync.py", action],
                            capture_output=True, timeout=25)
    if result.returncode:
        if b"Close the game" in result.stderr:
            raise ValueError("Close the game on both Macs and try again.")
        raise ValueError("Couldn’t read the other Mac. Check that it’s awake, connected and has the updated launcher.")
    return json.loads(result.stdout)


def install(profile, incoming, local_id, remote_id):
    saves = profile/SAVE
    require(summary(inspect(saves))["id"] == local_id, "Local saves changed. Review again.")
    backups = profile/"save-backups"
    backups.mkdir(mode=0o700, exist_ok=True)
    backup = Path(tempfile.mkdtemp(prefix=time.strftime("%Y%m%d-%H%M%S-"), dir=backups))
    staged = backup/"saves"
    try:
        # Keep local-only slots and SettingsProfileSettings. Never follow links.
        require(not any(p.is_symlink() for p in saves.rglob("*")))
        shutil.copytree(saves, staged, symlinks=True)
        for name, item in incoming.items():
            require(CONTAINER.fullmatch(name) and re.fullmatch(r"v[0-9]+", item["version"]))
            if (staged/name).exists():
                shutil.rmtree(staged/name)
            version = staged/name/item["version"]
            version.mkdir(parents=True)
            for key, value in item["files"].items():
                require(re.fullmatch(r"manifest|blobs|[0-9]+", key))
                path = version/key
                path.write_bytes(base64.b64decode(value, validate=True))
                os.utime(path, ns=(item["modified"], item["modified"]))
        verified = inspect(staged)
        require(summary({k: verified[k] for k in incoming})["id"] == remote_id,
                "The other Mac’s saves changed. Review again.")
        require(summary(inspect(saves))["id"] == local_id, "Local saves changed. Review again.")
        # APFS swaps both directories atomically. The old tree is now the backup.
        libc = ctypes.CDLL(None, use_errno=True)
        if libc.renamex_np(os.fsencode(staged), os.fsencode(saves), 0x00000002) != 0:
            raise OSError(ctypes.get_errno(), "Could not swap saves")
    except Exception:
        shutil.rmtree(backup, ignore_errors=True)
        raise


def private_tree(folder):
    require(folder.is_dir() and folder.resolve() == folder.absolute(),
            "Save folder missing or linked. Choose a local folder.")
    for path in folder.rglob("*"):
        require(not path.is_symlink() and (path.is_dir() or
                (path.is_file() and path.stat().st_nlink == 1)), "Linked save files aren’t supported.")


def roam_folder(profile, key):
    require(re.fullmatch("[0-9a-f]{32}", key), "Invalid Free Roam copy.")
    folder = profile/"free-roam"/key
    private_tree(folder)
    return folder


def describe(folder):
    slots = inspect(folder/SAVE)
    latest = max((v["modified"], k, v["version"]) for k, v in slots.items() if k.startswith("SARC"))
    with (folder/SAVE/latest[1]/latest[2]/"0").open("rb") as f:
        header = f.read(168)
    title = header[40:].decode("utf-16le", "replace").split("\0")[0] if header.startswith(b"ASAV") else ""
    return dict(id=folder.name, name=(folder/"name.txt").read_text(), title=title,
                modified=latest[0]/1e9)


def roam_data(profile, key):
    folder = roam_folder(profile, key)
    describe(folder)  # Never fall back to Story if a selected copy disappears.
    return folder/"data"


def copy_progress(profile, name, source=None):
    name = name.strip()
    require(0 < len(name) <= 48 and name.isprintable(), "Use a name of 1–48 characters.")
    root = profile/"free-roam"
    root.mkdir(mode=0o700, exist_ok=True)
    require(root.resolve() == root.absolute())
    private_tree(profile/"data")
    source = source or profile/SAVE
    single = CONTAINER.fullmatch(source.name) and source.name.startswith("SARC")
    require(single or source.name == SAVE.name, "Choose a SARC slot or the folder containing your slots.")
    private_tree(source)
    if single:
        inspect(source.parent, only=source)
    stage = Path(tempfile.mkdtemp(dir=root, prefix=".copy-"))
    try:
        # Start with local controls/settings. Never copy plugins or arbitrary
        # companion files from an imported save directory.
        shutil.copytree(profile/"data", stage/"data", symlinks=True)
        target = stage/SAVE
        if source != profile/SAVE:
            incoming = [source] if single else [source/k for k in inspect(source)]
            for old in target.iterdir():
                if old.name.startswith("SARC") or (old.name.startswith("Player") and
                        any(p.name.startswith("Player") for p in incoming)):
                    shutil.rmtree(old)
            for slot in incoming:
                shutil.copytree(slot, target/slot.name, symlinks=True)
        private_tree(stage)
        slots = inspect(target)
        for slot, item in slots.items():
            if slot.startswith("SARC"):
                version = target/slot/item["version"]
                with (version/"0").open("rb") as f:
                    require(f.read(4) == b"ASAV" and (version/"1").is_file(),
                            "This slot is missing its game save or header.")
        (stage/"name.txt").write_text(name)
        key = uuid.uuid4().hex
        result = describe(stage)
        stage.rename(root/key)
        return dict(result, id=key)
    except Exception:
        shutil.rmtree(stage, ignore_errors=True)
        raise


def main(args):
    with idle(PROFILE):
        if args == ["copies"]:
            copies = []
            for folder in (PROFILE/"free-roam").glob("*"):
                if re.fullmatch("[0-9a-f]{32}", folder.name):
                    try:
                        copies.append(describe(roam_folder(PROFILE, folder.name)))
                    except (ValueError, OSError):
                        copies.append(dict(id=folder.name, name="Unreadable copy", title="", modified=0))
            return sorted(copies, key=lambda item: -item["modified"])
        if len(args) in (2, 3) and args[0] == "copy":
            return copy_progress(PROFILE, args[1], Path(args[2]) if len(args) == 3 else None)
        if args == ["export"]:
            return inspect(PROFILE/SAVE, payload=True)
        here = summary(inspect(PROFILE/SAVE))
        if args == ["summary"]:
            return here
        if args == ["compare"]:
            return dict(local=here, peer=remote("summary"))
        if len(args) == 3 and args[0] == "import":
            install(PROFILE, remote("export"), args[1], args[2])
            return {"ok": True}
        raise ValueError("Unknown save action.")


if __name__ == "__main__":
    try:
        print(json.dumps(main(sys.argv[1:])))
    except (OSError, ValueError, subprocess.SubprocessError, KeyError, TypeError) as exc:
        sys.exit(str(exc))
