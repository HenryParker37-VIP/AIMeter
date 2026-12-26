<img src="Resources/AppIcon-1024.png" alt="" width="92">

# AI Meter

A native macOS menu-bar monitor for **Codex and Claude Code**. See remaining session and weekly limits, reset times, recent sessions and estimated API costs without leaving your editor.

[Download the latest DMG](https://github.com/HenryParker37-VIP/AIMeter/releases/latest) · [Release history](CHANGELOG.md)

## Install

Requires macOS 14 or later. Release builds target Apple Silicon. Open the disk image and drag **AI Meter** to Applications. The app is ad-hoc signed and has no Apple notarization. macOS may block the downloaded build. You can also build from source with Xcode and Swift 5.9 or later.

```sh
git clone https://github.com/HenryParker37-VIP/AIMeter.git
cd AIMeter
bash scripts/build.sh
open "dist/AI Meter.app"
```

The script runs tests, packages the app and checks available local usage data in temporary databases. Use `bash scripts/build.sh --install` to replace a previous installation, keep a rollback copy and launch. The double-click build command also installs the app.

## Getting started

- Click the menu-bar gauge or use Control–Shift–X. Choose Codex or Claude. The Models view breaks down recorded tokens and costs.
- Codex reads local session logs and can query the installed Codex CLI for live limits. Thread totals without detailed logs use an estimated token mix.
- Claude reads local Claude Code transcripts. In **Settings → Monitoring**, enable the status-line integration or sign in to the optional claude.ai usage view. The helper backs up settings and chains a previous status line. Some account types omit subscription limits.
- Before uninstalling, remove the status-line integration in Monitoring and sign out of the optional account view.

## Automatic model and price updates

AI Meter checks the official [OpenAI standard text table](https://developers.openai.com/api/docs/pricing.md) and [Anthropic token pricing table](https://platform.claude.com/docs/en/about-claude/pricing.md) when first run and once a day while running. **Settings → Costs** shows each provider's last successful check, lets you refresh immediately and turns off scheduled checks. No API key is needed for the catalog.

New supported models become available for cost estimates without a new app build. Claude highlights the newest numeric versions of its featured families. Codex shows models in recorded activity. The first published price the app sees can fill gaps in existing logs. Later price changes take effect when observed locally. Previous rates stay available for older requests. Estimates can differ from bills, promotional prices, subscription limits and provider-specific charges.

If a check fails, the app continues using its local catalog and retries about hourly. A new table format, unknown model naming scheme or unsupported billing unit may require an app update. Unpriced events are excluded from cost totals. This mechanism downloads data only and never installs executable code.

## Privacy

Logs, settings, cached catalogs and usage databases stay on your Mac. Catalog requests go to the two documentation sites without prompts or usage records. Optional account sync uses a separate WebKit session. Live Codex limits use the local CLI. Automatic USD/VND rates use open.er-api.com or jsDelivr. Application data lives under `~/Library/Application Support/ClaudeMeter`. Build logs and exports can contain local metadata. Review them before sharing.

## Tests

```sh
swift test
AI_METER_LIVE_TEST=1 swift test --filter PriceFeedTests
```

The second command includes live checks against both official pricing pages.

AI Meter is an independent project and is unaffiliated with OpenAI and Anthropic.
