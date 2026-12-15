#!/usr/bin/env python3
"""Copy a trusted MarginGraph library between Mac and Files without editing the original."""

import argparse
from contextlib import closing, contextmanager
from pathlib import Path
import hashlib
import json
import plistlib
import re
import shutil
import sqlite3
import stat
import tempfile
import uuid
import zipfile
import zlib


def regular(path):
    if path.is_symlink():
        raise ValueError(f"Refusing symbolic link: {path}")
    return path.is_file()


def image_names(key):
    if Path(key).name != key or key in (".", "..") or "\x00" in key:
        raise ValueError("Invalid card image name")
    return [key] + [f"{key}.{ext}" for ext in ("png", "heic", "jpg", "jpeg", "gif", "webp")]


# A backup can contain whole books and videos. Only materialize one matching
# picture at a time, never the complete ZMEDIA table or retained ZIP blob.
MAX_PICTURE = 64 * 1024 * 1024


def picture(data):
    if data.startswith(b"bplist"):
        try:
            objects = plistlib.loads(data).get("$objects", [])
        except (ValueError, AttributeError, plistlib.InvalidFileException, OverflowError):
            return None
        if not isinstance(objects, list):
            return None
    else:
        objects = [data]
    for item in objects:
        if not isinstance(item, bytes) or len(item) < 12:
            continue
        if (item.startswith((b"\x89PNG\r\n\x1a\n", b"\xff\xd8\xff", b"GIF87a", b"GIF89a", b"II*\0", b"MM\0*"))
                or item.startswith(b"RIFF") and item[8:12] == b"WEBP"
                or item[4:8] == b"ftyp" and item[8:12] in (b"heic", b"heix", b"mif1", b"avif", b"hevc", b"msf1")):
            return item
    return None


def embedded_images(db, keys):
    try:
        # ZMD5 is not indexed in some backups. Scan the keys once.
        for row, key in db.execute("SELECT rowid,ZMD5 FROM ZMEDIA WHERE length(ZDATA) BETWEEN 1 AND ?",
                                   (MAX_PICTURE,)):
            if key in keys:
                raw, = db.execute("SELECT ZDATA FROM ZMEDIA WHERE rowid=?", (row,)).fetchone()
                if isinstance(raw, bytes) and (image := picture(raw)):
                    yield key, image
    except sqlite3.DatabaseError:
        # Older notes databases can omit ZMEDIA entirely.
        return


@contextmanager
def retained_package(db, row, tmp):
    # zipfile only needs random access to the central directory and the
    # selected entries. Skip staging all the books on Python 3.11 and up.
    if hasattr(db, "blobopen"):
        with db.blobopen("imported_packages", "archive", row, readonly=True) as blob:
            class Reader:
                read, tell = blob.read, blob.tell

                def seek(self, offset, whence=0):
                    try:
                        blob.seek(offset, whence)
                    except (ValueError, OverflowError) as exc:
                        raise zipfile.BadZipFile("Invalid retained archive offset") from exc
                    return blob.tell()

                def seekable(self):
                    return True
            yield Reader()
    else:
        # System Python on older Macs lacks the incremental BLOB API.
        with tempfile.TemporaryFile(dir=tmp) as target:
            length, = db.execute("SELECT length(archive) FROM imported_packages WHERE rowid=?", (row,)).fetchone()
            if not length or length + 64_000_000 > shutil.disk_usage(tmp).free:
                raise zipfile.BadZipFile("Cannot stage retained package")
            while True:
                chunk, = db.execute("SELECT substr(archive,?,1048576) FROM imported_packages WHERE rowid=?",
                                    (target.tell() + 1, row)).fetchone()
                if not chunk:
                    break
                target.write(chunk)
            yield target


def retained_images(db, row, keys):
    with tempfile.TemporaryDirectory() as tmp, retained_package(db, row, tmp) as package:
        with zipfile.ZipFile(package) as archive:
            notes = []
            files = {}
            for entry in archive.infolist():
                parts = entry.filename.split("/")
                if entry.is_dir() or "__MACOSX" in parts or parts[-1].startswith("._"):
                    continue
                if stat.S_ISLNK(entry.external_attr >> 16) or "\\" in entry.filename or any(
                        part in ("", ".", "..") for part in parts):
                    return
                if entry.filename.lower().endswith((".sqlite", ".marginnotes")):
                    notes.append(entry)
                files.setdefault(parts[-1], []).append(entry)
            if len(notes) != 1 or notes[0].file_size + 64_000_000 > shutil.disk_usage(tmp).free:
                return
            # Never use an archive path as the output filename.
            path = Path(tmp) / "notes.sqlite"
            with archive.open(notes[0]) as src, path.open("wb") as dest:
                shutil.copyfileobj(src, dest)
            with closing(sqlite3.connect(path.as_uri() + "?mode=ro", uri=True)) as source:
                source.execute("PRAGMA trusted_schema=OFF")
                yield from embedded_images(source, keys)
            for key in sorted(keys):
                matches = [entry for name in image_names(key) for entry in files.get(name, [])]
                if len(matches) == 1 and matches[0].file_size <= MAX_PICTURE:
                    if image := picture(archive.read(matches[0])):
                        yield key, image


