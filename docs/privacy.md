# Token Monitor Privacy

Last reviewed: 2026-11-14

Token Monitor is designed as a local macOS utility. It does not require a Token Monitor account and does not send usage data to Token Monitor server infrastructure.

In 1.0.57, optional Gemini and Grok Bot connections use separate WebKit stores.
Hiding a connected account changes display only. Forecast samples stay in
memory for up to an hour of recent observations. Alert thresholds and which
limits already notified are stored locally. Opt-in notifications can show
the provider and remaining percentages on the lock screen.

On an open dashboard after a failed read, Token Monitor can request the
public OpenAI or Claude status indicator without cookies, account IDs or
usage data. The status server receives a normal network request including
your IP address. Other providers link to their public status pages. Optional
automatic use of eligible free resets submits the action to the signed-in
provider in the final five minutes before expiry. It is off by default.

This document is a product privacy summary. It should be reviewed before being used as a formal App Store privacy policy. App Store privacy-label preparation lives in `docs/app-store-privacy-labels.md`.

## What The App Does

Token Monitor displays Claude, ChatGPT, and Codex usage status in a macOS menu bar app. To do that, it opens provider pages in embedded WebKit sessions after you sign in with those providers.

## Data Stored Locally

Token Monitor can store data on your Mac, including:

- Provider login sessions managed by WebKit.
- Last known usage snapshots.
- App settings such as refresh behavior, launch-at-login preference, and debug mode.
- Opt-in diagnostic files when debug mode is enabled.
- Optional project/topic assignments and token totals derived from local Codex and Claude Code logs when **Show analysis** is enabled.

## Optional Local Analysis

Project analysis is off by default. When enabled, Token Monitor reads supported local Codex and Claude Code session logs to aggregate recorded token usage by project or manually assigned topic. Expanded groups display local thread identifiers and any available titles. These records can be incomplete and are not a replacement for provider capacity limits. The app does not upload these logs, thread details, token totals or assignments to Token Monitor servers. Disable **Show analysis** to stop scanning; exclude either source in Settings. No pricing estimate or conversation-history timeline is generated.

## Data Sent To Token Monitor

Token Monitor does not send your usage data, account data, login sessions, diagnostics, or screenshots to Token Monitor server infrastructure.

## Third-Party Providers

When you sign in to Claude, ChatGPT, or Codex through Token Monitor, those pages are provided by their respective services. Their own privacy policies and account terms apply to those sessions.

Token Monitor is not affiliated with Anthropic, OpenAI, or Apple.

From 1.0.56, if Claude's usage page cannot be parsed, the same isolated account
WebKit session may issue up to two read-only same-origin usage requests, bounded
by a single deadline and response-size limit. The browser supplies its existing
session normally; Token Monitor does not import or extract authentication cookies
or tokens for this fallback. Raw organization responses stay in the page; only
whitelisted quota values and fixed outcomes pass to the app. Workspace identifiers
are not retained. Ambiguous workspaces are not selected arbitrarily. There is no
paid API key, inference call, provider write or external Token Monitor server.

## Debug Reports

Debug mode is off by default.

### Version 1.0.54 And Later

Version 1.0.54 replaces raw page previews with fixed
technical facts: page category and whether known limit headings, percentages, reset,
login or challenge markers were recognized. These markers are hints, not proof of
authentication or valid usage. New refresh records omit page text, chat titles,
URLs, dynamic page titles and free-form error messages. Account UUIDs remain only in
local records for retention; exported reports use numbered provider aliases instead
of UUIDs or configured account names. Update error strings and local installation
paths are not copied into the report.

`Save Debug Report` creates a private local file separately from the CPU-focused
`Save Performance Report`. Email/GitHub drafts use the same controlled renderer.
From 1.0.56, structured Claude fallback diagnostics add only a fixed outcome,
request stage and HTTP status code. They do not include API bodies, workspace
identifiers, account/plan names, quota percentages or reset dates.
Older JSON records are filtered on reading and again on export. Previously saved
raw JSON or text reports are **not** silently deleted or rewritten; old files should
not be shared. Disabling debugging stops new collection but does not remove old files.
No diagnostic data is uploaded automatically. The behavior below applies only to
version 1.0.53 and earlier.

### Version 1.0.53 And Earlier

When debug mode is enabled, Token Monitor can prepare report drafts for GitHub Issues or email. Drafts are opened for your review first. Do not share raw debug dumps publicly if they contain private account data, chat titles, budgets, balances, email addresses, or access tokens.

Starting with 1.0.53, refresh diagnostics retain the latest refresh and last terminal
failure separately for each account. These local records include a stable account ID;
the report can associate it with the account's configured name. Older provider-only
records remain readable but cannot be assigned to a particular account. A successful
refresh does not erase the retained failure. Existing files remain when debugging is
turned off, until you remove them. Reports include timestamps so a retained past failure
is not confused with the current state. This account identification applies to usage-page
debug reports, not the anonymous performance activity aliases described below.

Starting with 1.0.49, debug mode also enables a local performance recorder. It stores up to 300 own-process CPU/memory/thread/main-thread-delay measurements and 200 activity timings, using temporary reader aliases instead of account identifiers or names. Sustained own-process CPU over 80% at three consecutive samples can trigger a three-second native call-graph profile, at most once per ten minutes. Manual capture is available through **Save Performance Report**. The last automatic high-CPU call graph is retained separately so manual export cannot replace the evidence of a past spike.

The performance recorder does not collect page or chat contents, URLs, cookies, credentials, process environments or memory dumps. Native profile headers and binary-image lists are discarded, and user paths/email addresses in the call graph are redacted. Only the own app process is sampled; WebKit XPC usage is not attributed to an account. Sandboxed builds retain measurements without launching the external sampler. No elevated privileges are requested. A failed sampler reports its failure instead of changing system permissions.

Performance data remains locally under `Debug/Performance/`, with private directory/file permissions and a 512 KB archive cap. Up to two call graphs of 48,000 characters are retained across restart; temporary unredacted sampler output is cleared after processing. **Save Performance Report** writes the fixed local `Debug/performance-report.txt` for review and voluntary sharing. Nothing is uploaded automatically. Turning debug mode off stops the recorder and any active sampling; existing saved reports remain until you remove them.

## Public Issues

GitHub Issues are public. Parser/layout issues should use the structured issue form and include only sanitized details needed to reproduce the problem.

## Removing Local Data

To remove local Token Monitor data, quit Token Monitor and remove its app data from your macOS user Library. The exact storage paths can change between builds, so check the current app settings and Application Support folders before deleting anything.

## Contact

Use the public GitHub repository for support and sanitized bug reports:

```text
https://github.com/MediaPublishing/token-monitor/issues
```
