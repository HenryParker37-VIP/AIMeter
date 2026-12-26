# Changelog

## 2.8.0 — 2026-12-26
- Check official Codex and Claude pricing daily and cache successful results separately.
- Discover supported new models, retain dated prices and update existing estimates automatically.
- Compare provider tables and run manual checks in Settings → Costs.

## 2.7.1 — 2026-12-26
- Restored Claude quota parsing for the new bare percentages, promotional badges and elapsed time labels. Removed capture of page text in diagnostics.

## 2.7.0 — 2026-12-26
- Added GPT-6.3 Astra, Claude Opus 5.6 and Sonnet 5.6 pricing. Refreshed featured Claude models and retained historical rates. Existing usage is repriced locally.
- Applied OpenAI Standard long-context rates above 272,000 input tokens including cached input for GPT-6.3 Astra, 6.2 Sol, 6.1 Terra and 6 Luna. Thread-only estimates still use standard short rates because request lengths are unavailable.
- Sources checked on December 26 — [OpenAI](https://developers.openai.com/api/docs/pricing), [Anthropic](https://platform.claude.com/docs/en/about-claude/pricing), [Claude fast mode](https://platform.claude.com/docs/en/build-with-claude/fast-mode).

## 2.6.1 — 2026-12-18
- Claude quota stuck ("--", "Updated 9d ago", "claude.ai sync: not readable"): an expired claude.ai session redirects to /logout → /login; that redirect cancelled the load and was reported as "not readable". It is now detected as **session expired — sign in again**, with a Sign in… button; sync runs as soon as the usage page loads after signing in.
- Usage-page parser accepts more layouts (title and % on one line, "Used 63%"), waits up to ~20 s for the page, and saves the page text locally (diagnostics/claude-web-usage-last.txt) when it still can't read it. Retry button on errors.
- Popover notes when Claude Code's status line runs but sends no rate limits (API key / gateway sign-in).
- OpenAI price list: GPT-6.2 Sol and GPT-6.2 Astra added (Codex threads on 6.2 Sol now get a USD estimate).
- Self-test reports quota diagnostics per Claude profile (status-line command, newest snapshot with/without limits, web sync state).

## 2.6.0 — 2026-11-21
- "All Codex threads" now shows an estimated USD. Codex keeps one token total per thread, so the input/cached/output split is borrowed from this Mac's session logs (same model, else all-models average) and priced at the OpenAI list price in force on the thread's last-update day. Models with no known price are excluded and listed (marked *).
- OpenAI price list: GPT-5.6 Luna / Terra / Sol added with dated rules (Luna/Terra cut 2026-07-30; Sol promo 2026-08-21 → 2026-11-30). Older GPT-5.x (5.5, 5.4, 5.3-codex…) stay unpriced.
- Hover any money amount to see it in the other currency (USD ↔ VND), with the rate and its source in the tooltip.
- USD→VND rate fetched automatically (open.er-api.com, fallback currency-api on jsDelivr), every 6 h; manual rate kept as fallback or as Manual mode. Settings › Costs.

## 2.5.1 — 2026-11-15
- ⌃⇧X fix: hot key registered on the event dispatcher target; if the menu-bar popover cannot be opened programmatically, the same dashboard opens in a floating panel at the top-right. Diagnostics (press count, last action) in Settings › General.

## 2.5.0 — 2026-11-15
- Codex-style display: quota shown as **% remaining** with bars that deplete (Claude and Codex). Alerts configured as "remaining drops to". Switch back to % used in Settings.

## 2.4.0 — 2026-11-15
- Claude account sync: reads claude.ai/settings/usage in AI Meter's own web view after you sign in there (current session, weekly, Fable). Every 5 min; newest snapshot wins vs Claude Code status line. No cookie/token access.

## 2.3.0 — 2026-11-15
- Global shortcut **⌃⇧X** toggles the AI Meter popover from any app (Carbon hot key, no extra permissions). On/off in Settings › General.

## 2.2.1 — 2026-11-15
- Executable renamed to `AIMeter`; project folder renamed to `~/Projects/AIMeter`.

## 2.2.0 — 2026-11-15
- Renamed to **AI Meter** (`/Applications/AI Meter.app`). Same bundle id, so settings, history and status-line integration carry over. Old bundle kept in backups/.

## 2.1.0 — 2026-11-15
- Codex live quota via the official `codex app-server` (initialize → account/rateLimits/read), protocol verified by Benny on codex-cli 0.154.0. Auto mode pauses while Codex Meter runs (no double polling).
- Codex thread ledger from `~/.codex/state_*.sqlite` (the source of Codex Meter's "All local logs"), read-only, tokens only (no USD — no input/output split exists).
- Newest official snapshot wins (live vs logs); source shown in the dashboard.

## 2.0.1 — 2026-11-15
- Lower peak memory during first large Codex import (autorelease per line): 299 MB → 195 MB.

## 2.0.0 — 2026-11-15 — AI Meter
- Unified dashboard: `[ Codex Meter | Claude Meter ]` switcher inside the same popover (Benny / Clarry).
- New independent Codex provider: reads ~/.codex session logs (token_usage_record, rate_limits), own actor + database, OpenAI price list.
- Menu bar modes: follow tab, AI Meter compact, Codex focus, Claude focus, dual; % used or % remaining.
- Per-provider notifications, quiet mode, cooldown; messages state used and remaining.
- Analytics window switches provider; Settings › Providers; rollback copy on every install.

## 1.1.0 — 2026-11-14

- Models tab always shows the Claude lineup: **Opus 5.5, Fable 5.2, Sonnet 5.5, Haiku 5.5** (with API price when unused).
- Non-Claude models (e.g. Gemini via a gateway) are hidden by default everywhere; toggle in Settings → Monitoring → Models.
- Current model card prefers the latest Claude model.

## 1.0.0 — 2026-11-14

First release.

- **Menu bar app.** Gauge icon with configurable label: icon only, 5h, weekly, both, model, or compact. Option to hide percentages.
- **Popover.**
  - 5-hour and weekly quota cards with official reset countdowns, plus stale and reset states.
  - Other reported windows.
  - Current model and context.
  - Token summary with estimated API value.
  - Billed spending shown as Not available.
  - Models tab and Activity tab.
- **Analytics window.**
  - Swift Charts: tokens by model, estimated value, cache efficiency, top projects.
  - Drill-down: Overview → Model → Project → Session.
  - Ranges: Today, 24h, 7d, 30d, All, Custom. Grouping by hour, day, week or month.
- **Monitoring.**
  - FSEvents with incremental JSONL reads.
  - Dedupe by message and request id.
  - Truncation and rotation detection.
  - Reconciliation timer and wake handling.
- **Status-line integration.** Opt-in helper that chains your existing status line, with backup and exact restore.
- **Pricing.** Bundled and versioned Anthropic price list (2026-11-14) including:
  - 5m and 1h cache writes
  - per-model cache-read multipliers
  - Haiku 5.5 >100k tier
  - fast mode
  - US residency
- **Notifications.** Thresholds at 50/75/90/95/100 %, a reset notice, no repeats, and nothing sent from stale data.
- **Settings.** Launch at login (SMAppService), theme, refresh, retention, USD/VND with a manual rate, CSV/JSON export, re-price, re-import, clear cache, diagnostics.
- **`--self-test` mode** for real-data validation.
