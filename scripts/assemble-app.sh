#!/bin/sh
# 사용법: assemble-app.sh <실행파일> <Info.plist> <claude|codex|agy> <출력.app> <실행파일명>
set -e
exe=$1; plist=$2; kind=$3; app=$4; name=$5
here=$(cd "$(dirname "$0")/.." && pwd)
[ -n "$app" ] && [ -d "$app" ] && rm -r "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$exe" "$app/Contents/MacOS/$name"
cp "$plist" "$app/Contents/Info.plist"
# 버전의 정본은 저장소 루트의 VERSION 한 곳. 두 앱의 Info.plist에 똑같이 적는다.
version=$(tr -d ' \t\r\n' < "$here/VERSION")
if ! printf '%s' "$version" | grep -Eq '^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$'; then
  echo "오류: VERSION은 X.Y.Z 형식이어야 합니다: '$version'" >&2
  exit 1
fi
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $version" -c "Set :CFBundleVersion $version" "$app/Contents/Info.plist"
if ! "$here/packaging/make-icon.sh" "$kind" "$app/Contents/Resources/AppIcon.icns" 2>/dev/null; then
  echo "경고: 아이콘 생성 실패, 아이콘 없이 진행" >&2
fi
codesign --force --deep --sign - "$app"
codesign --verify --deep --strict "$app"
echo "생성: $app ($version)"
