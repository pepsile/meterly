<p align="center">
  <img src="design/app-icon.svg" width="128" height="128" alt="Meterly Icon">
</p>

<h1 align="center">Meterly</h1>

<p align="center">
  <strong>macOS menu bar monitor for AI coding tools</strong><br>
  <a href="https://github.com/pepsile/meterly/releases/latest">Download Latest Release</a>
</p>

<p align="center">
  <strong>English</strong> · <a href="README.zh-CN.md">简体中文</a>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/platform-macOS_13+-black?style=flat-square&logo=apple&logoColor=white" alt="macOS 13+">
  <img src="https://img.shields.io/badge/collector-Windows-0078D6?style=flat-square" alt="Windows collector">
  <a href="https://github.com/pepsile/meterly/releases"><img src="https://img.shields.io/github/v/release/pepsile/meterly?style=flat-square&color=blue" alt="Release"></a>
  <img src="https://img.shields.io/badge/license-MIT-green?style=flat-square" alt="MIT License">
</p>

Meterly is a native macOS menu bar app that tracks token usage, response latency (TTFT), output speed, API-equivalent cost, and subscription quotas across 7 AI coding tools. It reads local session logs directly on your Mac, and supports headless background collectors on Windows and other machines so you can view multi-device usage in one place.

<p align="center">
  <img src="docs/images/panel-models-en.png" width="640" alt="Meterly main panel (sample data)">
</p>

## Supported Tools

| Tool | Tracked Metrics |
|------|-----------------|
| **Claude Code** | Tokens (input / output / cache), cost, quota, models |
| **Codex CLI** | Tokens, cost, quota, reset cards, sessions |
| **Gemini / Antigravity CLI** | Tokens, thinking tokens, cost, models, cross-device quota |
| **ZCode** | Tokens (input / output / cache / reasoning), cost, models |
| **Pi Coding Agent CLI** | Tokens, cost, cache hit rate, models, projects |
| **DeepSeek Harness** | Tokens (input / output / cache / reasoning), cost, models, projects |
| **OpenCode** | Tokens, cost, cache hit rate, models, Go quota |

## Features

