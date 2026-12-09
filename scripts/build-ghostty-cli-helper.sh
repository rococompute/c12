#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: ./scripts/build-ghostty-cli-helper.sh [--universal | --target <zig-target>] --output <path>

Options:
  --universal      Build a universal macOS helper (arm64 + x86_64).
  --target <triple>
                   Build a single target, e.g. `aarch64-macos` or `x86_64-macos`.
  --output <path>  Destination path for the built helper.
EOF
}

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
GHOSTTY_DIR="$REPO_ROOT/ghostty"

OUTPUT_PATH=""
TARGET_TRIPLE=""
UNIVERSAL="false"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --universal)
      UNIVERSAL="true"
      shift
      ;;
    --target)
      TARGET_TRIPLE="${2:-}"
      shift 2
      ;;
    --output)
      OUTPUT_PATH="${2:-}"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

if [[ -z "$OUTPUT_PATH" ]]; then
  echo "Missing required --output path" >&2
  usage >&2
  exit 1
fi

# Allow CI to skip the zig build (e.g., macOS 26 where zig 0.15.2 can't link).
# Creates a stub binary so the Xcode Run Script file-existence check passes.
if [[ "${CMUX_SKIP_ZIG_BUILD:-}" == "1" ]]; then
  echo "Skipping zig CLI helper build (CMUX_SKIP_ZIG_BUILD=1)"
  mkdir -p "$(dirname "$OUTPUT_PATH")"
  printf '#!/bin/sh\necho "ghostty CLI helper stub (zig build skipped)" >&2\nexit 1\n' > "$OUTPUT_PATH"
  chmod +x "$OUTPUT_PATH"
  exit 0
fi

if [[ "$UNIVERSAL" == "true" && -n "$TARGET_TRIPLE" ]]; then
  echo "--universal and --target are mutually exclusive" >&2
  usage >&2
  exit 1
fi

if [[ -n "$TARGET_TRIPLE" ]]; then
  case "$TARGET_TRIPLE" in
    aarch64-macos|x86_64-macos)
      ;;
    *)
      echo "Unsupported --target value: $TARGET_TRIPLE" >&2
      exit 1
      ;;
  esac
fi

if [[ ! -f "$GHOSTTY_DIR/build.zig" ]]; then
  echo "error: Ghostty submodule is missing at $GHOSTTY_DIR" >&2
  exit 1
fi

# Ghostty accepts only the Zig major.minor in build.zig.zon. Use the first zig
# in that series: $ZIG, zig on PATH, then Homebrew's versioned keg
# (brew install zig@0.15), so a newer default zig doesn't break this build.
REQUIRED_ZIG="$(sed -n 's/.*minimum_zig_version *= *"\([0-9.]*\)".*/\1/p' "$GHOSTTY_DIR/build.zig.zon")"
REQUIRED_SERIES="${REQUIRED_ZIG%.*}"
ZIG_BIN=""
for candidate in "${ZIG:-}" "$(command -v zig 2>/dev/null || true)" \
  "/opt/homebrew/opt/zig@$REQUIRED_SERIES/bin/zig" "/usr/local/opt/zig@$REQUIRED_SERIES/bin/zig"; do
  [[ -n "$candidate" && -x "$candidate" ]] || continue
  if [[ "$("$candidate" version 2>/dev/null)" == "$REQUIRED_SERIES".* ]]; then
    ZIG_BIN="$candidate"
    break
  fi
done
if [[ -z "$ZIG_BIN" ]]; then
  echo "error: the Ghostty CLI helper needs Zig $REQUIRED_SERIES.x (at least $REQUIRED_ZIG); none found." >&2
  echo "  Install it next to your default zig: brew install zig@$REQUIRED_SERIES" >&2
  echo "  Or name a matching binary: ZIG=/path/to/zig $0 ..." >&2
  exit 1
fi

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/cmux-ghostty-helper.XXXXXX")"
trap 'rm -rf "$TMP_DIR"' EXIT