def recover_images(db, pending, output, backups):
    def save(images):
        for key, image in images:
            if key in pending:
                with (output / key).open("xb") as dest:
                    dest.write(image)
                pending.remove(key)

    if not pending:
        return
    save(embedded_images(db, pending))
    for path in dict.fromkeys(backups):
        if pending and regular(path):
            with closing(sqlite3.connect(path.as_uri() + "?mode=ro", uri=True)) as source:
                source.execute("PRAGMA trusted_schema=OFF")
                save(embedded_images(source, pending))
    if not pending or not db.execute("SELECT 1 FROM sqlite_master WHERE type='table' AND name='imported_packages'").fetchone():
        return
    books, topics = {}, {}
    for key, book, topic in db.execute("SELECT highlight_pic_hash,book_md5,topic_id FROM cards WHERE highlight_pic_hash IS NOT NULL"):
        if key in pending:
            if book is not None:
                books.setdefault(book, set()).add(key)
            else:
                topics.setdefault(topic, set()).add(key)
    for row, book, raw in db.execute("SELECT rowid,document_md5,topic_ids FROM imported_packages"):
        keys = set(books.get(book, ()))
        try:
            ids = json.loads(raw or "[]")
            if isinstance(ids, list):
                for topic in ids:
                    if isinstance(topic, str):
                        keys.update(topics.get(topic, ()))
        except ValueError:
            pass
        keys.intersection_update(pending)
        if keys:
            try:
                save(retained_images(db, row, keys))
            except (zipfile.BadZipFile, NotImplementedError, RuntimeError, sqlite3.DatabaseError, EOFError, zlib.error):
                # Preserve the original archive and report unresolved keys below.
                continue


def rendered_book(path, digest, directories):
    # Desktop catalogs can retain the original format even when file_path
    # already names a PDF. Use only the active rendering, never a layout variant.
    candidates = [path] if path.suffix.lower() == ".pdf" else []
    if re.fullmatch(r"[a-fA-F0-9]{32}", digest or ""):
        names = dict.fromkeys([digest, digest.lower(), digest.upper()])
        for directory in directories:
            if directory.is_symlink():
                continue
            candidates.extend(directory / (name + ".pdf") for name in names)
    for candidate in candidates:
        if regular(candidate):
            with candidate.open("rb") as stream:
                if b"%PDF-" in stream.read(1024):
                    return candidate
    return None


BOOK_SUFFIXES = {"epub": (".epub",), "markdown": (".md", ".markdown"), "text": (".txt", ".text"),
                 "html": (".html", ".htm", ".xhtml", ".webarchive"), "rtf": (".rtf",),
                 "comic": (".cbz",), "fb2": (".fb2", ".zfb2", ".fb2.zip"),
                 # Mac also catalogs legacy .doc as docx. Only OOXML can reflow on mobile.
                 "docx": (".docx",)}


def book_original(catalog, rendered, kind):
    # Preserve the active PDF on both platforms. A Mac .source_path next
    # to the restored PDF would trigger automatic repagination on open.
    suffixes = BOOK_SUFFIXES[kind]
    candidates = [catalog, *(rendered.with_suffix(ext) for ext in suffixes)]
    sidecar = rendered.with_suffix(".source_path")
    if regular(sidecar):
        original = Path(sidecar.read_text(encoding="utf-8").strip())
        if original.is_absolute():
            candidates.append(original)
    for candidate in candidates:
        if not candidate.name.lower().endswith(suffixes) or not regular(candidate):
            continue
        if kind != "epub":
            return candidate
        if zipfile.is_zipfile(candidate):
            with zipfile.ZipFile(candidate) as archive:
                if "META-INF/container.xml" in archive.namelist():
                    return candidate
    return None


def take_history(copy):
    """Rebuild only reachable history in the destination's path namespace."""
    tables = {row[0] for row in copy.execute("SELECT name FROM sqlite_master WHERE type='table'")}
    back, forward = {}, {}
    if "pdf_replacement_history" in tables:
        back.update(copy.execute("SELECT replacement_path,previous_path FROM pdf_replacement_history"))
        copy.execute("DELETE FROM pdf_replacement_history")
    if "pdf_replacement_redo" in tables:
        for digest, old, new in copy.execute(
                "SELECT document_md5,previous_path,replacement_path FROM pdf_replacement_redo"):
            forward[digest, old] = new
        copy.execute("DELETE FROM pdf_replacement_redo")
    return back, forward