- **Main Panel**: Two-column tool cards by default (switchable to single-column in **Settings → Tool cards**). The header summary shows total tokens, median TTFT, and average output speed across active tools. Each card breaks down per-model TTFT, speed, tokens, and estimated cost—click any model row to inspect input, output, cache read/write, reasoning tokens, and per-token pricing alongside quota bars.
- **Time Ranges**: Today, Yesterday, This Week, Last Week, This Month, and This Year.
- **Menu Bar**: Displays tool icons (monochrome or color) next to up to 3 customizable quota slots (or token usage) with three density levels. Combined mode lets you pick any mix of quota, today's tokens, today's cost, and output speed.
- **Cost Estimation**: Estimates API-equivalent spend (not subscription fees), checks model pricing daily, and supports local overrides via `pricing_overrides.json` (see [Automatic Pricing](docs/automatic-pricing.md)). Costs default to USD. Select CNY in **Settings → General → Display currency**. Meterly downloads the [ECB reference rates](https://www.ecb.europa.eu/stats/eurofxref/eurofxref-daily.xml) daily without sending usage records and keeps the last valid rates for offline use.
- **Details**: Built-in views inside the main panel for **Summary**, **By model**, **Insights**, **Quota history**, and **Review** (cumulative stats and badge wall).
- **Settings & Languages**: Organized into **General**, **Tool cards**, **Menu Bar**, and **Multi-device sync**. Supports **System / Light / Dark** appearance and live switching between **English, 中文, Français, 日本語, and 한국어** (**Settings → General → Language**).
- **Multi-Device Sync**: Sync snapshots from multiple Macs and headless Windows collectors to your own HTTPS server, then switch between **All devices**, **This Mac**, or any individual machine. The sync settings panel also shows collector versions, status, errors, and today's per-device usage ranking.
- **Auto-Update**: Checks GitHub Releases on launch and every 6 hours, verifies package SHA-256 and signing certificate fingerprint, and installs updates in one click.
- **Extras**: **Caffeine** (keep awake) and **Break reminder**.

Core metrics come strictly from local logs. Antigravity reads the local language server first and also supports local T3 Code sign-in. When sync is enabled, snapshots include device metadata, usage ledgers, collector versions, and—when available—quota windows, reset timestamps, account hashes, and cycle usage metadata. Synced Antigravity and OpenCode Go readings never include email addresses, plan tiers, API keys, or credentials. Only connect to a sync server you trust.

## Insights & Alerts

Open **Details → Insights** to explore **Model**, **Weekly**, **Sessions**, and **Subscriptions**, scoped by the device picker at the top.

- **Model**: Filter by last 7 / 30 / 90 days or a custom date range, tool, and model. A TTFT-vs-speed scatter plot highlights faster models toward the upper-left; rank models by output speed, TTFT, cache hit rate, or spend. Select up to 4 models to compare thinking ratios, latency percentiles, and daily trends. Export daily rows (device, tool, model) for the active filter range to CSV.
- **Weekly & Subscriptions**: Compare this week or last week day-by-day against the prior week with elapsed-day alignment for Today / This Week / This Month deltas. Track daily API-equivalent value per tool and enter your monthly subscription fee (stored locally only) to see your value multiplier in the same currency.
- **Sessions**: View per-tool token share and sort locally reconstructed sessions by tokens, cost, or duration. Opening Insights also flags bursts reaching 1M tokens within 5 minutes for the same tool, model, and project.
- **Quota History & Alerts**: Visualizes remaining quota ring, usage pacing bar, elapsed-cycle marker, projected depletion time, remaining token estimate, and daily budget. In **Settings → General**, switch Claude quota source, enable one-decimal precision, and opt in to low-quota (default 20% / 10% / 5%) and reset system notifications.

<p align="center">
  <img src="docs/images/model-analysis-en.png" width="640" alt="Meterly model insights (sample data)">
</p>
<p align="center">
  <img src="docs/images/quota-pace-en.png" width="640" alt="Meterly quota history and pacing (sample data)">
</p>

## Installation

1. Download `Meterly-vX.Y.Z.dmg` from [Releases](https://github.com/pepsile/meterly/releases/latest) and drag **Meterly** into `Applications`.
2. On first launch, macOS Gatekeeper may block the app because Meterly uses a self-signed certificate without Apple notarization. Go to **System Settings → Privacy & Security** and click **Open Anyway** at the bottom.
3. Subsequent updates can be installed directly inside the app.

> **Migrating from Tokei**: Meterly keeps the bundle identifier `com.tokei.app` and data directory `~/.tokei`. Quit and remove the old `Tokei.app` before installing—your historical data will be preserved.

## Multi-Device Sync

- **macOS**: Open **Settings → Multi-device sync**, enter your server URL and access token, and click **Save** or **Sync**. Auto-sync intervals support 1, 5, or 15 minutes.
- **Windows**: Run `scripts/windows/build-bundle.sh` from the repository root to build `.build/Meterly-Windows-Collector.zip`. Extract it on Windows (requires Python 3.10+ with `pythonw.exe`) and run under the account you use for AI coding tools:

  ```powershell
  powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\install-collector.ps1
  ```

  Enter your sync token when prompted. Pass `-SyncUrl` to specify your server and `-DeviceId` to set a custom device name. The collector runs silently every 5 minutes while signed in; pass `-Uninstall` to remove it.
- **Other Headless Machines**: Use the same `usage.30s.py`, `pricing.json`, and `pricing_overrides.json`. Set `sync_url` and `device_id` in `~/.tokei/config.json`, supply the token via `METERLY_SYNC_TOKEN` or a user-only readable `~/.tokei/sync-token`, and schedule `python3 usage.30s.py --sync`.

Standalone collectors on macOS and Windows can optionally install the [signed auto-update launcher](docs/collector-update.md). Upgrading the desktop app alone does not replace standalone background scripts.

See [server/README.md](server/README.md) for sync server code and deployment instructions.

## Data Sources

| Tool | Log Path |
|------|----------|
| Claude Code | `~/.claude/projects/<proj>/<session>.jsonl` |
| Codex CLI | `~/.codex/sessions/YYYY/MM/DD/*.jsonl` |
| Gemini / Antigravity CLI | `~/.gemini/antigravity-cli/conversations/*.db`, `~/.gemini/gemini-cli/conversations/*.json`, `${T3CODE_HOME:-~/.t3}/userdata/providers/antigravity/*/antigravity-acp/conversations/*.db` |
| Pi Coding Agent CLI | `~/.pi/agent/sessions/<project>/*.jsonl` |
| DeepSeek Harness | `~/.dsh/sessions/**/session.jsonl.zstd` |
| OpenCode | `~/.local/share/opencode/opencode.db` (legacy fallback: `storage/message/`) |
| ZCode | `~/.zcode/cli/db/db.sqlite` |

Calculation methodology is documented in [CALCULATION.md](CALCULATION.md).

## Development

Only macOS Command Line Tools are required (no full Xcode install needed):

```bash
cd Tokei
SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk swift build
TOKEI_LOCAL_BUILD=1 TOKEI_ARCHS=arm64 ./package.sh   # builds a local Meterly.app
```

Run tests:

```bash
SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk \
  uv run --no-project --with pytest --with cryptography python -m pytest tests -q
```

For UI changes, update the interactive prototype in [design/meterly-ui.html](design/meterly-ui.html) first before modifying SwiftUI (see [design/README.md](design/README.md)). The app icon source is [design/app-icon.svg](design/app-icon.svg).

## Releasing

1. Update `releaseTag` in `Tokei/Sources/Tokei/AppVersion.swift` and `_COLLECTOR_VERSION` (without the `v` prefix) in `usage.30s.py`, then commit and push to `main`.
2. From a clean working tree synced with `origin/main`, run `./release.sh` to create and push the version tag.
3. GitHub Actions runs tests, signs with the Meterly Release certificate (`MACOS_SIGNING_P12` / `MACOS_SIGNING_P12_PASSWORD`), builds `Meterly-vX.Y.Z.dmg`, signs collector manifests and standalone bundles, verifies SHA-256 checksums, and publishes to [GitHub Releases](https://github.com/pepsile/meterly/releases) along with release notes. The updater rejects any package that does not match the expected SHA-256 and certificate fingerprint.

## Credits & License

Meterly originated as a fork of [cclank/tokei](https://github.com/cclank/tokei) v1.0.56 (MIT License) and is maintained independently without merging upstream updates. All rights to the original codebase belong to the original author; earlier release history is available in [cclank/tokei releases](https://github.com/cclank/tokei/releases).

- **License**: MIT
- **Menu bar icons**: [Simple Icons](https://github.com/simple-icons/simple-icons) ([CC0 1.0](https://github.com/simple-icons/simple-icons/blob/develop/LICENSE.md))
