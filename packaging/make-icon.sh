#!/bin/sh
# 사용법: make-icon.sh <claude|codex|agy> <출력.icns>
set -e
here=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
swift "$here/make-icon.swift" "$1" "$tmp/AppIcon.iconset"
iconutil -c icns "$tmp/AppIcon.iconset" -o "$2"
