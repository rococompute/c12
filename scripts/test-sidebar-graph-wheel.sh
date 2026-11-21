#!/bin/sh
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
scratch=$(mktemp -d "${TMPDIR:-/tmp}/c12-graph-wheel.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
xcrun swiftc -parse-as-library "$here/Sources/Sidebar/SidebarGraphWheelMonitor.swift" \
  "$here/tests/sidebar_graph_wheel.swift" -o "$scratch/check"
"$scratch/check" "$here/Resources/sidebar-graph"
