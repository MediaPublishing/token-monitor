# Capacity accuracy review, 2026-12-12

Baseline: MediaPublishing/token-monitor main, commit `47213d6a575d`.
References below are relative to that tree. This is a focused review, not a
certification of provider layouts, security, or release readiness.

## Findings and acceptance

- High, `Sources/TokenMonitorCore/Parsers.swift:810`: OpenCode treats explicit
  "5 % verbleibend" as used, reporting 95% remaining. At lines 704, 782 and
  906 the text paths also accept signed fragments or values above 100. Reject
  impossible readings and preserve the direction of percentages in both the
  popover and menu scores. A page without any valid quota must not succeed.
- High, `Parsers.swift:758`: the Claude section boundary list omits "Sonnet",
  "Opus" and localized add-on headings. A loading All models section can
  borrow their percentage and reset. Stop there and retry instead.
- Medium, `Sources/TokenMonitorCore/AnalyticsLogScanner.swift:19,65,95`:
  cumulative Codex baselines can cross session IDs in a single log. Malformed
  counters can also disappear from both providers without an omission marker.
  Keep separate baselines, flag unreadable usage and ignore non-usage records.
- Medium, `Sources/TokenMonitorApp/AppDelegate.swift:481` and
  `DashboardPopoverView.swift:235`: cached values can look green during a
  retry or in a stale dashboard. Keep the last reading visible in a neutral
  tint until refresh succeeds. No changes to quotas, timers or login state.

## Follow-up feature contract

Replace the generic Healthy badge in the capacity view when a successfully
read account has a low or exhausted primary limit. Name the limiting window.
Use the existing red range (below 25%); at 25% show no low warning. A valid
empty response is not a green capacity signal. No model add-on, credit balance
or local log total should imply an account-wide warning. Stale, refreshing and
sign-in states take precedence. Check the actual SwiftUI account row with
synthetic data, including a long account name and dark appearance.

## Boundaries and remaining review items

- `SessionCoordinator.swift:15` uses one default WebKit store for primaries
  and separate stores for additional accounts. `ClaudeUsageAPI.swift:10`
  limits structured reads to same-origin provider requests. DOM parsing
  after redirects (`ServiceSessionController.swift:372,481`) is less strict:
  check supported provider destinations separately before tightening it so
  login redirects and legitimate alternate usage routes keep working.
- `DiagnosticsStore.swift:24` redacts page text before persistence. Analytics
  is opt-in; `AnalyticsLogScanner.swift:159` targets local JSONL logs, with file
  and byte limits. Counts represent recorded activity, not subscription usage.
  No credentials, real logs or provider sessions are needed for this review.
- `DashboardState.swift:80` retains the last snapshot on failure. A successful
  connection is distinct from available capacity. Settings should continue to
  describe the connection. No new permission, storage or network call is needed.
- `.github/workflows/ci.yml:52` runs verifier help, not public acceptance;
  `AppSourceBehaviorTests.swift:217` checks source strings rather than actual
  pixels. Exercise release-independent synthetic rendering locally. The active
  checkout's separate download-verifier work is outside this branch.

## Local verification

- The default SDK failed to load SwiftUIMacros on this host. Following the
  project's SDK fallback, ran `swift test --sdk /Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk --build-system native --disable-automatic-resolution --jobs 6`.
  Baseline: 180 tests passed. The new parser and analytics cases failed before
  the fix (30 assertion issues), including 95% instead of 5% and 220 instead
  of 380 synthetic tokens. After the fix: 185 passed in 21 suites.
- `bash scripts/check-menu-bar-rendering.sh`: 514 native renders passed.
  Synthetic accounts only. No live sign-in, provider refresh, installed app,
  update service, release, production data or hosted CI was exercised.

## Feature verification

This branch builds on fix commit `dd533b733b17`. Apply the fix first. No new
dependency, external notification, API key or permission is required. The
capacity badge and menu tooltip identify the tightest primary session, weekly
or monthly limit; the account connection state in Settings is unchanged.

- Reproduce with `bash scripts/check-menu-bar-rendering.sh` on macOS. It
  checks threshold, exhaustion, missing data, add-on, stale and retry cases
  and writes `capacity-notices-{light,dark}.png` under
  `.build/menu-bar-proof/images/`. Both native account views were inspected
  at 488 pt light and 400 pt dark. The badge remained readable next to a
  truncated account name. All 514 menu renders passed again.
- A fresh dependency build ran out of disk space. Recompiled the feature
  core and all test sources with swiftc and the same 26.5 SDK, reusing the
  fix build's Swift Testing dependencies, fixture bundle and generated test
  runner. `.build/feature-tests --testing-library swift-testing` passed 188
  tests in 22 suites. Repeat the normal SwiftPM command above on a clean
  machine with sufficient space before release. Native QA uses the production
  SwiftUI row and status renderer with a synthetic model, not live providers
  or a manual hover on the installed app.
