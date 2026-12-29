#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -f "$tmp/rules"; rmdir "$tmp"' EXIT
swiftc Sources/Rules.swift Tests/main.swift -o "$tmp/rules"
"$tmp/rules"
