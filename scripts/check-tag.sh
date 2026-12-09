#!/bin/sh
# 사용법: check-tag.sh <태그>   태그가 "v$(cat VERSION)"과 다르면 실패한다 (릴리스 CI가 사용).
here=$(cd "$(dirname "$0")/.." && pwd)
tag=$1
version=$(tr -d ' \t\r\n' < "$here/VERSION")
if [ "$tag" != "v$version" ]; then
  echo "오류: 태그 '$tag'가 VERSION '$version'과 맞지 않습니다 (v$version 이어야 함)" >&2
  exit 1
fi
echo "태그 일치: $tag"
