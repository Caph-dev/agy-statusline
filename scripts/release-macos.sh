#!/usr/bin/env bash
# Local macOS release builder & publisher for agy-statusline.
#
# Usage:
#   ./scripts/release-macos.sh [vX.Y.Z] [--dry-run]
#
# Flow:
#   1. Validates version consistency across tag, Cargo.toml, and plugin.json.
#   2. Builds macOS release binary locally (Universal via lipo if both aarch64 and x86_64
#      targets are available, otherwise native host arch with a clear notice).
#   3. Packages agy-statusline-vX.Y.Z-macos-universal.tar.gz with COPYFILE_DISABLE=1.
#   4. Waits for GitHub Actions release.yml to create the vX.Y.Z draft release with
#      windows-x64.zip and SHA256SUMS.
#   5. Merges macOS + Windows entries into SHA256SUMS, uploads both files, and publishes
#      the GitHub Release (--draft=false).

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$REPO_ROOT"

TAG=""
DRY_RUN=0

for arg in "$@"; do
  case "$arg" in
    --dry-run)
      DRY_RUN=1
      ;;
    -h|--help)
      sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    v*)
      TAG="$arg"
      ;;
    *)
      echo "Unknown argument: $arg" >&2
      exit 1
      ;;
  esac
done

if [ "$(uname -s)" != "Darwin" ]; then
  echo "Error: scripts/release-macos.sh must run on macOS." >&2
  exit 1
fi

for cmd in cargo rustc tar shasum python3; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "Error: required command not found: $cmd" >&2
    exit 1
  fi
done

CARGO_V="$(sed -n 's/^version = "\(.*\)"/\1/p' Cargo.toml | head -1)"
PLUGIN_V="$(python3 -c 'import json; print(json.load(open("plugin.json"))["version"])')"
if [ -z "$TAG" ]; then
  TAG="v${CARGO_V}"
fi
VERSION="${TAG#v}"

if [ "$VERSION" != "$CARGO_V" ] || [ "$VERSION" != "$PLUGIN_V" ]; then
  echo "Error: tag $TAG does not match Cargo.toml ($CARGO_V) and plugin.json ($PLUGIN_V)" >&2
  exit 1
fi

if [ "$DRY_RUN" -eq 0 ]; then
  if ! command -v gh >/dev/null 2>&1; then
    echo "Error: gh CLI is required to upload and publish the release." >&2
    exit 1
  fi
  if ! git rev-parse --verify "refs/tags/${TAG}" >/dev/null 2>&1; then
    echo "Error: local git tag ${TAG} does not exist. Tag and push it first." >&2
    exit 1
  fi
fi

MACOS_ASSET="agy-statusline-v${VERSION}-macos-universal.tar.gz"
WIN_ASSET="agy-statusline-v${VERSION}-windows-x64.zip"

SYSROOT="$(rustc --print sysroot)"
HAS_ARM64=0
HAS_X64=0
[ -d "${SYSROOT}/lib/rustlib/aarch64-apple-darwin" ] && HAS_ARM64=1
[ -d "${SYSROOT}/lib/rustlib/x86_64-apple-darwin" ] && HAS_X64=1

if command -v rustup >/dev/null 2>&1; then
  if [ "$HAS_ARM64" -eq 0 ]; then
    echo "==> Adding rustup target aarch64-apple-darwin"
    rustup target add aarch64-apple-darwin
    HAS_ARM64=1
  fi
  if [ "$HAS_X64" -eq 0 ]; then
    echo "==> Adding rustup target x86_64-apple-darwin"
    rustup target add x86_64-apple-darwin
    HAS_X64=1
  fi
fi

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

BIN_OUT="${TMP_DIR}/agy-statusline"

if [ "$HAS_ARM64" -eq 1 ] && [ "$HAS_X64" -eq 1 ]; then
  echo "==> Building macOS Universal binary (aarch64 + x86_64) for ${TAG}"
  cargo build --locked --release --target aarch64-apple-darwin
  cargo build --locked --release --target x86_64-apple-darwin
  lipo -create -output "$BIN_OUT" \
    target/aarch64-apple-darwin/release/agy-statusline \
    target/x86_64-apple-darwin/release/agy-statusline
  lipo -info "$BIN_OUT"
