#!/bin/sh
# 사용법: release-assets.sh <출력 폴더> <앱1.app> <실행파일명1> [<앱2.app> <실행파일명2> ...]
# 앱마다 <실행파일명>.zip (ditto -c -k --keepParent) 을 만들고 SHA256SUMS(`<hex>  <파일>`)를 쓴다.
# 자산 이름은 ASCII: 업데이터가 자기 실행파일 이름으로 자산을 고른다.
set -e
out=$1; shift
case "$out" in ""|/*|.|..|*..*) echo "출력 폴더는 프로젝트 안 상대 경로여야 합니다: $out" >&2; exit 1;; esac
[ -d "$out" ] && rm -r "$out"
mkdir -p "$out"
names=""
while [ $# -ge 2 ]; do
  app=$1; exe=$2; shift 2
  [ -d "$app" ] || { echo "없음: $app (먼저 make apps)" >&2; exit 1; }
  codesign --verify --deep --strict "$app"
  "$app/Contents/MacOS/$exe" --selftest >/dev/null
  ditto -c -k --keepParent --norsrc --noextattr --noacl "$app" "$out/$exe.zip"
  names="$names $exe.zip"
done
# shellcheck disable=SC2086
(cd "$out" && shasum -a 256 $names > SHA256SUMS)
cat "$out/SHA256SUMS"
