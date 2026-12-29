#!/usr/bin/env bash
# Build an unsigned MyDouyin iOS .ipa suitable for sideloading via TrollStore,
# SideStore, AltStore, or Sideloadly.
#
# Usage:
#   ./scripts/build-ios-ipa.sh [--version <ver>] [--skip-core] [--out <dir>] [--release-dir <dir>]
#
# Options:
#   --version <ver>     Override MARKETING_VERSION / output version
#                       (default: mobile-version.txt, fallback ios/project.yml)
#   --skip-core         Reuse existing ios/Frameworks/MyDouyinCore.xcframework
#   --out <dir>         Directory to write mydouyin-ios-<ver>-unsigned.ipa
#                       (default: build.noindex/ios-ipa)
#   --release-dir <dir> Also copy .ipa into <dir>/ios/ and update <dir>/SHA256SUMS
#   -h, --help          Show this help
set -euo pipefail

ROOT=${MYDOUYIN_REPO:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}
SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)

VERSION=""
SKIP_CORE=0
OUT="$ROOT/build.noindex/ios-ipa"
RELEASE_DIR=""
SIGN_IDENTITY=""
PROVISION_PATH=""
BUNDLE_ID=""
ENTITLEMENTS_PATH=""

die() { printf 'build-ios-ipa: %s\n' "$*" >&2; exit 1; }

