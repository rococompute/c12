#!/usr/bin/env bash
# c12: regenerate Assets.xcassets/Phosphor, one custom symbol per "ph.<name>"
# asset that C12Icon maps an SF Symbol name to
# (vendor/bonsplit/Sources/Bonsplit/Public/C12Icon.swift).
#
# To change an icon: edit the C12Icon table, run this script, build.
# Icons come from github.com/phosphor-icons/core (MIT) at PHOSPHOR_REF, falling
# back to PHOSPHOR_FALLBACK_REF for icons newer than that release.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
table="$root/vendor/bonsplit/Sources/Bonsplit/Public/C12Icon.swift"
out="$root/Assets.xcassets/Phosphor"
ref="${PHOSPHOR_REF:-v2.0.8}"
fallback_ref="${PHOSPHOR_FALLBACK_REF:-2b75f3ad12b420c9504ef05df8d2564a28f8500e}"
base="https://raw.githubusercontent.com/phosphor-icons/core"

[[ -f "$table" ]] || { echo "error: $table not found (run git submodule update --init vendor/bonsplit)" >&2; exit 1; }
names=$(grep -oE '"ph\.[a-z0-9-]+"' "$table" | tr -d '"' | sed 's/^ph\.//' | sort -u)
[[ -n "$names" ]] || { echo "error: no ph.* assets found in $table" >&2; exit 1; }

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

rm -rf "$out"
mkdir -p "$out"
printf '{\n  "info" : {\n    "author" : "xcode",\n    "version" : 1\n  }\n}\n' > "$out/Contents.json"

count=0
for name in $names; do
    weight=regular
    [[ "$name" == *-fill ]] && weight=fill
    svg="$work/$name.svg"
    if ! curl -fsS "$base/$ref/assets/$weight/$name.svg" -o "$svg" 2>/dev/null \
        && ! curl -fsS "$base/$fallback_ref/assets/$weight/$name.svg" -o "$svg"; then
        echo "error: Phosphor has no $weight icon '$name' at $ref or $fallback_ref" >&2
        exit 1
    fi
    set_dir="$out/ph.$name.symbolset"
    mkdir -p "$set_dir"
    perl "$root/scripts/c12-phosphor-symbol.pl" "$svg" "$set_dir/ph.$name.svg"
    printf '{\n  "info" : {\n    "author" : "xcode",\n    "version" : 1\n  },\n  "properties" : {\n    "template-rendering-intent" : "template"\n  },\n  "symbols" : [\n    {\n      "filename" : "ph.%s.svg",\n      "idiom" : "universal"\n    }\n  ]\n}\n' "$name" > "$set_dir/Contents.json"
    count=$((count + 1))
done
echo "wrote $count symbols to ${out#"$root"/}"
