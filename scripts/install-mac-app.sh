#!/bin/bash
# Build, sign (inside-out, without --deep), version, and install MarginGraph.app
# to /Applications (or MARGINGRAPH_INSTALL_DIR). Keeps signing identity, helper
# identifier, CFBundleVersion, and LaunchServices registration consistent across
# rebuilds to minimize macOS Local Network privacy resets.
set -euo pipefail

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$repo_root"

configuration="${1:-debug}"
install_dir="${MARGINGRAPH_INSTALL_DIR:-/Applications}"
dest_app="$install_dir/MarginGraph.app"
app_id="com.broliang.MarginGraph"
helper_id="com.broliang.MarginGraph.org-sync"

if [[ ! -d "$dest_app" ]]; then
    printf 'Missing base app bundle at %s\n' "$dest_app" >&2
    exit 1
fi

bash scripts/build-mac-bundle.sh "$configuration"
bin_dir="$(swift build -c "$configuration" --show-bin-path)"

# Pick a single deterministic certificate-backed signing identity.
# If multiple valid Apple Development certs share the same CN, prefer the
# newest one (matching Xcode's default) and warn so the duplicate can be cleaned up.
signing_identity="${MARGINGRAPH_SIGNING_IDENTITY:-}"
cert_lines="$(security find-identity -v -p codesigning | grep -E '"Apple Development:|"Developer ID Application:' || true)"
cert_count="$(printf '%s\n' "$cert_lines" | sed '/^$/d' | wc -l | tr -d ' ')"

if [[ -z "$signing_identity" ]]; then
    if [[ "$cert_count" -eq 0 ]]; then
        printf 'No Apple Development or Developer ID Application signing identity found.\n' >&2
        printf 'Install a signing certificate or set MARGINGRAPH_SIGNING_IDENTITY.\n' >&2
        exit 1
    fi
    signing_identity="$(python3 - <<'PY'
import re, subprocess, sys
from datetime import datetime

out = subprocess.check_output(["security", "find-identity", "-v", "-p", "codesigning"], text=True)
identities = []
for line in out.splitlines():
    m = re.search(r'\b([0-9A-F]{40})\b\s+"((?:Apple Development|Developer ID Application):[^"]+)"', line)
    if not m:
        continue
    sha1, name = m.group(1), m.group(2)
    # Match certificate SHA-1 via keychain dump to compare expiry dates reliably.
    dump = subprocess.check_output(["security", "find-certificate", "-a", "-Z", "-c", name, "-p"], text=True)
    blocks = dump.split("SHA-1 hash: ")
    not_after = datetime.min
    for block in blocks[1:]:
        h = block.splitlines()[0].strip().upper()
        if h != sha1:
            continue
        pem_start = block.find("-----BEGIN CERTIFICATE-----")
        if pem_start == -1:
            continue
        pem = block[pem_start:]
        end_out = subprocess.check_output(
            ["openssl", "x509", "-noout", "-enddate"],
            input=pem,
            text=True,
        ).strip()
        # notAfter=Sep 18 03:59:51 2027 GMT
        date_str = end_out.split("=", 1)[1].strip()
        not_after = datetime.strptime(date_str, "%b %d %H:%M:%S %Y %Z")
        break
    identities.append((not_after, sha1, name))

if not identities:
    sys.exit(1)
identities.sort(key=lambda item: (item[0], item[1]), reverse=True)
print(identities[0][1])
PY
)"
fi

if [[ "$cert_count" -gt 1 && -z "${MARGINGRAPH_SIGNING_IDENTITY:-}" ]]; then
    printf 'Warning: %s valid signing certificates found; using %s. Consider removing older duplicate certificates in Keychain Access.\n' \
        "$cert_count" "$signing_identity" >&2
fi

build_number="$(git rev-list --count HEAD)"
revision="$(git rev-parse --short HEAD)"

stage_dir="$(mktemp -d "${TMPDIR:-/tmp}/mg-install.XXXXXX")"
stage_app="$stage_dir/MarginGraph.app"
prev_app="$install_dir/.MarginGraph.app.prev.$$"
cleanup() {
    rm -rf "$stage_dir"
}
trap cleanup EXIT

cp -R "$dest_app" "$stage_app"
cp "$bin_dir/MarginGraphApp" "$stage_app/Contents/MacOS/MarginGraphApp"
cp "$bin_dir/margingraph-org-sync" "$stage_app/Contents/MacOS/margingraph-org-sync"
rm -rf "$stage_app/Contents/Resources/MarginGraph_MarginGraphCore.bundle" \
       "$stage_app/Contents/Resources/SwiftMath_SwiftMath.bundle"
ditto "$bin_dir/MarginGraph_MarginGraphCore.bundle" \
      "$stage_app/Contents/Resources/MarginGraph_MarginGraphCore.bundle"
ditto "$bin_dir/SwiftMath_SwiftMath.bundle" \
      "$stage_app/Contents/Resources/SwiftMath_SwiftMath.bundle"
if [[ ! -s "$stage_app/Contents/Resources/MarginGraph.icns" ]]; then
    swift scripts/make-mac-icon.swift "$stage_app/Contents/Resources/MarginGraph.icns"
fi

# Bump bundle version & git revision so LaunchServices and Local Network privacy
# never see identical metadata paired with a replaced Mach-O UUID/CDHash.
plist="$stage_app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $app_id" "$plist" 2>/dev/null \
    || /usr/libexec/PlistBuddy -c "Add :CFBundleIdentifier string $app_id" "$plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $build_number" "$plist" 2>/dev/null \
    || /usr/libexec/PlistBuddy -c "Add :CFBundleVersion string $build_number" "$plist"
/usr/libexec/PlistBuddy -c "Set :MarginGraphRevision $revision" "$plist" 2>/dev/null \
    || /usr/libexec/PlistBuddy -c "Add :MarginGraphRevision string $revision" "$plist"
/usr/libexec/PlistBuddy -c "Print :NSLocalNetworkUsageDescription" "$plist" >/dev/null 2>&1 \
    || /usr/libexec/PlistBuddy -c "Add :NSLocalNetworkUsageDescription string Connect to your OpenCloud server to sync selected books and notebooks." "$plist"

# Sign inside-out without --deep so the nested helper keeps its own identifier
# instead of inheriting the main app's bundle identifier.
codesign --force --sign "$signing_identity" --identifier "$helper_id" --timestamp=none \
    "$stage_app/Contents/MacOS/margingraph-org-sync"
codesign --verify --strict "$stage_app/Contents/MacOS/margingraph-org-sync"

codesign --force --sign "$signing_identity" --identifier "$app_id" --timestamp=none "$stage_app"
codesign --verify --strict --deep "$stage_app"

# Quit any running instance before swapping the bundle.
osascript -e "tell application id \"$app_id\" to quit" >/dev/null 2>&1 || true
for _ in 1 2 3 4 5 6; do
    pgrep -f "$dest_app/Contents/MacOS/MarginGraphApp" >/dev/null || break
    sleep 0.5
done

mv "$dest_app" "$prev_app"
mv "$stage_app" "$dest_app"
rm -rf "$prev_app"

lsregister="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
if [[ -x "$lsregister" ]]; then
    "$lsregister" -f "$dest_app"
fi

codesign --verify --strict --deep "$dest_app"
printf 'Installed %s (build %s, rev %s, cert %s)\n' "$dest_app" "$build_number" "$revision" "$signing_identity"
codesign -d -r- "$dest_app" 2>&1
