#!/usr/bin/env python3
"""Copy a trusted MarginGraph library between Mac and Files without editing the original."""

import argparse
from contextlib import closing
from pathlib import Path
import shutil
import sqlite3
import uuid


def regular(path):
    if path.is_symlink():
        raise ValueError(f"Refusing symbolic link: {path}")
    return path.is_file()


def image_names(key):
    if Path(key).name != key or key in (".", ".."):
        raise ValueError("Invalid card image name")
    return [key] + [f"{key}.{ext}" for ext in ("png", "heic", "jpg", "jpeg", "gif", "webp")]


def transfer(source, output, *, restore=False, media=()):
    source = source.resolve(strict=True)
    output = output.absolute()
    database = source / "MarginGraph.sqlite" if restore else source
    if not regular(database):
        raise ValueError("Expected a MarginGraph SQLite database")
    if restore:
        for directory in ("Sources", "Media"):
            if (source / directory).is_symlink():
                raise ValueError("Transfer directories cannot be symbolic links")
        media = [source / "Media"]
    else:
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
            books = copy.execute("SELECT id, file_path, document_type FROM documents").fetchall()
            for identifier, raw, kind in books:
                path = Path(raw or "")
                ext = path.suffix if kind in ("audio", "video") else ".pdf"
                name = str(uuid.UUID(identifier)).upper() + ext
                if restore:
                    path = source / "Sources" / name
                elif not path.is_absolute():
                    path = database.parent / path
                if not regular(path) or (not restore and kind not in ("pdf", "audio", "video")):
                    print(f"Missing or unsupported source: {identifier}")
                    missing += 1
                    continue
                target = output / "Sources" / name
                shutil.copyfile(path, target)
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
    args = parser.parse_args()
    try:
        missing = transfer(args.source, args.output, restore=args.action == "restore", media=args.media)
    except (OSError, ValueError, sqlite3.Error) as error:
        parser.error(str(error))
    print(f"Created {args.output}. Unavailable sources or images: {missing}")
