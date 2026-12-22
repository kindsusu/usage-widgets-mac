# 사용량 위젯 (macOS 메뉴바)

- 메뉴바 앱 3종: `Claude 사용량`(ClaudeUsageBar), `Codex 사용량`(CodexUsageBar), `agy 사용량`(AgyUsageBar)
  - agy 앱은 Windows용 [agy-usage-widget-WinOS](https://github.com/kindsusu/agy-usage-widget-WinOS)의 맥 판
- 아래 [관련 프로젝트](#관련-프로젝트)에 Windows판 위젯 링크가 있음
- 각 구독의 사용 한도·리셋 시각을 메뉴바에서 확인
- 설계: `docs/DESIGN.md`, 화면 캡처: `docs/captures/`

## 내려받아 설치 (사용자)

1. [Releases](https://github.com/kindsusu/usage-widgets-mac/releases/latest)에서 쓸 앱의 zip을 받는다
   - `ClaudeUsageBar.zip` → `Claude 사용량.app`
   - `CodexUsageBar.zip` → `Codex 사용량.app`
   - `AgyUsageBar.zip` → `agy 사용량.app`
   - 무결성 확인(선택): 같은 릴리스의 `SHA256SUMS`와 `shasum -a 256 <zip>` 결과 비교
2. zip을 풀고 `.app`을 `~/Applications`(홈 폴더의 응용 프로그램)로 옮긴다. `/Applications`도 되지만, 자동 업데이트는 앱이 든 폴더에 쓸 수 있어야 동작한다
3. 처음 열 때: ad-hoc 서명(애플 공증 없음)이라 "확인되지 않은 개발자" 경고로 막힌다. 둘 중 하나로 연다
   - 한 번 열어 본 뒤 시스템 설정 → 개인정보 보호 및 보안 → 아래쪽 `그래도 열기`
   - 터미널: `xattr -dr com.apple.quarantine ~/Applications/"Claude 사용량.app"`
4. 이후의 자동 업데이트는 앱이 직접 받아 교체하므로 격리 표시가 붙지 않아 다시 묻지 않는다
- Intel·Apple 실리콘 공용(universal), macOS 14 이상

## 요구 사항

- macOS 14 이상
- Command Line Tools (`xcode-select --install`), Xcode 불필요
- Claude: Claude Code CLI에 로그인된 상태
- Codex: ChatGPT.app에 포함된 codex CLI 또는 PATH의 `codex`
- agy: Antigravity CLI(`agy`)가 설치되고 로그인된 상태 (`~/.local/bin/agy` 또는 PATH)

## 빌드·설치

```sh
make            # 릴리스 빌드 후 dist/ 에 .app 3개 생성 (ad-hoc 서명·검증 포함)
make install    # ~/Applications 에 설치 (실행 중이면 종료 후 교체)
make install-agy # agy 앱만 설치 (Claude·Codex 앱은 그대로)
make run-claude # 설치된 Claude 사용량 실행
make run-codex  # 설치된 Codex 사용량 실행
make run-agy    # 설치된 agy 사용량 실행
make uninstall  # ~/Applications 에서 제거
make test       # swift test
make selftest   # dist의 세 앱: 서명 검증 + --selftest (업데이터와 같은 관문)
make clean      # dist/, .build 삭제
```

- 빌드 폴더 변경: `make SCRATCH=.build-pkg`
- 설치 폴더 변경: `make install INSTALLDIR=/path`
- 아이콘은 빌드 때 SVG에서 자동 생성 (`packaging/make-icon.sh`)
- 버전은 저장소 루트 `VERSION` 한 곳에서 관리 (빌드 때 세 앱의 Info.plist에 기록)
- arm64 + x86_64 공용 빌드: `make apps UNIVERSAL=1` (릴리스 CI가 사용)
- 로그인 시 자동 실행은 앱 안의 설정(SMAppService)에서 켠다

## 처음 실행할 때

- ad-hoc 서명이라 처음 열 때 "확인되지 않은 개발자" 경고가 나오면 위 "내려받아 설치"의 3번대로 연다 (직접 빌드한 앱은 격리 표시가 없어 보통 바로 열린다)
- Claude: 키체인 항목 `Claude Code-credentials`를 읽음. 키체인 접근 허용 창이 뜰 수 있음
- Claude: 로그인 토큰(약 8시간)이 만료 1분 전이 되면 앱이 직접 갱신하고, 새 토큰을 같은 키체인 항목에 `/usr/bin/security`로 다시 씀 (Claude Code CLI와 같은 방식·같은 잠금 사용). 갱신이 거절되면 `claude auth login` 안내
- Codex: codex CLI를 찾지 못하면 설정 필요 상태로 표시
- agy: 3분마다 `agy usage --json`을 실행해 결과만 읽음 (토큰을 읽거나 저장하지 않음). agy를 못 찾으면 `처음 설정`, 로그인이 필요하면 `로그인 필요` → `터미널 열기`
  - 메뉴바: 첫 모델 그룹(Gemini)의 `5h`·`주` 두 줄. 다른 그룹(Claude and GPT 등)은 팝오버에 함께 표시
  - 퍼센트는 Windows판과 같이 소수점 버림 (97.5% 남음 → 97%)

## 앱 켤 때만 표시
- 우클릭 메뉴의 `Claude 앱 켤 때만 표시`(Codex 위젯은 `ChatGPT(Codex) 앱 켤 때만 표시`, agy 위젯은 `Antigravity 앱 켤 때만 표시`)를 켜면, 짝 앱이 실행 중일 때만 위젯이 보입니다.
  - 짝 앱: Claude 데스크톱 앱(`com.anthropic.claudefordesktop`), ChatGPT(Codex) 앱(`com.openai.codex`), Antigravity 앱(`com.google.antigravity`, `com.google.antigravity-ide`)
  - agy를 터미널에서만 쓰면 짝 앱이 없으니 이 설정을 켜지 마세요.
  - macOS에는 "다른 앱이 켜질 때 함께 켜기"가 없어서, 위젯은 로그인 때 숨은 채로 실행됩니다. 켜면 `로그인 시 열기`도 함께 켜지고, `로그인 시 열기`를 끄면 이 설정도 꺼집니다.
  - 숨어 있는 동안에는 사용량을 조회하지 않습니다. 다시 나타날 때 마지막 조회 후 3분이 지났으면 바로, 아니면 3분이 찬 뒤 조회합니다.
  - 짝 앱이 꺼져 있을 때 위젯 앱을 Finder·Spotlight로 다시 열면, 짝 앱을 다음에 켜거나 끌 때까지 보입니다(설정을 끌 때 사용).
  - Claude Code를 터미널에서만 쓰는 날에는 Claude 위젯이 보이지 않으니, 그럴 땐 이 설정을 끄세요.

## 자동 업데이트
- 앱을 켠 뒤 20초, 그 뒤 12시간마다 GitHub의 최신 릴리스(`releases/latest`)를 확인합니다. GitHub API가 아니라 사이트 주소의 이동 대상(태그)만 읽으므로 호출 한도에 걸리지 않습니다.
- 더 새 버전이면 자기 앱의 zip(`ClaudeUsageBar.zip`, `CodexUsageBar.zip`, `AgyUsageBar.zip`)과 `SHA256SUMS`를 받아, 아래를 **모두** 통과해야만 설치된 앱을 바꿉니다.
  - sha256 일치, 번들 ID 같음, 앱 버전 = 태그, `codesign --verify --deep --strict` 통과, 새 앱의 `--selftest`가 10초 안에 0으로 끝남
- 통과하면 지금 앱을 `~/Library/Application Support/UsageWidgets/backup/`에 한 벌 남기고, 새 앱으로 한 번에 바꾼 뒤 다시 켭니다(위젯이 한 번 깜박임).
- 실패하면 아무것도 바꾸지 않고 12시간 뒤에 다시 시도합니다. 단계와 실패 분류만 `~/Library/Logs/UsageWidgets/update.log`에 남습니다 (토큰·키체인 내용은 남기지 않음).
- 끄기: 우클릭 메뉴 `자동 업데이트` 체크 해제 (앱마다 따로). 켜면 3초 뒤 바로 확인합니다. 그 바로 아래에 현재 `버전 x.y.z`가 보입니다.
- 되돌리기: 앱을 종료하고 `backup/`의 `.app`을 `~/Applications`로 옮겨 덮어쓴 뒤 `자동 업데이트`를 꺼 둡니다.
- 동작하지 않는 경우: `Applications` 폴더 밖(예: `dist/`, 다운로드 폴더에서 바로 실행), 폴더에 쓸 권한 없음, `USAGE_FIXTURE`·`USAGE_SNAPSHOT`·`USAGE_UPDATE=0` 실행.
- `main`에 올린 커밋은 사용자에게 가지 않습니다. 릴리스로 발행된 버전만 갑니다.

### 릴리스 발행 (관리자)

```sh
# 1. VERSION 올리기 (예: 1.0.1), 커밋, 푸시
echo 1.0.1 > VERSION && git commit -am "Release 1.0.1" && git push
# 2. 태그 — VERSION과 다르면 워크플로가 거부한다 (로컬 확인: make release-check TAG=v1.0.1)
git tag v1.0.1 && git push origin v1.0.1
```

- `.github/workflows/release.yml`이 `make test`, `make apps UNIVERSAL=1`, `make selftest`를 돌리고(푸시·PR마다 같은 관문), 태그일 때만 zip 3개와 `SHA256SUMS`로 GitHub Release를 만듭니다. 로컬에서 자산만 만들기: `make apps && make release-assets` → `dist/release/`
- 설치된 위젯은 12시간 안에(또는 다음 실행 20초 뒤) 받아 갑니다.

## 보안

- 자격증명은 원래 있던 키체인 항목(`Claude Code-credentials`)에만 갱신해 쓰고, 파일·로그·오류 메시지에 남기지 않음
- 디스크에 만드는 것은 Claude Code CLI와 공유하는 잠금 폴더(`~/.claude/.oauth_refresh.lock`, `.storage-write.lock`)뿐이며 작업 후 바로 지움
- 사용량 조회 외의 목적으로 외부에 전송하지 않음. 자동 업데이트는 github.com에서 받기만 함 (보내는 정보 없음)

## 메뉴 막대에 아이콘이 안 보일 때
- 노치가 있는 맥북은 메뉴 막대 오른쪽 공간이 모자라면 새 아이콘을 노치 뒤로 숨깁니다.
- 우클릭 메뉴의 `메뉴 막대 폭 → 좁게`(56pt)로 줄이거나, ⌘를 누른 채 다른 아이콘을 끌어 빼서 공간을 만드세요.
- 또는 우클릭 메뉴의 `위치 → 노치 왼쪽`을 고르면 노치 바로 왼쪽 빈 공간에 표시합니다. 여러 앱이 고르면 Claude → Codex → agy 순서로 노치에서부터 왼쪽으로 붙습니다.
  - 앞에 있는 앱의 메뉴가 길어 그 자리까지 오면 메뉴 오른쪽 끝을 가립니다. 이럴 땐 `오른쪽 (기본)`으로 되돌리세요.
  - 노치 왼쪽 위젯을 ⌘를 누른 채 끌어 노치 위나 그 오른쪽에 놓으면 `오른쪽`으로 바뀝니다. 노치 왼쪽 어딘가에 놓으면 원래 자리로 돌아갑니다.
  - 노치가 있는 화면이 없으면(외장 모니터만 사용 등) 자동으로 오른쪽에 표시하고, 선택은 그대로 저장해 둡니다.
  - 상세: `docs/DESIGN.md`의 "Placement: left of the notch"

## 관련 프로젝트

- [claude-usage-widget-WinOS](https://github.com/kindsusu/claude-usage-widget-WinOS) — Windows용 Claude 사용량 위젯
- [codex-usage-widget](https://github.com/kindsusu/codex-usage-widget) — Windows용 Codex 사용량 위젯
- [agy-usage-widget-WinOS](https://github.com/kindsusu/agy-usage-widget-WinOS) — Windows용 Antigravity CLI(agy) 위젯
- [lidawake-mac](https://github.com/kindsusu/lidawake-mac) — 맥북 덮개를 닫아도 잠들지 않게 하는 메뉴 막대 앱

## 라이선스

MIT — [LICENSE](LICENSE)