usage() {
  sed -n '2,15p' "$0"
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help)
      usage; exit 0 ;;
    --skip-core)
      SKIP_CORE=1 ;;
    --version)
      [[ $# -ge 2 ]] || die "missing value for --version"
      VERSION=$2; shift ;;
    --version=*)
      VERSION=${1#*=} ;;
    --out)
      [[ $# -ge 2 ]] || die "missing value for --out"
      OUT=$2; shift ;;
    --out=*)
      OUT=${1#*=} ;;
    --release-dir)
      [[ $# -ge 2 ]] || die "missing value for --release-dir"
      RELEASE_DIR=$2; shift ;;
    --release-dir=*)
      RELEASE_DIR=${1#*=} ;;
    --sign-identity)
      [[ $# -ge 2 ]] || die "missing value for --sign-identity"
      SIGN_IDENTITY=$2; shift ;;
    --sign-identity=*)
      SIGN_IDENTITY=${1#*=} ;;
    --provision)
      [[ $# -ge 2 ]] || die "missing value for --provision"
      PROVISION_PATH=$2; shift ;;
    --provision=*)
      PROVISION_PATH=${1#*=} ;;
    --bundle-id)
      [[ $# -ge 2 ]] || die "missing value for --bundle-id"
      BUNDLE_ID=$2; shift ;;
    --bundle-id=*)
      BUNDLE_ID=${1#*=} ;;
    --entitlements)
      [[ $# -ge 2 ]] || die "missing value for --entitlements"
      ENTITLEMENTS_PATH=$2; shift ;;
    --entitlements=*)
      ENTITLEMENTS_PATH=${1#*=} ;;
    *)
      die "unknown option: $1" ;;
  esac
  shift
done

if [[ $OUT != /* ]]; then
  OUT="$PWD/$OUT"
fi
if [[ -n $RELEASE_DIR && $RELEASE_DIR != /* ]]; then
  RELEASE_DIR="$PWD/$RELEASE_DIR"
fi

if [[ -n $VERSION ]]; then
  VERSION=${VERSION#v}
elif [[ -f "$ROOT/mobile-version.txt" ]]; then
  VERSION=$(tr -d '[:space:]' < "$ROOT/mobile-version.txt")
  VERSION=${VERSION#v}
elif [[ -f "$ROOT/ios/project.yml" ]]; then
  VERSION=$(python3 - "$ROOT/ios/project.yml" <<'PY'
import re, sys
text = open(sys.argv[1], encoding="utf-8").read()
m = re.search(r'^\s*MARKETING_VERSION:\s*"?([^"\s]+)"?', text, re.M)
print(m.group(1) if m else "")
PY
)
fi
[[ -n $VERSION ]] || die "could not determine iOS version (pass --version or provide mobile-version.txt)"

command -v xcodebuild >/dev/null 2>&1 || die "xcodebuild not found"
command -v zip >/dev/null 2>&1 || die "zip not found"
command -v unzip >/dev/null 2>&1 || die "unzip not found"
command -v plutil >/dev/null 2>&1 || die "plutil not found"

if [[ $SKIP_CORE -eq 0 ]]; then
  echo "==> Building iOS Go core (device slice)"
  "$SCRIPT_DIR/build-ios-core.sh" --slice device --copy-to "$ROOT/ios/Frameworks"
fi

xcf="$ROOT/ios/Frameworks/MyDouyinCore.xcframework"
[[ -d $xcf ]] || die "missing $xcf (run without --skip-core or run scripts/build-ios-core.sh --slice device --copy-to ios/Frameworks)"

work=$(mktemp -d "${TMPDIR:-/tmp}/mydouyin-ios-ipa.XXXXXX")
trap 'rm -rf "$work"' EXIT

derived="$work/DerivedData"
echo "==> Building MyDouyin.app (iphoneos Release, version $VERSION)"
xcodebuild \
  -project "$ROOT/ios/MyDouyin.xcodeproj" \
  -scheme MyDouyin \
  -sdk iphoneos \
  -configuration Release \
  -derivedDataPath "$derived" \
  "MARKETING_VERSION=$VERSION" \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  build

app="$derived/Build/Products/Release-iphoneos/MyDouyin.app"
[[ -d $app ]] || die "expected MyDouyin.app not found at $app"

stage="$work/stage"
mkdir -p "$stage/Payload"
ditto "$app" "$stage/Payload/MyDouyin.app"
find "$stage/Payload" -name '.DS_Store' -delete

staged_app="$stage/Payload/MyDouyin.app"
IS_SIGNED=0
if [[ -n $SIGN_IDENTITY || -n $PROVISION_PATH ]]; then
  [[ -n $SIGN_IDENTITY ]] || die "--provision requires --sign-identity"
  [[ -n $PROVISION_PATH && -f $PROVISION_PATH ]] || die "--sign-identity requires a valid --provision file"
  command -v codesign >/dev/null 2>&1 || die "codesign not found"
  command -v security >/dev/null 2>&1 || die "security not found"
  command -v python3 >/dev/null 2>&1 || die "python3 not found"

  decoded_prov="$work/profile.plist"
  security cms -D -i "$PROVISION_PATH" > "$decoded_prov"

  generated_ent="$work/entitlements.plist"
  resolved_bundle_id=$(python3 - "$decoded_prov" "$BUNDLE_ID" "$generated_ent" <<'PY'
import plistlib, sys

prov_path, req_bundle_id, out_ent_path = sys.argv[1], sys.argv[2].strip(), sys.argv[3]
with open(prov_path, "rb") as f:
    prof = plistlib.load(f)

ent = prof.get("Entitlements", {})
app_id = ent.get("application-identifier", "")
team_id = ent.get("com.apple.developer.team-identifier", "")
if not team_id:
    prefixes = prof.get("TeamIdentifier") or prof.get("ApplicationIdentifierPrefix") or []
    if prefixes:
        team_id = prefixes[0]

prof_bundle = app_id[len(team_id) + 1:] if team_id and app_id.startswith(team_id + ".") else ""
if req_bundle_id:
    bundle_id = req_bundle_id
elif prof_bundle and prof_bundle != "*":
    bundle_id = prof_bundle
else:
    bundle_id = "dev.margbug.mydouyin.ios"

# Assemble a clean, verified subset of capabilities granted by the profile.
out = {
    "application-identifier": f"{team_id}.{bundle_id}" if team_id else app_id,
    "com.apple.developer.team-identifier": team_id,
    "get-task-allow": bool(ent.get("get-task-allow", False)),
}

# Direct boolean/array/string capabilities supported by MyDouyin iOS/iPadOS.
passthrough_keys = [
    "com.apple.developer.kernel.increased-memory-limit",
    "com.apple.developer.kernel.extended-virtual-addressing",
    "com.apple.developer.coremedia.hls.low-latency",
    "com.apple.security.application-groups",
    "com.apple.developer.usernotifications.time-sensitive",
    "aps-environment",
    "com.apple.developer.siri",
    "com.apple.developer.networking.wifi-info",
    "com.apple.developer.user-fonts",
]
for k in passthrough_keys:
    if k in ent:
        v = ent[k]
        if isinstance(v, list) and not v:
            continue
        out[k] = v

if "com.apple.developer.ubiquity-kvstore-identifier" in ent and team_id:
    kv = ent["com.apple.developer.ubiquity-kvstore-identifier"]
    if isinstance(kv, str) and kv.endswith(".*"):
        out["com.apple.developer.ubiquity-kvstore-identifier"] = f"{team_id}.{bundle_id}"
    elif isinstance(kv, str) and kv:
        out["com.apple.developer.ubiquity-kvstore-identifier"] = kv

if "keychain-access-groups" in ent and team_id:
    out["keychain-access-groups"] = [f"{team_id}.{bundle_id}"]

with open(out_ent_path, "wb") as f:
    plistlib.dump(out, f, fmt=plistlib.FMT_XML)

print(bundle_id)
PY
  )
  [[ -n $resolved_bundle_id ]] || die "failed to resolve bundle identifier from provisioning profile"
  ent_to_use="${ENTITLEMENTS_PATH:-$generated_ent}"

  echo "==> Signing MyDouyin.app (bundleId=$resolved_bundle_id)"
  plutil -replace CFBundleIdentifier -string "$resolved_bundle_id" "$staged_app/Info.plist"
  cp "$PROVISION_PATH" "$staged_app/embedded.mobileprovision"

  # Sign any embedded frameworks or dylibs before signing the app bundle.
  if [[ -d "$staged_app/Frameworks" ]]; then
    find "$staged_app/Frameworks" \( -name "*.framework" -o -name "*.dylib" \) -print0 | while IFS= read -r -d '' item; do
      codesign --force --sign "$SIGN_IDENTITY" --timestamp=none "$item"
    done
  fi

  codesign --force --sign "$SIGN_IDENTITY" --entitlements "$ent_to_use" --timestamp=none "$staged_app"
  codesign --verify --deep --strict --verbose=2 "$staged_app"
  echo "==> Signed entitlements:"
  codesign -d --entitlements :- "$staged_app" 2>/dev/null || true
  IS_SIGNED=1
fi

mkdir -p "$OUT"
if [[ $IS_SIGNED -eq 1 ]]; then
  ipa_name="mydouyin-ios-${VERSION}-signed.ipa"
else
  ipa_name="mydouyin-ios-${VERSION}-unsigned.ipa"
fi
ipa_path="$OUT/$ipa_name"
rm -f "$ipa_path"

echo "==> Packaging $ipa_name"
(
  cd "$stage"
  zip -qry "$ipa_path" Payload
)

verify_dir="$work/verify"
mkdir -p "$verify_dir"
unzip -qq "$ipa_path" "Payload/MyDouyin.app/MyDouyin" "Payload/MyDouyin.app/Info.plist" -d "$verify_dir" \
  || die "IPA verification failed: missing Payload/MyDouyin.app/MyDouyin or Info.plist"
[[ -f "$verify_dir/Payload/MyDouyin.app/MyDouyin" ]] || die "missing Payload/MyDouyin.app/MyDouyin inside $ipa_path"
[[ -f "$verify_dir/Payload/MyDouyin.app/Info.plist" ]] || die "missing Payload/MyDouyin.app/Info.plist inside $ipa_path"

got_ver=$(plutil -extract CFBundleShortVersionString raw -o - "$verify_dir/Payload/MyDouyin.app/Info.plist")
if [[ $got_ver != "$VERSION" ]]; then
  die "Info.plist CFBundleShortVersionString=$got_ver, want $VERSION"
fi

sha=$(shasum -a 256 "$ipa_path" | awk '{print $1}')
size=$(du -h "$ipa_path" | awk '{print $1}')
printf '==> Verified %s (%s, CFBundleShortVersionString=%s, sha256=%s)\n' "$ipa_path" "$size" "$got_ver" "$sha"

if [[ -n $RELEASE_DIR ]]; then
  mkdir -p "$RELEASE_DIR/ios"
  cp "$ipa_path" "$RELEASE_DIR/ios/$ipa_name"
  if [[ -f "$RELEASE_DIR/SHA256SUMS" ]]; then
    grep -v "  ${ipa_name}\$" "$RELEASE_DIR/SHA256SUMS" > "$RELEASE_DIR/SHA256SUMS.tmp" || true
    printf '%s  %s\n' "$sha" "$ipa_name" >> "$RELEASE_DIR/SHA256SUMS.tmp"
    mv "$RELEASE_DIR/SHA256SUMS.tmp" "$RELEASE_DIR/SHA256SUMS"
  else
    printf '%s  %s\n' "$sha" "$ipa_name" > "$RELEASE_DIR/SHA256SUMS"
  fi
  printf '==> Copied into %s/ios/%s\n' "$RELEASE_DIR" "$ipa_name"
fi
