import runpy
import sqlite3
import tempfile
import unittest
import zipfile
from pathlib import Path

transfer = runpy.run_path(str(Path(__file__).with_name("mobile-library.py")))["transfer"]


class TransferTests(unittest.TestCase):
    def test_versions_round_trip_and_reject_foreign_paths(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            identifier = "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA"
            for name in ("old", "current", "next"):
                (root / (name + ".pdf")).write_bytes(name.encode())
            db = sqlite3.connect(root / "library.sqlite")
            self.addCleanup(db.close)
            db.executescript("""
                CREATE TABLE documents(id TEXT, file_path TEXT, document_type TEXT, md5 TEXT);
                CREATE TABLE cards(highlight_pic_hash TEXT);
                CREATE TABLE pdf_replacement_history(replacement_path TEXT PRIMARY KEY, previous_path TEXT);
                CREATE TABLE pdf_replacement_redo(document_md5 TEXT, previous_path TEXT, replacement_path TEXT);
                INSERT INTO pdf_replacement_history VALUES ('current.pdf','old.pdf');
                INSERT INTO pdf_replacement_redo VALUES ('book','current.pdf','next.pdf');
            """)
            db.execute("INSERT INTO documents VALUES (?, 'current.pdf', 'pdf', 'book')", (identifier,))
            db.commit()
            folder = root / "portable"
            self.assertEqual(transfer(root / "library.sqlite", folder), 0)
            self.assertEqual((folder / "Sources" / (identifier + ".pdf")).read_bytes(), b"current")
            self.assertEqual(transfer(folder, root / "restored", restore=True), 0)
            copy = sqlite3.connect(root / "restored/MarginGraph.sqlite")
            self.addCleanup(copy.close)
            current, = copy.execute("SELECT file_path FROM documents").fetchone()
            old, = copy.execute("SELECT previous_path FROM pdf_replacement_history WHERE replacement_path=?", (current,)).fetchone()
            new, = copy.execute("SELECT replacement_path FROM pdf_replacement_redo WHERE previous_path=?", (current,)).fetchone()
            self.assertEqual([Path(p).read_bytes() for p in (old, current, new)], [b"old", b"current", b"next"])
            self.assertEqual(Path(new + ".md5").read_text(), "book")
            self.assertEqual(transfer(root / "restored/MarginGraph.sqlite", root / "again"), 0)
            self.assertEqual({p.read_bytes() for p in (root / "again/Versions").iterdir()}, {b"old", b"next"})
            portable = sqlite3.connect(folder / "MarginGraph.sqlite")
            self.addCleanup(portable.close)
            portable.execute("UPDATE pdf_replacement_history SET previous_path='../old.pdf'")
            portable.commit()
            with self.assertRaisesRegex(ValueError, "Invalid portable"):
                transfer(folder, root / "unsafe", restore=True)
            self.assertFalse((root / "unsafe").exists())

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
                CREATE TABLE documents(id TEXT, file_path TEXT, document_type TEXT, md5 TEXT);
                CREATE TABLE cards(highlight_pic_hash TEXT);
                INSERT INTO cards VALUES ('diagram');
                INSERT INTO documents VALUES ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','book.pdf','pdf','book');
                INSERT INTO documents VALUES ('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb','missing.mov','video','movie');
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

    def test_pack_converted_books_without_substituting_raw_or_variant_files(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            converted = root / "custom"
            converted.mkdir()
            digest = "ab" * 16
            data = b"%PDF-1.7\nactive rendering"
            (converted / (digest + ".pdf")).write_bytes(data)
            (root / "fixed.PDF").write_bytes(data)
            (root / "original.epub").write_bytes(b"raw ebook")
            (converted / ("c" * 32 + "_old.pdf")).write_bytes(data)
            (converted / ("d" * 32 + ".pdf")).write_bytes(b"not a PDF")
            db = sqlite3.connect(root / "library.sqlite")
            db.executescript("""
                CREATE TABLE documents(id TEXT, file_path TEXT, document_type TEXT, md5 TEXT);
                CREATE TABLE cards(highlight_pic_hash TEXT);
            """)
            rows = [
                ("aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa", "original.epub", "epub", digest.upper()),
                ("bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb", "fixed.PDF", "docx", "legacy"),
                ("cccccccc-cccc-cccc-cccc-cccccccccccc", "original.epub", "epub", "c" * 32),
                ("dddddddd-dddd-dddd-dddd-dddddddddddd", "original.epub", "epub", "d" * 32),
                ("eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee", "original.epub", "epub", "../fixed"),
            ]
            db.executemany("INSERT INTO documents VALUES (?,?,?,?)", rows)
            db.commit()
            db.close()
            folder = root / "portable"
            self.assertEqual(transfer(root / "library.sqlite", folder, documents=[converted]), 3)
            self.assertEqual(len(list((folder / "Sources").iterdir())), 2)
            for identifier, *_ in rows[:2]:
                self.assertEqual((folder / "Sources" / (identifier.upper() + ".pdf")).read_bytes(), data)
            self.assertEqual(transfer(folder, root / "restored", restore=True), 3)
            restored = sqlite3.connect(root / "restored/MarginGraph.sqlite")
            path, kind, key = restored.execute(
                "SELECT file_path, document_type, md5 FROM documents WHERE id=?", (rows[0][0],)
            ).fetchone()
            restored.close()
            self.assertEqual((Path(path).read_bytes(), kind, key), (data, "epub", digest.upper()))

    def test_book_round_trip_keeps_original_and_active_pagination(self):
        formats = [("epub", ".epub", ".epub"), ("markdown", ".Markdown", ".md"), ("text", ".TEXT", ".txt"),
                   ("html", ".HTML", ".html"), ("html", ".HTM", ".htm"), ("html", ".xhtml", ".xhtml"),
                   ("html", ".webarchive", ".webarchive"), ("rtf", ".RTF", ".rtf"), ("comic", ".CBZ", ".cbz"), ("fb2", ".FB2", ".fb2"), ("fb2", ".fb2.zip", ".zfb2"), ("fb2", ".ZFB2", ".zfb2")]
        for kind, ext, canonical in formats:
            with self.subTest(kind=kind), tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp)
                identifier = "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA"
                original = root / ("Book" + ext)
                if kind == "epub":
                    with zipfile.ZipFile(original, "w") as archive:
                        archive.writestr("META-INF/container.xml", "<container/>")
                elif canonical == ".zfb2":
                    with zipfile.ZipFile(original, "w") as archive:
                        archive.writestr("book.fb2", "<FictionBook/>")
                else:
                    original.write_text("Chapter I\nField notes.", encoding="utf-16" if kind == "text" else "utf-8")
                (root / "Active.pdf").write_bytes(b"%PDF-fixed")
                (root / "Active.source_path").write_text(str(original))
                db = sqlite3.connect(root / "library.sqlite")
                db.executescript("""
                    CREATE TABLE documents(id TEXT, file_path TEXT, document_type TEXT, md5 TEXT);
                    CREATE TABLE cards(highlight_pic_hash TEXT);
                """)
                db.execute("INSERT INTO documents VALUES (?, 'Active.pdf', ?, 'book')", (identifier, kind))
                db.commit()
                db.close()
                self.assertEqual(transfer(root / "library.sqlite", root / "pack"), 0)
                self.assertEqual(transfer(root / "pack", root / "restore", restore=True), 0)
                self.assertEqual(transfer(root / "restore/MarginGraph.sqlite", root / "again"), 0)
                for name in ("pack", "restore", "again"):
                    base = root / name / "Sources" / identifier
                    self.assertEqual(base.with_suffix(canonical).read_bytes(), original.read_bytes())
                    self.assertEqual(base.with_suffix(".pdf").read_bytes(), b"%PDF-fixed")
                    self.assertFalse(base.with_suffix(".source_path").exists())

    def test_rejects_escaping_image_and_discards_partial_copy(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            db = sqlite3.connect(root / "library.sqlite")
            db.executescript("""
                CREATE TABLE documents(id TEXT, file_path TEXT, document_type TEXT, md5 TEXT);
                CREATE TABLE cards(highlight_pic_hash TEXT);
                INSERT INTO cards VALUES ('../outside');
            """)
            db.close()
            with self.assertRaises(ValueError):
                transfer(root / "library.sqlite", root / "transfer")
            self.assertFalse((root / "transfer").exists())


if __name__ == "__main__":
    unittest.main()
