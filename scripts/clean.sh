#!/bin/sh
# 사용법: clean.sh <폴더>...  (프로젝트 안의 상대 경로 폴더만 지운다)
for d in "$@"; do
  case "$d" in ""|/*|.|..|*..*) echo "건너뜀: $d" >&2; continue;; esac
  [ -d "$d" ] && rm -r "$d" && echo "삭제: $d"
done
exit 0
