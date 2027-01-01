"""Exercise the OpenWrt file-list hook without touching a running modem."""
import os
from pathlib import Path
import sqlite3
import subprocess
import tempfile
import unittest


HOOK = Path(__file__).resolve().parents[1] / "files/lib/upgrade/qmodem-smsd.sh"


class BackupTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.db = self.root / "sms.sqlite3"
        self.db.touch()

    def run_hook(self, *, failure=False, **env):
        script = """
            uci() { echo "$PWD/sms.sqlite3"; }
            service() {
                case "$1" in
                    running) test "$RUNNING" = 1 ;;
                    *) echo "$1" >> actions ;;
                esac
            }
            pidof() { test "$STUCK" = 1; }
            sleep() { :; }
            db="$PWD/sms.sqlite3"
            printf '%s\\n' "$PWD/config" "$db" "$db-shm" "$db-wal" > list
            touch config
            sysupgrade_init_conffiles=
        """ + HOOK.read_text().replace("/etc/init.d/qmodem-smsd", "service") + """
            $sysupgrade_init_conffiles list
            if [ "$ARCHIVE" = 1 ]; then
                tar czf backup.tar.gz -T list || exit 1
                mkdir restore && tar xzf backup.tar.gz -C restore || exit 1
            fi
            exit "${RESULT:-0}"
        """
        result = subprocess.run(["sh", "-c", script], cwd=self.root,
                                env={**os.environ, "RUNNING": "1", **env},
                                capture_output=True, text=True)
        self.assertEqual(result.returncode != 0, failure, result.stderr)
        actions = self.root / "actions"
        return actions.read_text().splitlines() if actions.exists() else []

    def test_upgrade_recovers_uncheckpointed_message(self):
        con = sqlite3.connect(self.db)
        self.addCleanup(con.close)
        con.execute("PRAGMA journal_mode=WAL")
        con.execute("CREATE TABLE messages(id INTEGER PRIMARY KEY)")
        con.execute("PRAGMA wal_checkpoint(TRUNCATE)")
        con.execute("INSERT INTO messages VALUES (42)")
        con.commit()
        self.assertGreater(Path(str(self.db) + "-wal").stat().st_size, 0)
        self.assertEqual(self.run_hook(ARCHIVE="1"), ["stop"])
        restored = next((self.root / "restore").rglob("sms.sqlite3"))
        self.assertFalse(Path(str(restored) + "-shm").exists())
        db = sqlite3.connect(restored)
        self.addCleanup(db.close)
        self.assertEqual(db.execute("PRAGMA integrity_check").fetchone(), ("ok",))
        self.assertEqual(db.execute("SELECT id FROM messages").fetchall(), [(42,)])

    def test_list_deduplicates_without_stopping(self):
        self.assertEqual(self.run_hook(CONF_BACKUP_LIST="1"), [])
        self.assertEqual([Path(p).name for p in (self.root / "list").read_text().splitlines()],
                         ["config", "sms.sqlite3"])

    def test_manual_backup_resumes_service(self):
        self.assertEqual(self.run_hook(CONF_BACKUP="-"), ["stop", "start"])

    def test_failed_upgrade_resumes_service(self):
        self.assertEqual(self.run_hook(RESULT="1", failure=True), ["stop", "start"])

    def test_stuck_writer_aborts_backup(self):
        self.assertEqual(self.run_hook(STUCK="1", failure=True), ["stop", "start"])

    def test_stopped_service_stays_stopped(self):
        self.assertEqual(self.run_hook(RUNNING="0", CONF_BACKUP="-"), [])

    def test_no_database(self):
        self.db.unlink()
        self.assertEqual(self.run_hook(), [])


if __name__ == "__main__":
    unittest.main()