def copy_history(copy, history, source, output, identifier, digest, raw, active, restore):
    back, forward = history
    prefix = str(uuid.UUID(identifier)).upper()
    portable = prefix + ".pdf"
    valid = re.compile(re.escape(prefix) + r"(?:-[0-9A-F]{8}(?:-[0-9A-F]{4}){3}-[0-9A-F]{12})?\.pdf")
    start = (raw if valid.fullmatch(raw) else portable) if restore else raw
    if start not in back and (digest, start) not in forward:
        return 0
    if restore:
        active.with_suffix(".pdf.md5").write_text(digest, encoding="utf-8")
    else:
        copy.execute("UPDATE documents SET file_path=? WHERE id=?", (portable, identifier))
    missing = 0
    visited = {start}
    for undo in (True, False):
        key = start
        current = str(active) if restore else portable
        while (other := back.get(key) if undo else forward.get((digest, key))) is not None:
            if other in visited:
                raise ValueError("Cycle in PDF version history")
            visited.add(other)
            if restore:
                if not valid.fullmatch(other):
                    raise ValueError("Invalid portable PDF version name")
                original = source / "Versions" / other
                target = output / ".MarginGraphPDFReplacements" / str(uuid.uuid4()) / "Version.pdf"
                mapped = str(target)
            else:
                original = source.parent / other
                mapped = prefix + "-" + str(uuid.uuid4()).upper() + ".pdf"
                target = output / "Versions" / mapped
            if not regular(original):
                print(f"Missing PDF version for {identifier}")
                missing += 1
                break
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(original, target)
            if restore:
                target.with_suffix(".pdf.md5").write_text(digest, encoding="utf-8")
            if undo:
                copy.execute("INSERT INTO pdf_replacement_history(replacement_path,previous_path) VALUES(?,?)",
                             (current, mapped))
            else:
                copy.execute("INSERT INTO pdf_replacement_redo(document_md5,previous_path,replacement_path) VALUES(?,?,?)",
                             (digest, current, mapped))
            key, current = other, mapped
    return missing


def copy_originals(root, output):
    """Carry only the mobile imports listed in the transfer, never sibling files."""
    index = root / "Originals.json"
    originals = root / "Original"
    if not regular(index) or index.stat().st_size > 4 * 1024 * 1024:
        raise ValueError("Expected a mobile Originals.json file")
    manifest = index.read_bytes()
    entries = json.loads(manifest)
    if not isinstance(entries, list) or not entries or originals.is_symlink() or not originals.is_dir():
        raise ValueError("Invalid original import list or directory")
    for entry in entries:
        path = entry.get("path") if isinstance(entry, dict) else None
        if not isinstance(path, list) or len(path) not in (1, 2) or any(
                not isinstance(p, str) or not p or p.startswith(".") or "/" in p or "\\" in p or "\x00" in p
                for p in path):
            raise ValueError("Invalid original import name")
        source = originals.joinpath(*path)
        if source.parent.is_symlink() or not regular(source):
            raise ValueError("Invalid original import file")
        target = (output / "Original").joinpath(*path)
        target.parent.mkdir(parents=True, exist_ok=True)
        digest = hashlib.sha256()
        with source.open("rb") as src, target.open("xb") as dest:
            while chunk := src.read(1024 * 1024):
                digest.update(chunk)
                dest.write(chunk)
        if digest.hexdigest() != entry.get("sha256"):
            raise ValueError("Original MarginNote file has changed")
    (output / "Originals.json").write_bytes(manifest)


