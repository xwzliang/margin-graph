import base64
import hashlib
import io
import json
import plistlib
import runpy
import sqlite3
import tempfile
import unittest
import zipfile
from pathlib import Path

transfer = runpy.run_path(str(Path(__file__).with_name("mobile-library.py")))["transfer"]


class TransferTests(unittest.TestCase):
    def test_original_mobile_imports_round_trip_only_when_requested(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            folder = root / "mobile"
            originals = folder / "Original"
            (originals / "later").mkdir(parents=True)
            with sqlite3.connect(folder / "MarginGraph.sqlite") as db:
                db.executescript("""
                    CREATE TABLE documents(id TEXT, file_path TEXT, document_type TEXT, md5 TEXT);
                    CREATE TABLE cards(highlight_pic_hash TEXT);
                """)
            db.close()
            files = {"Notes #1.marginpkg": b"old" * 500000, "later/Notes #1.marginpkg": b"new"}
            entries = []
            for name, payload in files.items():
                (originals / name).write_bytes(payload)
                entries.append(dict(path=name.split("/"), sha256=hashlib.sha256(payload).hexdigest()))
            (originals / "unlisted.zip").write_bytes(b"private")
            index = folder / "Originals.json"
            index.write_text(json.dumps(entries))
            restored = root / "restored"
            self.assertEqual(transfer(folder, restored, restore=True), 0)
            self.assertEqual(transfer(restored / "MarginGraph.sqlite", root / "ordinary"), 0)
            self.assertFalse((root / "ordinary/Original").exists())
            self.assertFalse((root / "ordinary/Originals.json").exists())
            self.assertEqual(transfer(restored / "MarginGraph.sqlite", root / "full", include_originals=True), 0)
            for base in [restored, root / "full"]:
                self.assertFalse((base / "Original/unlisted.zip").exists())
                self.assertEqual((base / "Originals.json").read_bytes(), index.read_bytes())
                for name, payload in files.items():
                    self.assertEqual((base / "Original" / name).read_bytes(), payload)

            def reject():
                with self.assertRaises((ValueError, OSError)):
                    transfer(folder, root / "bad", restore=True)
                self.assertFalse((root / "bad").exists())

            (originals / "linked").symlink_to(originals / "later")
            for path in [["..", "Notes #1.marginpkg"], ["linked", "Notes #1.marginpkg"], ["/tmp"], ["a/b"]]:
                index.write_text(json.dumps([dict(entries[1], path=path)]))
                reject()
            index.write_text(json.dumps(entries))
            (originals / "later/Notes #1.marginpkg").write_bytes(b"bad")
            reject()

    def test_embedded_images_in_backup_and_retained_package(self):
        png = base64.b64decode("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")
        wrapped = plistlib.dumps({"$objects": ["$null", b"not a picture", png]}, fmt=plistlib.FMT_BINARY)
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            notes = root / "Notes.marginnotes"
            with sqlite3.connect(notes) as db:
                db.execute("CREATE TABLE ZMEDIA(ZMD5 TEXT, ZDATA BLOB)")
                db.executemany("INSERT INTO ZMEDIA VALUES (?,?)",
                               [("embedded", wrapped), ("unrelated", png), ("bad", b"not an image"),
                                ("other-book", png), ("loose", png)])
            db.close()
            package = io.BytesIO()
            with zipfile.ZipFile(package, "w", zipfile.ZIP_DEFLATED) as archive:
                archive.write(notes, "nested/Notes.marginnotes")
                archive.writestr("nested/files/sidecar.png", wrapped)
                archive.writestr("nested/files/not-requested.png", png)
            backup = root / "External"
            backup.mkdir()
            with sqlite3.connect(backup / "MarginNotes.sqlite") as db:
                db.execute("CREATE TABLE ZMEDIA(ZMD5 TEXT, ZDATA BLOB)")
                db.execute("INSERT INTO ZMEDIA VALUES ('external', ?)", (wrapped,))
            db.close()
            (root / "Media").mkdir()
            (root / "Media/loose.png").write_bytes(b"newer")
            (root / "Media/wrapped").write_bytes(wrapped)
            source = root / "library.sqlite"
            with sqlite3.connect(source) as db:
                db.executescript("""
                    CREATE TABLE documents(id TEXT, file_path TEXT, document_type TEXT, md5 TEXT);
                    CREATE TABLE cards(highlight_pic_hash TEXT, book_md5 TEXT, topic_id TEXT);
                    CREATE TABLE imported_packages(document_md5 TEXT, topic_ids TEXT, archive BLOB);
                    INSERT INTO cards VALUES ('embedded','book','one'), ('embedded','book','two'),
                        ('sidecar',NULL,'one'), ('external','book','one'), ('other-book','different','one'),
                        ('loose','book','one'), ('bad','book','one'), ('wrapped','book','one');
                """)
                db.execute("INSERT INTO imported_packages VALUES (?,?,?)",
                           ("book", json.dumps(["one"]), package.getvalue()))
            db.close()
            original = source.read_bytes()
            folder = root / "portable"
            self.assertEqual(transfer(source, folder, media=[backup / "MarginNotes.sqlite.files"]), 2)
            self.assertEqual(source.read_bytes(), original)
            pictures = {p.name: p.read_bytes() for p in (folder / "Media").iterdir()}
            self.assertEqual(pictures, {"embedded": png, "sidecar": png, "external": png, "loose.png": b"newer", "wrapped": png})
            second = root / "explicit"
            self.assertEqual(transfer(source, second, media=[backup / "MarginNotes.sqlite"]), 2)
            self.assertEqual((second / "Media/external").read_bytes(), png)
            (folder / "Media/embedded").unlink()
            restored = root / "restored"
            self.assertEqual(transfer(folder, restored, restore=True), 2)
            self.assertEqual((restored / "Media/embedded").read_bytes(), png)

    def test_malformed_and_ambiguous_packages_leave_image_missing(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            source = root / "library.sqlite"
            archive = io.BytesIO()
            with zipfile.ZipFile(archive, "w") as package:
                package.writestr("a.marginnotes", b"first")
                package.writestr("b.sqlite", b"second")
                package.writestr("scan.png", b"GIF89a" + bytes(12))
            with sqlite3.connect(source) as db:
                db.executescript("""
                    CREATE TABLE documents(id TEXT, file_path TEXT, document_type TEXT, md5 TEXT);
                    CREATE TABLE cards(highlight_pic_hash TEXT, book_md5 TEXT, topic_id TEXT);
                    CREATE TABLE imported_packages(document_md5 TEXT, topic_ids TEXT, archive BLOB);
                    INSERT INTO cards VALUES ('scan','book','one');
                """)
                db.executemany("INSERT INTO imported_packages VALUES ('book','[]',?)",
                               [(b"bad",), (archive.getvalue(),)])
            db.close()
            self.assertEqual(transfer(source, root / "copy"), 1)
            self.assertEqual(list((root / "copy/Media").iterdir()), [])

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
            # Mac catalogs older binary Word files as docx too. Keep these PDF-only.
            (root / "legacy.doc").write_bytes(b"legacy document")
            (root / "fixed.source_path").write_text(str(root / "legacy.doc"))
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
                   ("html", ".webarchive", ".webarchive"), ("rtf", ".RTF", ".rtf"), ("comic", ".CBZ", ".cbz"), ("docx", ".DOCX", ".docx"),
                   ("fb2", ".FB2", ".fb2"), ("fb2", ".fb2.zip", ".zfb2"), ("fb2", ".ZFB2", ".zfb2")]
        for kind, ext, canonical in formats:
            with self.subTest(kind=kind), tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp)
                identifier = "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA"
                original = root / ("Book" + ext)
                if kind == "epub":
                    with zipfile.ZipFile(original, "w") as archive:
                        archive.writestr("META-INF/container.xml", "<container/>")
                elif kind == "docx":
                    fixture = Path(__file__).resolve().parents[1] / "iOS/Tests/Fixtures/Tide survey.docx"
                    original.write_bytes(fixture.read_bytes())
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
