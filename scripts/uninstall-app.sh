#!/bin/sh
# 사용법: uninstall-app.sh <설치된 .app>
if [ -d "$1" ]; then rm -r "$1" && echo "삭제: $1"; else echo "없음: $1"; fi
