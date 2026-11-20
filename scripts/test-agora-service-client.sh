#!/bin/sh
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
scratch=$(mktemp -d "${TMPDIR:-/tmp}/c12-agora-client.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
xcrun swiftc -parse-as-library "$here/Sources/AgoraServiceClient.swift" "$here/tests/agora_service_client.swift" -o "$scratch/check"
"$scratch/check"
