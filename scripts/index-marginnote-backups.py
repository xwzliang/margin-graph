"""Extract only original snapshot identifiers from a copy of MarginNotes.sqlite."""

import argparse
import json
from pathlib import Path
import sqlite3


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path, help="Copy of the native MarginNote database")
    parser.add_argument("output", type=Path, help="New MarginNoteBackups.json file")
    args = parser.parse_args()
    source = sqlite3.connect(args.source.resolve().as_uri() + "?mode=ro", uri=True)
    try:
        keys = [row[0] for row in source.execute(
            "SELECT DISTINCT ZTOPICID FROM ZTOPIC WHERE ZTOPICID GLOB 'BACKUP$*' ORDER BY ZTOPICID"
        )]
    finally:
        source.close()
    with args.output.open("x", encoding="utf-8") as output:
        json.dump(keys, output)
    print(f"Indexed {len(keys)} snapshot identifiers.")


if __name__ == "__main__":
    main()
