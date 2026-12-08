import runpy
import sqlite3
import tempfile
import unittest
from pathlib import Path

transfer = runpy.run_path(str(Path(__file__).with_name("mobile-library.py")))["transfer"]


class TransferTests(unittest.TestCase):
    def test_round_trip_including_wal_and_missing_source(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            source = root / "book.pdf"
            source.write_bytes(b"book")
            (root / "Media").mkdir()
            (root / "Media" / "diagram.png").write_bytes(b"image")
            db = sqlite3.connect(root / "library.sqlite")
            self.addCleanup(db.close)
            db.executescript("""
                PRAGMA journal_mode=WAL;
                CREATE TABLE documents(id TEXT, file_path TEXT, document_type TEXT);
                CREATE TABLE cards(highlight_pic_hash TEXT);
                INSERT INTO cards VALUES ('diagram');
                INSERT INTO documents VALUES ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','book.pdf','pdf');
                INSERT INTO documents VALUES ('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb','missing.mov','video');
            """)
            folder = root / "transfer"
            self.assertEqual(transfer(root / "library.sqlite", folder), 1)
            self.assertEqual(transfer(folder, root / "restored", restore=True), 1)
            self.assertEqual(db.execute("SELECT file_path FROM documents LIMIT 1").fetchone()[0], "book.pdf")
            copy = sqlite3.connect(root / "restored/MarginGraph.sqlite")
            self.addCleanup(copy.close)
            path = Path(copy.execute("SELECT file_path FROM documents LIMIT 1").fetchone()[0])
            self.assertEqual(path.read_bytes(), b"book")
            self.assertEqual((root / "restored/Media/diagram.png").read_bytes(), b"image")
            with self.assertRaises(FileExistsError):
                transfer(folder, root / "restored", restore=True)
            self.assertTrue(path.exists())

    def test_rejects_escaping_image_and_discards_partial_copy(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            db = sqlite3.connect(root / "library.sqlite")
            db.executescript("""
                CREATE TABLE documents(id TEXT, file_path TEXT, document_type TEXT);
                CREATE TABLE cards(highlight_pic_hash TEXT);
                INSERT INTO cards VALUES ('../outside');
            """)
            db.close()
            with self.assertRaises(ValueError):
                transfer(root / "library.sqlite", root / "transfer")
            self.assertFalse((root / "transfer").exists())


if __name__ == "__main__":
    unittest.main()
