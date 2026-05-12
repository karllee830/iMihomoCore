#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MIHOMO_REPO="${MIHOMO_REPO:-https://github.com/MetaCubeX/mihomo.git}"
MIHOMO_REF="${MIHOMO_REF:-}"
GOMOBILE_MODULE="${GOMOBILE_MODULE:-github.com/sagernet/gomobile}"
GOMOBILE_VERSION="${GOMOBILE_VERSION:-v0.1.10}"
BUILD_TAGS="${BUILD_TAGS:-with_gvisor}"
OUTPUT_DIR="${OUTPUT_DIR:-$ROOT_DIR/artifacts}"
WORK_DIR="${WORK_DIR:-$ROOT_DIR/.build/mihomo-ios}"

usage() {
	cat <<'EOF'
Usage: scripts/build-mihomo-ios.sh [options]

Options:
  --ref <ref>          mihomo tag, branch, or commit. Defaults to latest vX.Y.Z tag.
  --repo <url>         mihomo git repository URL.
  --output-dir <dir>   output directory. Defaults to ./artifacts.
  --work-dir <dir>     temporary working directory. Defaults to ./.build/mihomo-ios.
  -h, --help           show this help.

Environment:
  GOMOBILE_MODULE      gomobile module, default github.com/sagernet/gomobile.
  GOMOBILE_VERSION     gomobile version, default v0.1.10.
  BUILD_TAGS           Go build tags, default with_gvisor.
EOF
}

while [[ $# -gt 0 ]]; do
	case "$1" in
		--ref)
			MIHOMO_REF="$2"
			shift 2
			;;
		--repo)
			MIHOMO_REPO="$2"
			shift 2
			;;
		--output-dir)
			OUTPUT_DIR="$2"
			shift 2
			;;
		--work-dir)
			WORK_DIR="$2"
			shift 2
			;;
		-h|--help)
			usage
			exit 0
			;;
		*)
			echo "Unknown option: $1" >&2
			usage >&2
			exit 2
			;;
	esac
done

require_command() {
	if ! command -v "$1" >/dev/null 2>&1; then
		echo "Missing required command: $1" >&2
		exit 1
	fi
}

resolve_latest_tag() {
	local refs
	refs="$(git ls-remote --tags --refs "$MIHOMO_REPO" 'refs/tags/v*')"
	python3 -c '
import re
import sys

tags = []
for line in sys.stdin:
    ref = line.strip().split()[-1]
    tag = ref.rsplit("/", 1)[-1]
    match = re.fullmatch(r"v(\d+)\.(\d+)\.(\d+)", tag)
    if match:
        tags.append((tuple(map(int, match.groups())), tag))

if not tags:
    raise SystemExit("No semantic vX.Y.Z tags found")

print(max(tags)[1])
' <<<"$refs"
}

plist_binary_rows() {
	python3 - "$1" "$2" <<'PY'
import os
import plistlib
import sys

plist_path, root = sys.argv[1], sys.argv[2]
with open(plist_path, "rb") as file:
    plist = plistlib.load(file)

for item in plist.get("AvailableLibraries", []):
    identifier = item["LibraryIdentifier"]
    binary = os.path.join(root, identifier, item["BinaryPath"])
    print(f"{identifier}\t{binary}")
PY
}

set_framework_minimum_os() {
	local plist="$1"
	if /usr/libexec/PlistBuddy -c "Print :CFBundlePackageType" "$plist" 2>/dev/null | grep -qx "FMWK"; then
		/usr/libexec/PlistBuddy -c "Set :MinimumOSVersion 13.0" "$plist" 2>/dev/null \
			|| /usr/libexec/PlistBuddy -c "Add :MinimumOSVersion string 13.0" "$plist"
	fi
}

validate_xcframework() {
	local xcframework="$1"
	local plist="$xcframework/Info.plist"
	local device_binary=""
	local simulator_found="false"

	[[ -f "$plist" ]] || {
		echo "Missing XCFramework Info.plist: $plist" >&2
		exit 1
	}

	while IFS=$'\t' read -r identifier binary; do
		[[ -f "$binary" ]] || {
			echo "Missing binary for $identifier: $binary" >&2
			exit 1
		}
		file "$binary" | grep -q "ar archive" || {
			echo "Unexpected binary shape for $identifier: $(file "$binary")" >&2
			exit 1
		}
		if [[ "$identifier" == "ios-arm64" ]]; then
			device_binary="$binary"
		fi
		if [[ "$identifier" == "ios-arm64_x86_64-simulator" ]]; then
			simulator_found="true"
		fi
	done < <(plist_binary_rows "$plist" "$xcframework")

	[[ -n "$device_binary" ]] || {
		echo "Missing ios-arm64 library in $xcframework" >&2
		exit 1
	}
	[[ "$simulator_found" == "true" ]] || {
		echo "Missing ios-arm64_x86_64-simulator library in $xcframework" >&2
		exit 1
	}

	local thin="$WORK_DIR/Mihomo-ios-arm64.a"
	lipo "$device_binary" -thin arm64 -output "$thin"
	nm -gU "$thin" | grep -q "_MihomoStartVPN" || {
		echo "Missing expected _MihomoStartVPN symbol" >&2
		exit 1
	}
	if nm -gU "$thin" | grep -q "_MihomoMihomoStartVPN"; then
		echo "Found unexpected double-prefixed _MihomoMihomoStartVPN symbol" >&2
		exit 1
	fi
	otool -l "$thin" | grep -A3 LC_BUILD_VERSION | grep -q "platform 2" || {
		echo "ios-arm64 archive is not built for iOS platform" >&2
		exit 1
	}
}

