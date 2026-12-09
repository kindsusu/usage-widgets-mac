# 맥 메뉴 막대 사용량 위젯 — 설계 계약

Two menu bar apps, **ClaudeUsageBar** and **CodexUsageBar**, built from one Swift package with a shared `UsageCore`.
Approved mockup: `docs/design-mockup.html` (open in a browser; plan switcher at the top). Screen captures: `docs/captures/*.png`, source `docs/macbook-capture.html`.
Shared types are in `Sources/UsageCore/Model.swift`. Do not change their public shape without telling the main session.

## Platform
- macOS 14+, SwiftPM, Command Line Tools only (no Xcode, no WidgetKit, no asset catalogs). AppKit + SwiftUI.
- Each app is `LSUIElement` (no Dock icon). One `NSStatusItem` per app.
- Swift language mode 5 (set in Package.swift). Tests use swift-testing (`import Testing`), not XCTest.

## Menu bar item (NSStatusItem)
- Height 22 pt content. Fixed width: **98 pt** default, **56 pt** narrow (user toggle in the right-click menu). Width never changes with data.
- Layout left→right: mark (14 pt) then up to two rows. Each row 10 pt tall, 2 pt gap: label column 14 pt (9 pt medium, centred in the column so `주`, `F`, `5h` share one vertical axis), bar 28×3 pt, value column 24 pt (9 pt semibold, tabular digits, right aligned).
- One row only: single row 14 pt tall, value 11 pt, vertically centred, same total width.
- Narrow: mark + one row, laid out as label+bar on top (9 pt) and value centred underneath (12 pt).
- Marks are **coloured** (not template images) and the same visual size:
  - Claude: pixel critter, body `#D97757`, eyes `#1a1410`. SVG path (24-unit box) `M5 6h14v2h1v6h-1v2H5v-2H4V8h1zM7.5 9v3h1.5V9zM15 9v3h1.5V9zM5.5 16h1.5v3H5.5zM8 16h1.5v3H8zM14.5 16H16v3h-1.5zM17 16h1.5v3H17z` drawn with viewBox `3.5 4 17 17` (cropped so it matches Codex's size), eyes drawn as `M7.5 9h1.5v3H7.5zM15 9h1.5v3H15z` in the eye colour.
  - Codex: glyph path from `docs/design-mockup.html` (`const CODEX=`), viewBox `0 0 24 24`, linear gradient top-left→bottom-right `#B1A7FF` → `#7A9DFF` (0.5) → `#3941FF`.
  - Rendering SVG strings through `NSImage(data:)` works on this Mac (verified, gradients included); set `image.size` explicitly.
- Text colour follows the menu bar appearance (`NSStatusBarButton.effectiveAppearance`): light `#172033`, dark `#f3f6fb`. Track: light `#17203326`, dark `#f3f6fb30`.
- Bar fill by **remaining** %: >50 green, ≤50 amber, ≤20 red. Tokens light/dark: green `#18864b`/`#47c77d`, amber `#c27612`/`#e6a842`, red `#c53532`/`#ff716c`.
- The value slot always shows remaining %, however low. The reset time is in the accessibility label and popover. (Until 2026-12-07 a row at ≤20 % showed the countdown to reset instead, e.g. `2일`; the user read it as days left and asked for % back.)
- Error states keep the last good rows and put a small glyph under the mark: stale `◷`, error `×`, rate-limited `Ⅱ`. With no data at all the rows area shows a short word: `로그인`, `설정`, `한도 없음`.
- Accessibility label (VoiceOver only; the tooltip was removed 2026-12-09 because the 30 s redraw kept popping it up beside the pointer): `Claude 사용량, Max(5x), 5시간 64% 남음, 여유, 42분 후 초기화, 주간 전체 49% 남음, 주의, 2일 2시간 후 초기화`.

### Which windows go in the menu bar
- **Claude**: if a `5h` window exists (plans below Ultra) → exactly two rows, top `5h`, bottom `weekly`. If there is no `5h` (Ultra) → top `weekly`, bottom `weekly-Fable`. Never any other window, never a `+N` cue. Order is fixed, not sorted. Narrow: the one of those two with less remaining.
- **Codex**: all returned windows sorted by remaining ascending (tie: later reset first, then id). Top two shown (narrow: one). Hidden count shown as `+N` under the mark (mark shrinks to 12 pt when a cue is present).

## Popover (left click)
- Transient `NSPopover`, ~320 pt wide, SwiftUI content, closes on outside click / Esc.
- Header: mark 18 pt, `Claude 사용량` / `Codex 사용량`, plan badge (raw string, ellipsised, never wraps), `•••` (opens the same menu), `×`.
- Order: Claude = menu bar windows first (in menu bar order) then the rest; Codex = sorted as above. Every returned window gets a meter: name, state word + glyph (`여유`, `△ 주의`, `! 임박`, `× 소진`), big remaining %, 5 pt bar, `초기화 42분 후 · 오늘 19:16`.
- Extras lines under the meters. Footer: `방금 확인` / `마지막 확인 8분 전` and a `새로고침` button.
- State callouts at the top with the action to take (see mockup texts): 업데이트 지연, 조회 오류, 로그인 필요 (`Claude Code에서 로그인하세요` + button), 요청 제한 (`2분 후 자동 재시도`), 처음 설정 (Claude: Keychain/CLI login guidance; Codex: `Codex를 찾을 수 없습니다…`).
- Plan or window-set change (compare plan + set of window ids) after the first successful read → one-time notice `Ultra 요금제로 변경됨 · 한도 2개`, dismissable. First read is just the baseline.

## Right-click menu (also from `•••`)
새로고침 (⌘R) · 메뉴 막대 폭: 기본 / 좁게 · 바탕화면 카드 표시 (default off) · 로그인 시 열기 (SMAppService.mainApp) · `<앱> 앱 켤 때만 표시` (see "Companion mode") · 구분선 · 종료 (⌘Q). Settings persist in UserDefaults.

## Desktop card (v1, off by default)
A small non-activating floating `NSPanel` at desktop level showing the same SwiftUI content as the popover (without header buttons), draggable, position remembered.

## Refresh policy
- Poll every **180 s** (60 s caused 429s). Manual refresh allowed but not faster than 30 s.
- On `rateLimited(retryAfter)` use it if >0, else back off 180 → 360 → 720 s (cap 15 min); reset after a success.
- Errors keep the last snapshot visible, marked stale after 2 missed polls.
- Wake from sleep → refresh once.

## Data sources
- `ClaudeSource` (`Sources/UsageCore/Claude/`): token from macOS Keychain generic password service `Claude Code-credentials` via `/usr/bin/security find-generic-password -s "Claude Code-credentials" -w`, JSON `claudeAiOauth{accessToken, refreshToken, expiresAt(ms), …}`. **Never log the token or the item JSON, never put them in error messages, never store them anywhere but that one Keychain item.** On this Mac the item may have no `claudeAiOauth` (only Claude desktop app entries) → `needsSetup(ClaudeMessages.loginWithCLI)`. In that state (item readable, no login yet) the app re-checks the Keychain every 180 s (same as polling, never faster) with no network call, so a new CLI login shows up by itself; after a denied Keychain prompt it waits for a manual refresh or wake.
  - **Token self-refresh (user decision 2026-12-05, reverses the earlier read-only rule).** The user rarely runs the CLI and the Claude desktop app does not extend the CLI login, so `ClaudeTokenRefresher` (`ClaudeTokenRefresher.swift`) refreshes the ~8 h access token itself and writes rotated tokens back. Ported from the Windows widget's logic.
    - When: before a usage call if `expiresAt <= now + 60 s` (later than the CLI on purpose, to reduce races), and once after a usage 401/403 (then the usage call is retried once; a second 401/403 → `needsLogin(relogin)`). A valid token never causes a POST.
    - `POST https://platform.claude.com/v1/oauth/token`, JSON `{"grant_type":"refresh_token","refresh_token":…,"client_id":"9d1c250a-e61b-44d9-88ed-5944d1962f5e"}`, Content-Type/Accept JSON, User-Agent `usage-widgets-mac`, 30 s timeout, ephemeral URLSession. Response `access_token`, optional `refresh_token` (rotation: replaces the old one, which is dead from then on), `expires_in` (default 28800 s) → `expiresAt = now + expires_in`.
    - CLI locks in `$CLAUDE_CONFIG_DIR` or `~/.claude` (directory locks, acquire = `mkdir`): `.oauth_refresh.lock` (stale after 60 s) around the POST — if fresh and held by someone else, no POST this round (transient `.failed`, next poll re-reads the Keychain); `.storage-write.lock` (stale after 15 s) around the write — wait up to ~3 s, else keep the set pending. Stale locks are removed and retried once; always released. `.oauth_refresh.lock.owner` is never touched; a missing config directory is never created.
    - Inside the refresh lock the Keychain is read again; a token valid for more than 60 s there is used without a POST.
    - Write: inside the write lock re-read the full item JSON, replace only `claudeAiOauth.accessToken/refreshToken/expiresAt` (every other key, e.g. `scopes`, `subscriptionType`, `mcpOAuth`, `trustedDeviceToken`, unknown keys, kept), then `/usr/bin/security -i` with the stdin line `add-generic-password -U -a "<acct>" -s "Claude Code-credentials" -X "<lowercase hex>"` exactly like the CLI (non-ASCII escaped as `\uXXXX` first); argv fallback when the line exceeds 4032 characters. Always through `/usr/bin/security` (the item's ACL trusts it), never SecItem APIs. `acct` comes from the item's attributes (`find-generic-password` without `-w`), else `NSUserName()`. Read back and compare the refresh token; a mismatch counts as a failed save. No `claudeAiOauth` in the item (logged out) → no write, pending dropped.
    - Pending: a minted set that could not be saved is kept in memory and re-saved on every poll until it lands. `pickEffective(keychain:pending:)`: the Keychain wins when there is no pending set, it has the same refresh token, or a different one expiring no earlier; otherwise pending wins.
    - 400/401/403 from the token endpoint: that refresh token is dead (only its SHA-256 is kept in memory) and is never POSTed again. Wait 5 s, re-read the Keychain: a different refresh token (CLI rotated, user re-logged in) is used; otherwise `needsLogin("Claude 로그인이 만료됐습니다. 터미널에서 claude auth login")`. A different refresh token in the Keychain clears the dead state.
    - 429/5xx from the token endpoint: no POST for max(Retry-After, 900 s), status `.failed("토큰 갱신을 잠시 미룹니다 …")`. Network errors: transient `.failed`. Neither is ever `needsLogin`.
    - One refresh at a time per process (async FIFO gate), off the main thread. Buffers holding the item JSON, request and response bodies are zeroed after use.
  - `GET https://api.anthropic.com/api/oauth/usage`, headers `Authorization: Bearer …`, `anthropic-beta: oauth-2025-04-20`. Fields: `five_hour{utilization,resets_at}`, `seven_day{…}`, `seven_day_sonnet` (legacy fallback), `limits[]` (`kind` `weekly_all` / `weekly_scoped` with `percent`, `resets_at`, `scope.model.display_name`), `extra_usage.is_enabled`.
  - `GET https://api.anthropic.com/api/oauth/profile` → `organization.plan_display_name` + `rate_limit_tier` (`…max_5x` → `Max(5x)`, `…max_20x` → `Max(20x)`; Ultra stays `Ultra`). Re-read every 6 h and whenever the returned window-id set changes.
  - Reference implementation (Python, Windows): `widget.pyw` lines 7880–8030 in the claude-usage-widget-WinOS repo.
- `CodexSource` (`Sources/UsageCore/Codex/`): spawn `codex app-server` (stdio JSON-lines JSON-RPC). Find the binary in: `$PATH`, `/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex`, `/Applications/Codex.app/Contents/Resources/codex`, `/opt/homebrew/bin/codex`, `/usr/local/bin/codex`, `~/.local/bin/codex`. Not found → `needsSetup`.
  - `initialize` {clientInfo{name,title,version}, capabilities{experimentalApi:true}} → notify `initialized` → `account/rateLimits/read` (params null). Timeout 15 s, always terminate the process.
  - Result: `rateLimits{primary,secondary{usedPercent, windowDurationMins, resetsAt(epoch s)}, credits{hasCredits,unlimited,balance}, planType, limitId}`, `rateLimitsByLimitId{<id>: same shape}`, `rateLimitResetCredits.availableCount`.
  - `planType` is shown **raw** (this Mac returns `prolite`, which only has a weekly window). Unknown values pass through unchanged.

## Not in v1
Pets, opacity/scale, mini mode (v1.1), notifications. (Token self-refresh moved into v1 on 2026-12-05, see Data sources.)

## Placement: left of the notch
On a notched MacBook a crowded right side makes macOS hide new status items behind the notch (measured: our item window at x=980, not on screen). `NSStatusItem` can only live on the right, so left placement uses a panel instead.
- Right-click menu (also from `•••`): `위치` → `오른쪽 (기본)` / `노치 왼쪽` (radio). Saved in UserDefaults key `placement` (`right` | `notchLeft`). Default right: behaviour unchanged.
- Left mode: a borderless, non-activating `NSPanel` (`NotchPanel`, `Sources/UsageCore/UI/NotchPanel.swift`) in the menu bar strip, holding the same `StatusItemView` drawing (98 / 56 pt wide, 22 pt content centred in the menu bar height). Clear background, no shadow, level `.statusBar` (25, one above the menu bar window at kCGMainMenuWindowLevel 24), `[.canJoinAllSpaces, .stationary, .ignoresCycle]` and **not** `.fullScreenAuxiliary` (full-screen apps hide the menu bar, the panel must not cover them), `hidesOnDeactivate = false`, `becomesKeyOnlyIfNeeded`.
- In left mode the status item is hidden (`isVisible = false`). Length 0 is not enough: macOS still keeps ~16 pt for it and draws a clipped slice of the mark there (seen 2026-12-06 as a ghost left of the Codex item). With the item hidden, the panel takes the system light/dark setting as `vibrantDark` / `vibrantLight` and follows `NSApp.effectiveAppearance` changes. Known limit: if the wallpaper makes the menu bar the opposite tint of the system appearance, the panel text will not follow it.
- Frame (pure, `NotchLayout` in `Sources/UsageCore/App/NotchPlacement.swift`): screen = one with `auxiliaryTopLeftArea`, built-in display first. Menu bar height = `frame.maxY − visibleFrame.maxY` (33 pt on this Mac; when 0, e.g. auto-hide, the notch height `safeAreaInsets.top`). `y = screen top − menu bar height`, `x = screen.minX + auxiliaryTopLeftArea.width − 6 − width − slot offset`, height = menu bar height.
- Slots: Claude is always nearest the notch. Codex sits immediately left of Claude (offset = Claude's width + 6) when Claude is in left mode and running, else nearest the notch itself.
- Shared state: `UserDefaults(suiteName: "com.kindsusu.usagebar.shared")`, keys `<app>.leftActive` (panel currently shown), `<app>.width`, `<app>.pid`. After a change the app posts the distributed notification `com.kindsusu.usagebar.placementChanged`. A published pid only counts while that process is alive and runs the matching executable.
- Re-place (coalesced 0.25 s) on: that notification, `NSApplication.didChangeScreenParametersNotification`, wake, active-space change, NSWorkspace did-launch/did-terminate. NSWorkspace does not report LSUIElement apps, so Codex also watches Claude's pid (`DispatchSource` process exit) to move back after Claude quits or crashes. SIGTERM (`pkill`) quits normally so the slot is released.
- No notched screen (external display only, lid closed): fall back to the normal status item automatically; the saved choice stays `notchLeft` and the `위치` menu shows `노치가 있는 화면이 없어 오른쪽에 표시 중`.
- Left click opens the same popover anchored under the panel; right click (or ⌃-click) pops up the same menu under it. The panel draws a soft pressed highlight while either is open. Accessibility label is the status item's (role button; press = popover, show menu = menu).
- ⌘-drag (like the system's own status items): the panel follows the mouse horizontally (kept on screen, 70 % opaque, popover closed) and re-placement is paused while dragging. Released with its centre on or right of the notch's left edge → placement saved as `right`, same as the menu; released anywhere else → snaps back to its slot. A ⌘-click that moves < 3 pt does nothing. Pure parts: `NotchLayout.dragOriginX`, `NotchLayout.dropPlacement`. There is no drag from the right side to the left: on macOS 27 the status items are not windows of our process (the on-screen window list shows none for any right-side item, ours included), so ⌘-drag there happens inside the system and the app is never told where the icon was dropped. Use the menu. The panel sets `ignoresMouseEvents = false` and paints a 0.4 % black fill: a clear window otherwise lets clicks on fully transparent pixels fall through to the menu bar, which left the gaps between Claude's thin glyphs dead (seen 2026-12-06). The `위치` menu shows the hint `⌘ 드래그로 노치 너머에 놓으면 오른쪽으로` while the panel is shown.
- Debug: `USAGE_PLACEMENT=left|right` forces the placement for one run without saving and prints the panel frame on each change; `USAGE_SNAPSHOT` also prints `placement:` and `notch panel:` lines. Example: `USAGE_FIXTURE=claude-ultra USAGE_PLACEMENT=left .build/debug/ClaudeUsageBar` → `notch panel: (667.0, 1084.0, 98.0, 33.0) … onScreen=true level=25`.
- Known trade-off: the panel sits on top of the menu bar. If the frontmost app's menu titles reach that area (many or long menus), the panel covers their right end; switch back to `오른쪽` for such apps. With an auto-hidden menu bar the panel stays visible in the strip next to the notch.

## Companion mode ("앱 켤 때만 표시")
- UserDefaults `showOnlyWithApp` (Bool, default off). Companion bundle ids (`Companion.bundleIDs`): Claude → `com.anthropic.claudefordesktop`; Codex → `com.openai.codex` (shipped as `/Applications/ChatGPT.app` on this Mac, checked 2026-12-07).
- macOS cannot launch an app when another launches, so the widget starts at login and hides while the companion is not running: status item `isVisible = false`, notch panel hidden (and `leftActive = false` published, so the other widget takes the slot next to the notch), desktop card hidden, popover closed.
- Polling pauses while hidden (`UsageController.setPaused`: timer cancelled, `refresh` ignored, nothing rescheduled). On resume it polls at once only if the last attempt is ≥ `RefreshPolicy.interval` (180 s) old, else when that interval is up (`RefreshPolicy.resumeWait`), so launch/quit cycles never poll faster than the 180 s rule.
- Triggers: `NSWorkspace` did-launch / did-terminate for the companion bundle id (regular apps are reported), checked once at launch from `runningApplications`.
- Turning the mode on registers the login item if needed (also at launch when the setting was written by hand); turning `로그인 시 열기` off turns the mode off.
- Reopening the widget app by hand (`applicationShouldHandleReopen`) while hidden shows it until the companion next launches or quits, so the menu stays reachable.
- Checks: `USAGE_COMPANION=0|1` (this run only; fixture and snapshot runs default to off) and `USAGE_COMPANION_ID=<bundle id>`. Verified 2026-12-07 with Calculator as the companion in both placements: hidden + paused → launch: shown + polling → quit: hidden + paused. Do not verify by quitting the Claude desktop app: Claude Code sessions run inside it.

