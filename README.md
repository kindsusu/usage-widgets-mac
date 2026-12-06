# 사용량 위젯 (macOS 메뉴바)

- 메뉴바 앱 2종: `Claude 사용량`(ClaudeUsageBar), `Codex 사용량`(CodexUsageBar)
- 각 구독의 사용 한도·리셋 시각을 메뉴바에서 확인
- 설계: `docs/DESIGN.md`, 화면 캡처: `docs/captures/`

## 요구 사항

- macOS 14 이상
- Command Line Tools (`xcode-select --install`), Xcode 불필요
- Claude: Claude Code CLI에 로그인된 상태
- Codex: ChatGPT.app에 포함된 codex CLI 또는 PATH의 `codex`

## 빌드·설치

```sh
make            # 릴리스 빌드 후 dist/ 에 .app 2개 생성 (ad-hoc 서명·검증 포함)
make install    # ~/Applications 에 설치 (실행 중이면 종료 후 교체)
make run-claude # 설치된 Claude 사용량 실행
make run-codex  # 설치된 Codex 사용량 실행
make uninstall  # ~/Applications 에서 제거
make test       # swift test
make clean      # dist/, .build 삭제
```

- 빌드 폴더 변경: `make SCRATCH=.build-pkg`
- 설치 폴더 변경: `make install INSTALLDIR=/path`
- 아이콘은 빌드 때 SVG에서 자동 생성 (`packaging/make-icon.sh`)
- 로그인 시 자동 실행은 앱 안의 설정(SMAppService)에서 켠다

## 처음 실행할 때

- ad-hoc 서명이라 Finder에서 처음 열 때 "확인되지 않은 개발자" 경고가 나오면 우클릭 > 열기
- Claude: 키체인 항목 `Claude Code-credentials`를 읽음. 키체인 접근 허용 창이 뜰 수 있음
- Claude: 로그인 토큰(약 8시간)이 만료 1분 전이 되면 앱이 직접 갱신하고, 새 토큰을 같은 키체인 항목에 `/usr/bin/security`로 다시 씀 (Claude Code CLI와 같은 방식·같은 잠금 사용). 갱신이 거절되면 `claude auth login` 안내
- Codex: codex CLI를 찾지 못하면 설정 필요 상태로 표시

## 앱 켤 때만 표시
- 우클릭 메뉴의 `Claude 앱 켤 때만 표시`(Codex 위젯은 `ChatGPT(Codex) 앱 켤 때만 표시`)를 켜면, 짝 앱이 실행 중일 때만 위젯이 보입니다.
  - 짝 앱: Claude 데스크톱 앱(`com.anthropic.claudefordesktop`), ChatGPT(Codex) 앱(`com.openai.codex`)
  - macOS에는 "다른 앱이 켜질 때 함께 켜기"가 없어서, 위젯은 로그인 때 숨은 채로 실행됩니다. 켜면 `로그인 시 열기`도 함께 켜지고, `로그인 시 열기`를 끄면 이 설정도 꺼집니다.
  - 숨어 있는 동안에는 사용량을 조회하지 않습니다. 다시 나타날 때 마지막 조회 후 3분이 지났으면 바로, 아니면 3분이 찬 뒤 조회합니다.
  - 짝 앱이 꺼져 있을 때 위젯 앱을 Finder·Spotlight로 다시 열면, 짝 앱을 다음에 켜거나 끌 때까지 보입니다(설정을 끌 때 사용).
  - Claude Code를 터미널에서만 쓰는 날에는 Claude 위젯이 보이지 않으니, 그럴 땐 이 설정을 끄세요.

## 보안

- 자격증명은 원래 있던 키체인 항목(`Claude Code-credentials`)에만 갱신해 쓰고, 파일·로그·오류 메시지에 남기지 않음
- 디스크에 만드는 것은 Claude Code CLI와 공유하는 잠금 폴더(`~/.claude/.oauth_refresh.lock`, `.storage-write.lock`)뿐이며 작업 후 바로 지움
- 사용량 조회 외의 목적으로 외부에 전송하지 않음

## 메뉴 막대에 아이콘이 안 보일 때
- 노치가 있는 맥북은 메뉴 막대 오른쪽 공간이 모자라면 새 아이콘을 노치 뒤로 숨깁니다.
- 우클릭 메뉴의 `메뉴 막대 폭 → 좁게`(56pt)로 줄이거나, ⌘를 누른 채 다른 아이콘을 끌어 빼서 공간을 만드세요.
- 또는 우클릭 메뉴의 `위치 → 노치 왼쪽`을 고르면 노치 바로 왼쪽 빈 공간에 표시합니다. 두 앱 모두 고르면 Claude가 노치 쪽, Codex가 그 왼쪽에 붙습니다.
  - 앞에 있는 앱의 메뉴가 길어 그 자리까지 오면 메뉴 오른쪽 끝을 가립니다. 이럴 땐 `오른쪽 (기본)`으로 되돌리세요.
  - 노치 왼쪽 위젯을 ⌘를 누른 채 끌어 노치 위나 그 오른쪽에 놓으면 `오른쪽`으로 바뀝니다. 노치 왼쪽 어딘가에 놓으면 원래 자리로 돌아갑니다.
  - 노치가 있는 화면이 없으면(외장 모니터만 사용 등) 자동으로 오른쪽에 표시하고, 선택은 그대로 저장해 둡니다.
  - 상세: `docs/DESIGN.md`의 "Placement: left of the notch"