require_command git
require_command go
require_command python3
require_command xcrun
require_command xcodebuild
require_command lipo
require_command otool
require_command nm
require_command ditto

if [[ -z "$MIHOMO_REF" ]]; then
	MIHOMO_REF="$(resolve_latest_tag)"
fi

SAFE_REF="${MIHOMO_REF//\//-}"
SRC_DIR="$WORK_DIR/mihomo"
BIN_DIR="$WORK_DIR/bin"
BUILD_XCFRAMEWORK="$WORK_DIR/Mihomo.xcframework"
OUTPUT_XCFRAMEWORK="$OUTPUT_DIR/Mihomo-$SAFE_REF.xcframework"
ZIP_PATH="$OUTPUT_DIR/Mihomo-$SAFE_REF.xcframework.zip"
METADATA_PATH="$OUTPUT_DIR/Mihomo-$SAFE_REF.metadata.json"

rm -rf "$WORK_DIR" "$OUTPUT_XCFRAMEWORK" "$ZIP_PATH" "$METADATA_PATH"
mkdir -p "$SRC_DIR" "$BIN_DIR" "$OUTPUT_DIR"

echo "==> Fetching mihomo $MIHOMO_REF from $MIHOMO_REPO"
git init "$SRC_DIR" >/dev/null
git -C "$SRC_DIR" remote add origin "$MIHOMO_REPO"
git -C "$SRC_DIR" fetch --depth 1 origin "$MIHOMO_REF"
git -C "$SRC_DIR" checkout --detach FETCH_HEAD >/dev/null
MIHOMO_COMMIT="$(git -C "$SRC_DIR" rev-parse HEAD)"
MODULE_PATH="$(cd "$SRC_DIR" && go list -m)"

echo "==> Injecting iOS mobile wrapper"
mkdir -p "$SRC_DIR/mobile"
cp "$ROOT_DIR/BuildSupport/mihomo-mobile/mihomo.go" "$SRC_DIR/mobile/mihomo.go"

echo "==> Installing gomobile $GOMOBILE_MODULE@$GOMOBILE_VERSION"
export GOBIN="$BIN_DIR"
export PATH="$BIN_DIR:$PATH"
go install "$GOMOBILE_MODULE/cmd/gomobile@$GOMOBILE_VERSION"
go install "$GOMOBILE_MODULE/cmd/gobind@$GOMOBILE_VERSION"

echo "==> Preparing Go module"
(
	cd "$SRC_DIR"
	go get "$GOMOBILE_MODULE@$GOMOBILE_VERSION" \
		"$GOMOBILE_MODULE/bind@$GOMOBILE_VERSION" \
		"$GOMOBILE_MODULE/bind/objc@$GOMOBILE_VERSION" >/dev/null
	go mod tidy
	go mod edit -require="$GOMOBILE_MODULE@$GOMOBILE_VERSION"
	go mod download "$GOMOBILE_MODULE"
)

echo "==> Building $OUTPUT_XCFRAMEWORK"
(
	cd "$SRC_DIR"
	gomobile bind \
		-v \
		-target=ios \
		-tags "$BUILD_TAGS" \
		-trimpath \
		-ldflags="-s -w -buildid=" \
		-o "$BUILD_XCFRAMEWORK" \
		"$MODULE_PATH/mobile"
)

mv "$BUILD_XCFRAMEWORK" "$OUTPUT_XCFRAMEWORK"

while IFS= read -r plist; do
	set_framework_minimum_os "$plist"
done < <(find "$OUTPUT_XCFRAMEWORK" -name Info.plist -type f)

echo "==> Validating XCFramework"
validate_xcframework "$OUTPUT_XCFRAMEWORK"

echo "==> Packaging"
ditto -c -k --sequesterRsrc --keepParent "$OUTPUT_XCFRAMEWORK" "$ZIP_PATH"
cat > "$METADATA_PATH" <<JSON
{
  "mihomo_repo": "$MIHOMO_REPO",
  "mihomo_ref": "$MIHOMO_REF",
  "mihomo_commit": "$MIHOMO_COMMIT",
  "gomobile_module": "$GOMOBILE_MODULE",
  "gomobile_version": "$GOMOBILE_VERSION",
  "build_tags": "$BUILD_TAGS",
  "xcframework": "$OUTPUT_XCFRAMEWORK",
  "zip": "$ZIP_PATH"
}
JSON

du -sh "$OUTPUT_XCFRAMEWORK" "$ZIP_PATH"
echo "Built: $OUTPUT_XCFRAMEWORK"
echo "Archive: $ZIP_PATH"
echo "Metadata: $METADATA_PATH"
