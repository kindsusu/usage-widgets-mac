# 사용량 위젯 (메뉴바 앱 3종) 패키징. Command Line Tools만으로 동작 (CI는 Xcode).
SCRATCH    ?= .build
CONFIG     ?= release
DIST       ?= dist
INSTALLDIR ?= $(HOME)/Applications
# UNIVERSAL=1: arm64 + x86_64 한 바이너리 (릴리스 CI가 사용). 기본은 이 맥의 아키텍처만.
UNIVERSAL  ?=
ARCH_FLAGS := $(if $(filter 1,$(UNIVERSAL)),--arch arm64 --arch x86_64,)
RELEASE_DIR = $(DIST)/release

CLAUDE_EXE := ClaudeUsageBar
CODEX_EXE  := CodexUsageBar
AGY_EXE    := AgyUsageBar
CLAUDE_APP := $(DIST)/Claude 사용량.app
CODEX_APP  := $(DIST)/Codex 사용량.app
AGY_APP    := $(DIST)/agy 사용량.app

.PHONY: all apps build test selftest release-assets release-check install install-agy uninstall run-claude run-codex run-agy clean

all: apps

BINPATH = $(shell swift build -c $(CONFIG) --scratch-path "$(SCRATCH)" $(ARCH_FLAGS) --show-bin-path 2>/dev/null)

apps: build
	@scripts/assemble-app.sh "$(BINPATH)/$(CLAUDE_EXE)" packaging/$(CLAUDE_EXE)-Info.plist claude "$(CLAUDE_APP)" $(CLAUDE_EXE)
	@scripts/assemble-app.sh "$(BINPATH)/$(CODEX_EXE)" packaging/$(CODEX_EXE)-Info.plist codex "$(CODEX_APP)" $(CODEX_EXE)
	@scripts/assemble-app.sh "$(BINPATH)/$(AGY_EXE)" packaging/$(AGY_EXE)-Info.plist agy "$(AGY_APP)" $(AGY_EXE)

build:
	swift build -c $(CONFIG) --scratch-path "$(SCRATCH)" $(ARCH_FLAGS)

# Command Line Tools만 있으면 swift-testing 매크로 플러그인 경로를 직접 알려 줘야 한다.
# Xcode가 선택된 맥(CI 러너)은 Xcode가 알아서 찾으므로 붙이지 않는다 (러너에도 CLT 폴더가 있어 폴더 유무로는 못 가른다).
DEVELOPER_DIR_SELECTED := $(shell xcode-select -p 2>/dev/null)
TESTING_PLUGINS := $(if $(filter /Library/Developer/CommandLineTools,$(DEVELOPER_DIR_SELECTED)),$(wildcard /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing),)
TEST_FLAGS := $(if $(TESTING_PLUGINS),-Xswiftc -plugin-path -Xswiftc $(TESTING_PLUGINS),)

test:
	swift test --scratch-path "$(SCRATCH)" $(TEST_FLAGS)

# 업데이터와 같은 관문: dist의 세 앱이 서명 검증과 --selftest를 통과해야 한다.
selftest:
	codesign --verify --deep --strict "$(CLAUDE_APP)"
	codesign --verify --deep --strict "$(CODEX_APP)"
	codesign --verify --deep --strict "$(AGY_APP)"
	"$(CLAUDE_APP)/Contents/MacOS/$(CLAUDE_EXE)" --selftest
	"$(CODEX_APP)/Contents/MacOS/$(CODEX_EXE)" --selftest
	"$(AGY_APP)/Contents/MacOS/$(AGY_EXE)" --selftest

# 릴리스 자산: dist/release/ClaudeUsageBar.zip, CodexUsageBar.zip, AgyUsageBar.zip, SHA256SUMS (make apps 다음에 실행)
release-assets:
	@scripts/release-assets.sh "$(RELEASE_DIR)" "$(CLAUDE_APP)" $(CLAUDE_EXE) "$(CODEX_APP)" $(CODEX_EXE) "$(AGY_APP)" $(AGY_EXE)

# 태그가 VERSION과 같은지 확인: make release-check TAG=v1.2.3
release-check:
	@scripts/check-tag.sh "$(TAG)"

install: apps
	@mkdir -p "$(INSTALLDIR)"
	@-pkill -x $(CLAUDE_EXE) 2>/dev/null; pkill -x $(CODEX_EXE) 2>/dev/null; pkill -x $(AGY_EXE) 2>/dev/null; sleep 1; true
	@scripts/install-app.sh "$(CLAUDE_APP)" "$(INSTALLDIR)"
	@scripts/install-app.sh "$(CODEX_APP)" "$(INSTALLDIR)"
	@scripts/install-app.sh "$(AGY_APP)" "$(INSTALLDIR)"

# agy 앱만 설치 (Claude·Codex 앱은 그대로 둠)
install-agy: apps
	@mkdir -p "$(INSTALLDIR)"
	@-pkill -x $(AGY_EXE) 2>/dev/null; sleep 1; true
	@scripts/install-app.sh "$(AGY_APP)" "$(INSTALLDIR)"

uninstall:
	@-pkill -x $(CLAUDE_EXE) 2>/dev/null; pkill -x $(CODEX_EXE) 2>/dev/null; pkill -x $(AGY_EXE) 2>/dev/null; true
	@scripts/uninstall-app.sh "$(INSTALLDIR)/Claude 사용량.app"
	@scripts/uninstall-app.sh "$(INSTALLDIR)/Codex 사용량.app"
	@scripts/uninstall-app.sh "$(INSTALLDIR)/agy 사용량.app"

run-claude:
	open "$(INSTALLDIR)/Claude 사용량.app"

run-codex:
	open "$(INSTALLDIR)/Codex 사용량.app"

run-agy:
	open "$(INSTALLDIR)/agy 사용량.app"

clean:
	@scripts/clean.sh "$(DIST)" "$(SCRATCH)"
