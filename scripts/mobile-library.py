#!/usr/bin/env python3
"""Copy a trusted MarginGraph library between Mac and Files without editing the original."""

import argparse
from contextlib import closing
from pathlib import Path
import re
import shutil
import sqlite3
import uuid
import zipfile


def regular(path):
    if path.is_symlink():
        raise ValueError(f"Refusing symbolic link: {path}")
    return path.is_file()


def image_names(key):
    if Path(key).name != key or key in (".", ".."):
        raise ValueError("Invalid card image name")
    return [key] + [f"{key}.{ext}" for ext in ("png", "heic", "jpg", "jpeg", "gif", "webp")]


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
                 "html": (".html", ".htm", ".xhtml", ".webarchive"), "rtf": (".rtf",), "comic": (".cbz",), "fb2": (".fb2", ".zfb2", ".fb2.zip")}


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


def transfer(source, output, *, restore=False, media=(), documents=()):
    source = source.resolve(strict=True)
    output = output.absolute()
    database = source / "MarginGraph.sqlite" if restore else source
    if not regular(database):
        raise ValueError("Expected a MarginGraph SQLite database")
    if restore:
        for directory in ("Sources", "Media", "Versions"):
            if (source / directory).is_symlink():
                raise ValueError("Transfer directories cannot be symbolic links")
        media = [source / "Media"]
    else:
        documents = [*documents, database.parent / "Documents",
                     Path.home() / "Library/Application Support/MarginGraph/Documents"]
        media = [*media, database.parent / "Media",
                 Path.home() / "Library/Application Support/MarginGraph/media"]

    # Refuse existing destinations, including empty folders. Only clean our own new copy.
    output.mkdir()
    missing = 0
    try:
        (output / "Sources").mkdir()
        (output / "Media").mkdir()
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

            for (key,) in copy.execute("SELECT DISTINCT highlight_pic_hash FROM cards WHERE highlight_pic_hash != ''"):
                candidates = (root / name for root in media for name in image_names(key))
                image = next((p for p in candidates if regular(p)), None)
                if image is None:
                    print(f"Missing card image: {key}")
                    missing += 1
                else:
                    shutil.copyfile(image, output / "Media" / image.name)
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
                        help="Additional card image directory when packing, repeat as needed")
    parser.add_argument("--documents", action="append", type=Path, default=[],
                        help="Additional Mac converted PDF directory when packing, repeat as needed")
    args = parser.parse_args()
    try:
        missing = transfer(args.source, args.output, restore=args.action == "restore",
                           media=args.media, documents=args.documents)
    except (OSError, ValueError, sqlite3.Error) as error:
        parser.error(str(error))
    print(f"Created {args.output}. Unavailable sources or images: {missing}")
