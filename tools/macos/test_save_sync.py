import tempfile
import unittest
from pathlib import Path

import save_sync as sync


def slot(folder, data):
    path = folder/"SARC0015~f3ad35e1a05a7da0/v2"
    path.mkdir(parents=True)
    (path/"0").write_bytes(data)
    (path/"blobs").write_bytes((1).to_bytes(4, "little"))
    fields = [b"SARC0015", b"", b"save"]
    (path/"manifest").write_bytes(b"".join(len(v).to_bytes(4, "little")+v for v in fields))
    return path


class SaveSync(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.profile = Path(temp.name)
        self.saves = self.profile/sync.SAVE
        self.local = slot(self.saves, b"original")
        self.peer = slot(self.profile/"peer", b"remote")
        self.incoming = sync.inspect(self.profile/"peer", payload=True)
        self.before = sync.summary(sync.inspect(self.saves))["id"]
        self.after = sync.summary(self.incoming)["id"]

    def test_backup_and_device_settings_survive(self):
        (self.saves/"SettingsProfileSettings").write_bytes(b"local")
        sync.install(self.profile, self.incoming, self.before, self.after)
        self.assertEqual((self.local/"0").read_bytes(), b"remote")
        self.assertEqual((self.saves/"SettingsProfileSettings").read_bytes(), b"local")
        backup, = (self.profile/"save-backups").glob("*/saves")
        self.assertEqual(sync.summary(sync.inspect(backup))["id"], self.before)

    def test_changed_since_preview(self):
        (self.local/"0").write_bytes(b"newer")
        with self.assertRaisesRegex(ValueError, "Local saves changed"):
            sync.install(self.profile, self.incoming, self.before, self.after)
        self.assertEqual((self.local/"0").read_bytes(), b"newer")

    def test_bad_transfer_does_not_replace_saves(self):
        entry = next(iter(self.incoming.values()))
        for key in ("0", "../escape"):
            entry["files"][key] = "dGVzdA=="
            with self.assertRaises(ValueError):
                sync.install(self.profile, self.incoming, self.before, self.after)
            self.assertEqual((self.local/"0").read_bytes(), b"original")

    def test_busy_and_incomplete(self):
        (self.profile/"launch.lock").mkdir()
        with self.assertRaisesRegex(ValueError, "Close the game"):
            with sync.idle(self.profile):
                self.fail()
        (self.peer/"0").unlink()
        with self.assertRaises(ValueError):
            sync.inspect(self.profile/"peer")