# Zig 0.15 links only against an SDK whose libSystem.tbd lists arm64-macos.
# The macOS 26.5 and 27 SDKs list only arm64e, so the link fails with
# undefined _abort, _free, ... When the default SDK is like that, answer
# zig's `xcrun --sdk macosx --show-sdk-path` with the newest installed SDK
# that still lists arm64. Every other xcrun call passes through.
ZIG_PATH="$PATH"
# Read only the top-level targets list; re-exported libraries list their own.
sdk_has_arm64() {
  awk '/^install-name:/ { exit } { print }' "$1/usr/lib/libSystem.tbd" 2>/dev/null | grep -q 'arm64-macos'
}
if [[ "$REQUIRED_SERIES" == 0.1[0-5] ]]; then
  default_sdk="$(/usr/bin/xcrun --sdk macosx --show-sdk-path 2>/dev/null || true)"
  if [[ -n "$default_sdk" ]] && ! sdk_has_arm64 "$default_sdk"; then
    fallback_sdk=""
    while IFS= read -r sdk; do
      if sdk_has_arm64 "$sdk"; then
        fallback_sdk="$sdk"
        break
      fi
    done < <(ls -d /Library/Developer/CommandLineTools/SDKs/MacOSX*.sdk \
      "$(xcode-select -p 2>/dev/null)"/Platforms/MacOSX.platform/Developer/SDKs/MacOSX*.sdk 2>/dev/null | sort -rV)
    if [[ -z "$fallback_sdk" ]]; then
      echo "error: Zig $REQUIRED_SERIES can't link against $default_sdk (no arm64-macos in libSystem.tbd)" >&2
      echo "  and no installed macOS SDK lists arm64. Install a Command Line Tools package with the macOS 15 SDK." >&2
      exit 1
    fi
    echo "Using $fallback_sdk for zig (default SDK lists only arm64e)"
    mkdir -p "$TMP_DIR/xcrun-shim"
    cat > "$TMP_DIR/xcrun-shim/xcrun" <<EOF
#!/bin/sh
if [ "\$*" = "--sdk macosx --show-sdk-path" ]; then
  echo "$fallback_sdk"
  exit 0
fi
exec /usr/bin/xcrun "\$@"
EOF
    chmod +x "$TMP_DIR/xcrun-shim/xcrun"
    ZIG_PATH="$TMP_DIR/xcrun-shim:$PATH"
  fi
fi

build_helper() {
  local prefix="$1"
  local target="${2:-}"
  local args=(
    "$ZIG_BIN" build
    cli-helper
    -Dapp-runtime=none
    -Demit-macos-app=false
    -Demit-xcframework=false
    -Doptimize=ReleaseFast
    --prefix
    "$prefix"
  )

  if [[ -n "$target" ]]; then
    args+=("-Dtarget=$target")
  fi

  (
    cd "$GHOSTTY_DIR"
    PATH="$ZIG_PATH" "${args[@]}"
  )
}

mkdir -p "$(dirname "$OUTPUT_PATH")"

if [[ "$UNIVERSAL" == "true" ]]; then
  ARM64_PREFIX="$TMP_DIR/arm64"
  X86_PREFIX="$TMP_DIR/x86_64"
  build_helper "$ARM64_PREFIX" "aarch64-macos"
  build_helper "$X86_PREFIX" "x86_64-macos"
  /usr/bin/lipo -create \
    "$ARM64_PREFIX/bin/ghostty" \
    "$X86_PREFIX/bin/ghostty" \
    -output "$OUTPUT_PATH"
else
  SINGLE_PREFIX="$TMP_DIR/single"
  build_helper "$SINGLE_PREFIX" "$TARGET_TRIPLE"
  install -m 755 "$SINGLE_PREFIX/bin/ghostty" "$OUTPUT_PATH"
fi

chmod +x "$OUTPUT_PATH"