def transfer(source, output, *, restore=False, media=(), documents=(), include_originals=False):
    source = source.resolve(strict=True)
    output = output.absolute()
    database = source / "MarginGraph.sqlite" if restore else source
    if not regular(database):
        raise ValueError("Expected a MarginGraph SQLite database")
    backups = []
    if restore:
        for directory in ("Sources", "Media", "Versions"):
            if (source / directory).is_symlink():
                raise ValueError("Transfer directories cannot be symbolic links")
        media = [source / "Media"]
    else:
        documents = [*documents, database.parent / "Documents",
                     Path.home() / "Library/Application Support/MarginGraph/Documents"]
        roots = []
        for path in media:
            if path.suffix.lower() in (".sqlite", ".marginnotes") and not path.is_dir():
                backups.append(path.absolute())
                path = path.with_name(path.name + ".files")
            elif path.name == "MarginNotes.sqlite.files":
                backups.append(path.absolute().with_suffix(""))
            roots.append(path)
        backups.append(database.parent / "MarginNotes.sqlite")
        media = [*roots, database.parent / "Media", database.parent / "MarginNotes.sqlite.files",
                 Path.home() / "Library/Application Support/MarginGraph/media"]

    # Refuse existing destinations, including empty folders. Only clean our own new copy.
    output.mkdir()
    missing = 0
    try:
        (output / "Sources").mkdir()
        (output / "Media").mkdir()
        if include_originals or (restore and (source / "Originals.json").exists()):
            copy_originals(database.parent, output)
        with closing(sqlite3.connect(database.as_uri() + "?mode=ro", uri=True)) as original, \
                closing(sqlite3.connect(output / "MarginGraph.sqlite")) as copy:
            original.backup(copy)
            copy.execute("PRAGMA journal_mode=DELETE")
            copy.execute("PRAGMA trusted_schema=OFF")
            books = copy.execute("SELECT id, file_path, document_type, md5 FROM documents").fetchall()
            history = take_history(copy)
            for identifier, raw, kind, digest in books:
                path = Path(raw or "")
                ext = path.suffix if kind in ("audio", "video") else ".pdf"
                name = str(uuid.UUID(identifier)).upper() + ext
                if restore:
                    path = source / "Sources" / name
                elif not path.is_absolute():
                    path = database.parent / path
                catalog = path
                if not restore and kind not in ("pdf", "audio", "video"):
                    path = rendered_book(path, digest, documents)
                if path is None or not regular(path):
                    print(f"Missing or unsupported source: {identifier}")
                    missing += 1
                    continue
                target = output / "Sources" / name
                shutil.copyfile(path, target)
                if kind in BOOK_SUFFIXES:
                    # Never follow a path supplied by a transfer on restore.
                    suffix = BOOK_SUFFIXES[kind][0]
                    if restore:
                        original = path.with_suffix(suffix)
                        if kind == "html":
                            original = next((path.with_suffix(ext) for ext in BOOK_SUFFIXES[kind]
                                             if regular(path.with_suffix(ext))), original)
                        if kind == "fb2" and regular(path.with_suffix(".zfb2")):
                            original = path.with_suffix(".zfb2")
                    else:
                        original = book_original(catalog, path, kind)
                    if original is not None and regular(original):
                        if kind == "html":
                            suffix = original.suffix.lower()
                        if kind == "fb2" and original.name.lower().endswith((".zfb2", ".fb2.zip")):
                            suffix = ".zfb2"
                        shutil.copyfile(original, target.with_suffix(suffix))
                if kind not in ("audio", "video"):
                    missing += copy_history(copy, history, source, output, identifier, digest, raw or "", target, restore)
                if restore:
                    copy.execute("UPDATE documents SET file_path=? WHERE id=?", (str(target), identifier))

            pending = set()
            for (key,) in copy.execute("SELECT DISTINCT highlight_pic_hash FROM cards WHERE highlight_pic_hash != ''"):
                candidates = (root / name for root in media for name in image_names(key))
                image = next((p for p in candidates if regular(p)), None)
                if image is None:
                    pending.add(key)
                else:
                    target = output / "Media" / image.name
                    # Some .files sidecars use the same keyed wrapper as ZMEDIA.
                    with image.open("rb") as stream:
                        if stream.read(6) == b"bplist":
                            if image.stat().st_size <= MAX_PICTURE and (decoded := picture(image.read_bytes())):
                                target.write_bytes(decoded)
                            else:
                                pending.add(key)
                        else:
                            stream.seek(0)
                            with target.open("wb") as dest:
                                shutil.copyfileobj(stream, dest)
            recover_images(copy, pending, output / "Media", backups)
            for key in sorted(pending):
                print(f"Missing card image: {key}")
            missing += len(pending)
            copy.commit()
    except BaseException:
        shutil.rmtree(output)
        raise
    return missing


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=["pack", "restore"])
    parser.add_argument("source", type=Path, help="Mac database to pack or transfer folder to restore")
    parser.add_argument("output", type=Path, help="New folder, which must not already exist")
    parser.add_argument("--media", action="append", type=Path, default=[],
                        help="Card image directory or MarginNote database when packing, repeat as needed")
    parser.add_argument("--documents", action="append", type=Path, default=[],
                        help="Additional Mac converted PDF directory when packing, repeat as needed")
    parser.add_argument("--include-originals", action="store_true",
                        help="Repack original mobile imports listed in Originals.json, including older private notes")
    args = parser.parse_args()
    try:
        missing = transfer(args.source, args.output, restore=args.action == "restore",
                           media=args.media, documents=args.documents, include_originals=args.include_originals)
    except (OSError, ValueError, sqlite3.Error) as error:
        parser.error(str(error))
    print(f"Created {args.output}. Unavailable sources or images: {missing}")