else
  HOST_ARCH="$(uname -m)"
  echo "==> Notice: only native target (${HOST_ARCH}) is installed in ${SYSROOT}; building single-arch macOS binary."
  echo "    (Install rustup + x86_64-apple-darwin target to produce a fat Universal binary.)"
  cargo build --locked --release
  cp target/release/agy-statusline "$BIN_OUT"
  file "$BIN_OUT"
fi

chmod +x "$BIN_OUT"

echo "==> Packaging ${MACOS_ASSET}"
PKG_DIR="${TMP_DIR}/pkg/agy-statusline"
mkdir -p "${PKG_DIR}/bin"
cp -R plugin.json hooks.json sidecars assets LICENSE README.md CHANGELOG.md "${PKG_DIR}/"
cp "$BIN_OUT" "${PKG_DIR}/bin/agy-statusline"
chmod +x "${PKG_DIR}/bin/agy-statusline"

COPYFILE_DISABLE=1 tar -C "${TMP_DIR}/pkg" -czf "${TMP_DIR}/${MACOS_ASSET}" agy-statusline
MACOS_SHA="$(shasum -a 256 "${TMP_DIR}/${MACOS_ASSET}" | awk '{print $1}')"
echo "  ${MACOS_SHA}  ${MACOS_ASSET}"

if [ "$DRY_RUN" -eq 1 ]; then
  echo "==> Dry run archive contents:"
  tar -tzf "${TMP_DIR}/${MACOS_ASSET}"
  echo "==> Dry run complete (nothing uploaded)."
  exit 0
fi

echo "==> Waiting for GitHub Release ${TAG} (Windows build from release.yml)"
has_windows_assets() {
  local assets
  assets="$(gh release view "$TAG" --json assets --jq '.assets[].name' 2>/dev/null || true)"
  printf '%s\n' "$assets" | grep -qx "$WIN_ASSET" && printf '%s\n' "$assets" | grep -qx "SHA256SUMS"
}

if ! has_windows_assets; then
  RUN_ID=""
  for _ in $(seq 1 12); do
    RUN_ID="$(gh run list --workflow release.yml --branch "$TAG" --limit 1 --json databaseId --jq '.[0].databaseId // empty' 2>/dev/null || true)"
    [ -n "$RUN_ID" ] && break
    sleep 3
  done

  if [ -n "$RUN_ID" ]; then
    echo "  Watching Release workflow run ${RUN_ID}..."
    gh run watch "$RUN_ID" --exit-status
  fi

  for _ in $(seq 1 20); do
    has_windows_assets && break
    sleep 3
  done
fi

if ! has_windows_assets; then
  echo "Error: release ${TAG} is missing ${WIN_ASSET} or SHA256SUMS." >&2
  exit 1
fi

echo "==> Merging SHA256SUMS"
gh release download "$TAG" --pattern SHA256SUMS --dir "$TMP_DIR" --clobber
python3 - "$TMP_DIR/SHA256SUMS" "$MACOS_ASSET" "$MACOS_SHA" "$WIN_ASSET" <<'PY'
import pathlib, sys

sums_path = pathlib.Path(sys.argv[1])
macos_asset, macos_sha, win_asset = sys.argv[2], sys.argv[3], sys.argv[4]

entries = {}
for line in sums_path.read_text(encoding="utf-8").splitlines():
    line = line.strip()
    if not line:
        continue
    parts = line.split(None, 1)
    if len(parts) != 2:
        continue
    sha, name = parts[0], parts[1].lstrip("*")
    entries[name] = sha

entries[macos_asset] = macos_sha
if win_asset not in entries:
    raise SystemExit(f"Error: {win_asset} missing from existing SHA256SUMS")

out = "\n".join(f"{entries[name]}  {name}" for name in sorted(entries)) + "\n"
sums_path.write_text(out, encoding="utf-8")
print(out, end="")
PY

echo "==> Uploading ${MACOS_ASSET} and merged SHA256SUMS to ${TAG}"
gh release upload "$TAG" "${TMP_DIR}/${MACOS_ASSET}" "${TMP_DIR}/SHA256SUMS" --clobber

echo "==> Publishing GitHub Release ${TAG}"
gh release edit "$TAG" --draft=false

echo "==> Release ${TAG} published!"
gh release view "$TAG" --json url,isDraft,assets --jq '{url, isDraft, assets: [.assets[].name]}'
