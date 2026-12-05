#!/bin/sh
# 사용법: install-app.sh <dist의 .app> <설치 폴더>
set -e
src=$1; dir=$2
dest="$dir/$(basename "$src")"
[ -d "$dest" ] && rm -r "$dest"
ditto "$src" "$dest"
echo "설치: $dest"
