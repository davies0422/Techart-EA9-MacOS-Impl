#!/usr/bin/env bash
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(git -C "$here" rev-parse --show-toplevel)"

app_name="Community EA9 Firmware Updater v2.5.0"
release_url="https://github.com/weiziqian/E-mount-impl-on-Techart-EA9/releases/download/v2.5.0/Community.EA9.Firmware.Updater.v2.5.0.exe"

fw_dir="$here/firmware"
out_dir="$here/out"
cached_exe="$fw_dir/Community.EA9.Firmware.Updater.v2.5.0.exe"
app_dir="$out_dir/${app_name}.app"
dmg_path="$out_dir/${app_name}.dmg"

exe_path=""
firmware_path=""
dmg_stage=""
tmp_download=""

cleanup() {
    if [[ -n "$dmg_stage" && -d "$dmg_stage" ]]; then
        rm -rf "$dmg_stage"
    fi
    if [[ -n "$tmp_download" && -f "$tmp_download" ]]; then
        rm -f "$tmp_download"
    fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

usage() {
    cat <<EOF
Usage: $(basename "$0") [--exe PATH | --firmware PATH]

Build, test, verify, and package '${app_name}.app' and '.dmg'.

Options:
  --exe PATH       Extract and verify v2.5.0 firmware from a local Windows updater .exe
  --firmware PATH  Use a custom raw firmware .bin image (skips pinned .exe SHA-256 check)
  -h, --help       Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --exe)
            [[ $# -ge 2 && -n "$2" ]] || { echo "ERROR: --exe requires a non-empty path argument" >&2; exit 2; }
            exe_path="$2"
            shift 2
            ;;
        --exe=*)
            exe_path="${1#*=}"
            [[ -n "$exe_path" ]] || { echo "ERROR: --exe requires a non-empty path argument" >&2; exit 2; }
            shift
            ;;
        --firmware)
            [[ $# -ge 2 && -n "$2" ]] || { echo "ERROR: --firmware requires a non-empty path argument" >&2; exit 2; }
            firmware_path="$2"
            shift 2
            ;;
        --firmware=*)
            firmware_path="${1#*=}"
            [[ -n "$firmware_path" ]] || { echo "ERROR: --firmware requires a non-empty path argument" >&2; exit 2; }
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "ERROR: Unknown argument: $1" >&2
            usage >&2
            exit 2
            ;;
    esac
done

if [[ -n "$exe_path" && -n "$firmware_path" ]]; then
    echo "ERROR: --exe and --firmware are mutually exclusive" >&2
    exit 2
fi

mkdir -p "$fw_dir" "$out_dir"

echo "==> [1/7] Preparing v2.5.0 firmware image"
if [[ -n "$firmware_path" ]]; then
    if [[ ! -f "$firmware_path" ]]; then
        echo "ERROR: Firmware file not found: $firmware_path" >&2
        exit 1
    fi
    python3 "$here/scripts/extract_fw.py" --firmware "$firmware_path" --out "$fw_dir/ea9.bin"
else
    if [[ -z "$exe_path" ]]; then
        if [[ -f "$cached_exe" ]]; then
            echo "Using cached release executable: $cached_exe"
            exe_path="$cached_exe"
        else
            echo "Downloading official v2.5.0 Windows updater to $cached_exe ..."
            tmp_download="${cached_exe}.download.$$"
            if ! curl -fL "$release_url" -o "$tmp_download"; then
                rm -f "$tmp_download"
                cat >&2 <<EOF
ERROR: Failed to download official v2.5.0 release executable from:
  $release_url

If you are offline, either:
  1. Place Community.EA9.Firmware.Updater.v2.5.0.exe at:
       $cached_exe
  2. Pass a local copy with:
       $0 --exe /path/to/Community.EA9.Firmware.Updater.v2.5.0.exe
  3. Or pass a custom raw firmware image with:
       $0 --firmware /path/to/ea9.bin
EOF
                exit 1
            fi
            mv "$tmp_download" "$cached_exe"
            tmp_download=""
            exe_path="$cached_exe"
        fi
    elif [[ ! -f "$exe_path" ]]; then
        echo "ERROR: Updater executable not found: $exe_path" >&2
        exit 1
    fi
    python3 "$here/scripts/extract_fw.py" --exe "$exe_path" --out "$fw_dir/ea9.bin"
fi

echo "==> [2/7] Extracting v2.5.0 release notes and hardware version image"
git -C "$repo_root" show "v2.5.0:tools/win_updater/changelog.txt" > "$fw_dir/changelog.txt"
git -C "$repo_root" show "v2.5.0:tools/win_updater/changelog.zh.txt" > "$fw_dir/changelog.zh.txt"
git -C "$repo_root" show "v2.5.0:tools/win_updater/assets/hw_version.jpg" > "$fw_dir/hw_version.jpg"

python3 - "$fw_dir/changelog.txt" "$fw_dir/changelog.zh.txt" "$fw_dir/hw_version.jpg" <<'PY'
import pathlib
import sys

for path_str in sys.argv[1:3]:
    p = pathlib.Path(path_str)
    text = p.read_text(encoding="utf-8")
    if not text.strip():
        raise SystemExit(f"ERROR: Empty release notes file: {p}")

jpg = pathlib.Path(sys.argv[3]).read_bytes()
if len(jpg) < 4 or not jpg.startswith(b"\xff\xd8"):
    raise SystemExit(f"ERROR: Invalid JPEG image: {sys.argv[3]}")

print(f"Verified UTF-8 changelogs and hw_version.jpg ({len(jpg)} bytes)")
PY

echo "==> [3/7] Running Python and Swift unit tests"
python3 -B -m unittest "$here/scripts/test_extract_fw.py" -v
swift test --package-path "$here"

echo "==> [4/7] Building release binary"
swift build --package-path "$here" -c release
bin_dir="$(swift build --package-path "$here" -c release --show-bin-path)"
bin_path="$bin_dir/EA9Updater"
if [[ ! -x "$bin_path" ]]; then
    echo "ERROR: Expected release binary not found at $bin_path" >&2
    exit 1
fi
echo "Built binary: $bin_path"

echo "==> [5/7] Running cross-tool v2.5.0 cfgblock.py parity check"
python3 "$here/scripts/verify_parity.py" --binary "$bin_path" --firmware "$fw_dir/ea9.bin"

echo "==> [6/7] Assembling and ad-hoc signing .app bundle"
rm -rf "$app_dir"
mkdir -p "$app_dir/Contents/MacOS" "$app_dir/Contents/Resources"

cp "$bin_path" "$app_dir/Contents/MacOS/EA9Updater"
chmod +x "$app_dir/Contents/MacOS/EA9Updater"

cp "$fw_dir/ea9.bin" "$app_dir/Contents/Resources/firmware.bin"
cp "$fw_dir/changelog.txt" "$app_dir/Contents/Resources/changelog.txt"
cp "$fw_dir/changelog.zh.txt" "$app_dir/Contents/Resources/changelog.zh.txt"
cp "$fw_dir/hw_version.jpg" "$app_dir/Contents/Resources/hw_version.jpg"

cat > "$app_dir/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleDisplayName</key>
    <string>Community EA9 Firmware Updater v2.5.0</string>
    <key>CFBundleExecutable</key>
    <string>EA9Updater</string>
    <key>CFBundleIdentifier</key>
    <string>com.community.ea9updater</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Community EA9 Firmware Updater v2.5.0</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>2.5.0</string>
    <key>CFBundleVersion</key>
    <string>2.5.0</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
PLIST

plutil -lint "$app_dir/Contents/Info.plist"
xattr -cr "$app_dir" 2>/dev/null || true
codesign --force --deep --sign - "$app_dir"
codesign --verify --deep --strict "$app_dir"

echo "==> [7/7] Creating compressed .dmg"
dmg_stage="$(mktemp -d)"
ditto "$app_dir" "$dmg_stage/${app_name}.app"
ln -s /Applications "$dmg_stage/Applications"
if [[ ! -f "$here/assets/README.txt" ]]; then
    echo "ERROR: Required DMG README not found at $here/assets/README.txt" >&2
    exit 1
fi
cp "$here/assets/README.txt" "$dmg_stage/README.txt"

rm -f "$dmg_path"
hdiutil create \
    -volname "$app_name" \
    -srcfolder "$dmg_stage" \
    -ov \
    -format UDZO \
    "$dmg_path"
hdiutil verify "$dmg_path"

echo ""
echo "Build complete:"
echo "  App: $app_dir"
echo "  DMG: $dmg_path"
