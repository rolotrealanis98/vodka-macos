import tempfile
import unittest
from unittest.mock import patch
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
        # macOS exposes /private/var through the /var symlink.
        self.profile = Path(temp.name).resolve()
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

    def test_free_roam_keeps_writes_and_imports_out_of_story(self):
        (self.local/"0").write_bytes(b"ASAV"+bytes(36)+"Chapter one".encode("utf-16le"))
        (self.local/"1").write_bytes(b"header")
        (self.local/"blobs").write_bytes((2).to_bytes(4, "little"))
        with (self.local/"manifest").open("ab") as f:
            f.write(b"\x06\0\0\0header")
        before = sync.summary(sync.inspect(self.saves))
        copy = sync.copy_progress(self.profile, "Drive")
        self.assertEqual(copy["title"], "Chapter one")
        folder = sync.roam_data(self.profile, copy["id"]).parent
        other = folder/self.local.relative_to(self.profile)
        (other/"0").write_bytes(b"ASAV"+bytes(36)+"Later".encode("utf-16le"))
        another = sync.copy_progress(self.profile, "Imported", other.parent)
        self.assertEqual(another["title"], "Later")
        self.assertEqual(before, sync.summary(sync.inspect(self.saves)))
        (other/"0").unlink()
        for key in ("../data", copy["id"], "a"*32):
            with self.assertRaises(ValueError):
                sync.roam_data(self.profile, key)

    def test_linked_copy_cannot_redirect_to_story(self):
        folder = self.profile/"free-roam"/("a"*32)
        folder.mkdir(parents=True)
        (folder/"data").symlink_to(self.profile/"data")
        with self.assertRaises(ValueError):
            sync.roam_data(self.profile, folder.name)

    def cloud(self, device, *args):
        profile = self.profile if device == "studio" else self.profile/"second"
        with patch.multiple(sync, PROFILE=profile, DEVICE=device, ICLOUD=self.profile/"drive"):
            return sync.cloud(list(args))

    def cloud_pair(self):
        (self.profile/"drive").mkdir()
        peer = slot(self.profile/"second"/sync.SAVE, b"ASAV"+bytes(36)+"Down to Earth".encode("utf-16le"))
        (self.saves/"SettingsProfileSettings").write_bytes(b"private")
        self.cloud("studio", "cloud-publish")
        self.cloud("macbook", "cloud-publish")
        return peer

    def test_cloud_preserves_both_branches_until_confirmation(self):
        peer = self.cloud_pair()
        self.cloud("studio", "cloud-publish")
        snapshots = list((self.profile/"drive/GTA VI/Story").glob("*.json"))
        self.assertEqual(len(snapshots), 2)
        self.assertTrue(all(b"SettingsProfileSettings" not in p.read_bytes() for p in snapshots))
        review = self.cloud("studio", "cloud-check")
        self.assertTrue(review["independent"])
        self.assertEqual(review["peer"]["title"], "Down to Earth")
        self.cloud("studio", "cloud-keep", self.before, review["file"])
        self.assertTrue(self.cloud("studio", "cloud-check")["seen"])
        self.assertEqual((self.local/"0").read_bytes(), b"original")
        self.cloud("studio", "cloud-import", self.before, review["file"])
        self.assertEqual((self.local/"0").read_bytes(), (peer/"0").read_bytes())
        self.assertEqual((self.saves/"SettingsProfileSettings").read_bytes(), b"private")
        backup, = (self.profile/"save-backups").glob("*/saves")
        self.assertEqual(sync.summary(sync.inspect(backup))["id"], self.before)

    def test_cloud_stale_review_and_corrupt_snapshot(self):
        peer = self.cloud_pair()
        review = self.cloud("studio", "cloud-check")
        (peer/"0").write_bytes(b"later")
        self.cloud("macbook", "cloud-publish")
        with self.assertRaisesRegex(ValueError, "changed"):
            self.cloud("studio", "cloud-import", self.before, review["file"])
        review = self.cloud("studio", "cloud-check")
        (self.local/"0").write_bytes(b"new local")
        with self.assertRaisesRegex(ValueError, "changed"):
            self.cloud("studio", "cloud-import", self.before, review["file"])
        (self.profile/"drive/GTA VI/Story"/review["file"]).write_bytes(b"partial")
        with self.assertRaisesRegex(ValueError, "Incomplete"):
            self.cloud("studio", "cloud-check")
        self.assertEqual((self.local/"0").read_bytes(), b"new local")
