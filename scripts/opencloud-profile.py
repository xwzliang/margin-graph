#!/usr/bin/env python3
"""Fetch a device-specific OpenCloud connection over SSH without logging the token."""
import argparse
import json
import os
from pathlib import Path
import subprocess

REMOTE = r"""
from pathlib import Path
import hashlib, json, os, ssl, subprocess

os.chdir(Path.home() / ".local/share/opencloud")
env = dict(line.split("=", 1) for line in Path(".env").read_text().splitlines()
           if "=" in line and not line.startswith("#"))
host = env["OC_HOST"]
leaf = ssl.PEM_cert_to_DER_cert(Path("config/tls/server.crt").read_text())
user = "margin-graph"
result = subprocess.run(["docker", "compose", "exec", "-T", "opencloud", "opencloud",
                         "auth-app", "create", "--user-name", user, "--expiration", "8760h"],
                        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, check=True)
_, marker, token = result.stdout.rpartition("token:")
if not marker or not token.strip() or len(token.strip().splitlines()) != 1:
    raise SystemExit("Could not read the new OpenCloud token.")
print(json.dumps(dict(folder=f"https://{host}:9200/remote.php/dav/files/{user}/margin-graph/",
                      username=user, token=token.strip(), fingerprint=hashlib.sha256(leaf).hexdigest())))
"""


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--host", default="daily", help="SSH host with the OpenCloud Compose installation")
    parser.add_argument("--name", default="OpenCloud", help="device name for the local profile file")
    args = parser.parse_args()
    if not args.name or Path(args.name).name != args.name:
        parser.error("Choose a file name without directory separators.")
    directory = Path.home() / "Library/Application Support/MarginGraph/Connections"
    os.umask(0o077)
    directory.mkdir(mode=0o700, parents=True, exist_ok=True)
    output = directory / (args.name + ".json")
    if output.exists():
        parser.error("A profile already exists. Use a different --name to issue another token.")
    result = subprocess.run(["ssh", "-T", "--", args.host, "python3 -"], input=REMOTE,
                            stdout=subprocess.PIPE, text=True, check=True)
    try:
        profile = json.loads(result.stdout)
    except ValueError:
        parser.error("Unexpected output from SSH. Check the remote login script.")
    with output.open("x") as handle:
        json.dump(profile, handle, indent=2)
    print(f"Import this private file in MarginGraph, then delete it: {output}")


if __name__ == "__main__":
    main()
