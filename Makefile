# 사용량 위젯 (메뉴바 앱 2종) 패키징. Command Line Tools만으로 동작.
SCRATCH    ?= .build
CONFIG     ?= release
DIST       ?= dist
INSTALLDIR ?= $(HOME)/Applications

CLAUDE_EXE := ClaudeUsageBar
CODEX_EXE  := CodexUsageBar
CLAUDE_APP := $(DIST)/Claude 사용량.app
CODEX_APP  := $(DIST)/Codex 사용량.app

.PHONY: all apps build test install uninstall run-claude run-codex clean

all: apps

BINPATH = $(shell swift build -c $(CONFIG) --scratch-path "$(SCRATCH)" --show-bin-path 2>/dev/null)

apps: build
	@scripts/assemble-app.sh "$(BINPATH)/$(CLAUDE_EXE)" packaging/$(CLAUDE_EXE)-Info.plist claude "$(CLAUDE_APP)" $(CLAUDE_EXE)
	@scripts/assemble-app.sh "$(BINPATH)/$(CODEX_EXE)" packaging/$(CODEX_EXE)-Info.plist codex "$(CODEX_APP)" $(CODEX_EXE)

build:
	swift build -c $(CONFIG) --scratch-path "$(SCRATCH)"

# Command Line Tools만 있으면 swift-testing 매크로 플러그인 경로를 직접 알려 줘야 한다.
TESTING_PLUGINS := $(wildcard /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing)
TEST_FLAGS := $(if $(TESTING_PLUGINS),-Xswiftc -plugin-path -Xswiftc $(TESTING_PLUGINS),)

test:
	swift test --scratch-path "$(SCRATCH)" $(TEST_FLAGS)

install: apps
	@mkdir -p "$(INSTALLDIR)"
	@-pkill -x $(CLAUDE_EXE) 2>/dev/null; pkill -x $(CODEX_EXE) 2>/dev/null; sleep 1; true
	@scripts/install-app.sh "$(CLAUDE_APP)" "$(INSTALLDIR)"
	@scripts/install-app.sh "$(CODEX_APP)" "$(INSTALLDIR)"

uninstall:
	@-pkill -x $(CLAUDE_EXE) 2>/dev/null; pkill -x $(CODEX_EXE) 2>/dev/null; true
	@scripts/uninstall-app.sh "$(INSTALLDIR)/Claude 사용량.app"
	@scripts/uninstall-app.sh "$(INSTALLDIR)/Codex 사용량.app"

run-claude:
	open "$(INSTALLDIR)/Claude 사용량.app"

run-codex:
	open "$(INSTALLDIR)/Codex 사용량.app"

clean:
	@scripts/clean.sh "$(DIST)" "$(SCRATCH)"
