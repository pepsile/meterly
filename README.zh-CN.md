<p align="center">
  <img src="design/app-icon.svg" width="128" height="128" alt="Meterly 图标">
</p>

<h1 align="center">Meterly</h1>

<p align="center">
  <strong>AI 编程工具用量监控（macOS 菜单栏）</strong><br>
  <a href="https://github.com/pepsile/meterly/releases/latest">下载最新版</a>
</p>

<p align="center">
  <a href="README.md">English</a> · <strong>简体中文</strong>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/platform-macOS_13+-black?style=flat-square&logo=apple&logoColor=white" alt="macOS 13+">
  <img src="https://img.shields.io/badge/collector-Windows-0078D6?style=flat-square" alt="Windows collector">
  <a href="https://github.com/pepsile/meterly/releases"><img src="https://img.shields.io/github/v/release/pepsile/meterly?style=flat-square&color=blue" alt="Release"></a>
  <img src="https://img.shields.io/badge/license-MIT-green?style=flat-square" alt="MIT License">
</p>

Meterly 是一款原生 macOS 菜单栏应用，用来追踪 7 款 AI 编程工具的 Token 用量、首字延迟（TTFT）、输出速度、API 估价和订阅额度。核心统计直接读取本机日志；Windows 和其他无界面设备可运行后台采集器，把数据同步到 Mac 上统一查看。

<p align="center">
  <img src="docs/images/panel-models.png" width="640" alt="Meterly 主面板（示例数据）">
</p>

## 支持的工具

| 工具 | 追踪指标 |
|------|----------|
| **Claude Code** | Token（输入/输出/缓存）、成本、额度、模型 |
| **Codex CLI** | Token、成本、额度、重置卡、会话 |
| **Gemini / Antigravity CLI** | Token、思考量、成本、模型、跨设备额度 |
| **ZCode** | Token（输入/输出/缓存/推理）、成本、模型 |
| **Pi Coding Agent CLI** | Token、成本、缓存命中率、模型、项目 |
| **DeepSeek Harness** | Token（输入/输出/缓存/推理）、成本、模型、项目 |
| **OpenCode** | Token、成本、缓存命中率、模型、Go 额度 |

## 功能

- **主面板**：默认双列卡片，可在「设置 → 工具卡片」改成单列。顶部合计显示所有工具的总 Token、首字延迟中位数（TTFT）和平均输出速度；每张工具卡显示该工具的 Token、TTFT、速度，按模型列出 TTFT、速度、Token 和花费，点模型行可展开输入、输出、缓存读写、推理的 Token 和按单价算出的花费，并附额度条。
- **时间范围**：今日、昨日、本周、上周、本月、本年。
- **菜单栏**：可选最多 3 个自定义额度槽位（或 Token 用量），数字旁显示对应工具标志，可选白色或彩色与三档信息量。组合模式可选额度、今日 Token、今日费用和输出速度。
- **成本估算**：按 API 定价估算（不是订阅费），每天自动核对模型价格，可用 `pricing_overrides.json` 覆盖，详见[自动价格核对](docs/automatic-pricing.md)。 显示默认使用美元，可在「设置 → 通用 → 显示币种」切换人民币。应用每天读取[欧洲央行参考汇率](https://www.ecb.europa.eu/stats/eurofxref/eurofxref-daily.xml)，只请求公开汇率文件，不上传用量。离线时沿用最近一次有效汇率。
- **明细**：在主面板内切换汇总、按模型、分析、额度历史和回顾。
- **设置与多语言**：主面板里的设置页分通用、工具卡片、菜单栏、多设备同步四个分区；支持跟随系统 / 浅色 / 深色外观，以及 **中文、English、Français、日本語、한국어** 实时切换（设置 → 通用 → 语言）。
- **多设备同步**：多台 Mac 和 Windows 采集器把快照发到自建 HTTPS 服务，Mac 上可查看全部设备、本机或指定设备。多设备同步设置里可查看版本、同步状态、异常和今日用量排名。
- **自动更新**：启动时和每 6 小时检查 GitHub Releases，安装前校验 SHA-256 与签名证书指纹，有新版时主面板标题旁出现升级按钮，点一下即可安装并重启。
- **其他**：防休眠、久坐提醒。

核心统计使用本机日志。Antigravity 优先读取本机语言服务，也支持本机的 T3 Code 登录。开启同步后，快照除设备、用量账本与采集版本外，还可能包含额度窗口、重置时间、账号哈希和周期用量元数据。Antigravity 与 OpenCode Go 同步读数不含邮箱、套餐、API 密钥和登录凭据。只连接自己信任的同步服务。

## 分析与提醒

在「明细 → 分析」选择模型、周报、会话或订阅。顶部设备菜单限定分析范围。

- **模型**：可选近 7、30、90 天或自定义首尾日期，再按工具和模型筛选。散点图左上方的模型首字等待更短、输出更快；按速度、首字延迟、缓存命中率或花费排行。点击散点或排行中的模型，最多选 4 个模型查看明细和每日趋势。CSV 导出当前筛选范围内的日记录（含设备、工具和模型），勾选模型不会缩小导出范围。
- **周报与订阅**：周报用并排柱形图对照本周或上周与前一周的每日用量，今日、本周、本月的 Token 变化按相同已过天数比较。订阅按工具展示每日 API 估价，填入月费（仅存本机）后可查看同币种估价与月费的倍数。
- **会话**：显示各工具的 Token 占比，可按消耗、费用或时长排序（仅含本机能从缓存还原的会话，时长为有效事件的首尾间隔）。打开分析页时，同一工具、模型、项目近 5 分钟用量达到 100 万 Token 会提示。
- **额度历史与提醒**：在可估算的当前周期显示剩余额度圆环、消耗节奏条、预计用尽时间、剩余 Token 和每日预算。在「设置 → 通用」可切换 Claude 额度来源、开启一位小数和系统通知（低额度及回满通知默认关闭，默认阈值为 20%、10%、5%）。

<p align="center">
  <img src="docs/images/model-analysis.png" width="640" alt="Meterly 模型分析（示例数据）">
</p>
<p align="center">
  <img src="docs/images/quota-pace.png" width="640" alt="Meterly 额度历史与消耗节奏（示例数据）">
</p>

## 安装

1. 从 [Releases](https://github.com/pepsile/meterly/releases/latest) 下载 `Meterly-vX.Y.Z.dmg`，把 Meterly 拖进「应用程序」。
2. 第一次打开时 macOS 会拦截：Meterly 用的是自签名证书，没有经过 Apple 公证。到「系统设置 → 隐私与安全性」，在页面底部点「仍要打开」。
3. 之后的版本在 App 里点升级即可，不用再手动下载。

> **从 Tokei 迁移**：Meterly 沿用应用标识 `com.tokei.app` 和数据目录 `~/.tokei`，安装前请先退出并删除旧的 `Tokei.app`，历史数据会保留。

## 多设备同步

- **macOS**：在「设置 → 多设备同步」填写服务器地址和访问密钥，点「保存」或「同步」。自动同步间隔可选 1、5 或 15 分钟。
- **Windows**：在仓库根目录运行 `scripts/windows/build-bundle.sh`，生成 `.build/Meterly-Windows-Collector.zip`。在 Windows 上解压，确认已安装 Python 3.10 或以上版本（需包含 `pythonw.exe`），然后用日常使用 AI 工具的账户在解压目录运行：

  ```powershell
  powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\install-collector.ps1
  ```

  按提示输入同步密钥。默认服务器为 `https://sync.tinydocklab.top`，设备名为 `Windows`，可用 `-SyncUrl` 指定其他服务器。采集器在登录期间每 5 分钟静默运行一次；加 `-Uninstall` 可卸载。
- **其他无界面设备**：使用同一份 `usage.30s.py`、`pricing.json` 和 `pricing_overrides.json`。在 `~/.tokei/config.json` 中设置 `sync_url`、`device_id`，通过环境变量 `METERLY_SYNC_TOKEN` 或仅当前用户可读的 `~/.tokei/sync-token` 提供密钥，再定时执行 `python3 usage.30s.py --sync`。

Mac 与 Windows 的独立采集器可选择[安装自动更新启动器](docs/collector-update.md)。旧版采集器需手动安装一次，单独升级桌面 App 不会替换后台脚本。

同步服务端的代码和部署方法见 [server/README.md](server/README.md)。

## 数据来源

| 工具 | 日志路径 |
|------|----------|
| Claude Code | `~/.claude/projects/<proj>/<session>.jsonl` |
| Codex CLI | `~/.codex/sessions/YYYY/MM/DD/*.jsonl` |
| Gemini / Antigravity CLI | `~/.gemini/antigravity-cli/conversations/*.db`、`~/.gemini/gemini-cli/conversations/*.json`、`${T3CODE_HOME:-~/.t3}/userdata/providers/antigravity/*/antigravity-acp/conversations/*.db` |
| Pi Coding Agent CLI | `~/.pi/agent/sessions/<project>/*.jsonl` |
| DeepSeek Harness | `~/.dsh/sessions/**/session.jsonl.zstd` |
| OpenCode | `~/.local/share/opencode/opencode.db`，旧版回退 `storage/message/` |
| ZCode | `~/.zcode/cli/db/db.sqlite` |

计算口径见 [CALCULATION.md](CALCULATION.md)。

## 开发

不需要完整的 Xcode，装好 Command Line Tools 即可：

```bash
cd Tokei
SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk swift build
TOKEI_LOCAL_BUILD=1 TOKEI_ARCHS=arm64 ./package.sh   # 打出本地验证版 Meterly.app
```

运行测试：

```bash
SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk \
  uv run --no-project --with pytest --with cryptography python -m pytest tests -q
```

改界面先改 [design/meterly-ui.html](design/meterly-ui.html) 原型，确认后再改 SwiftUI，流程见 [design/README.md](design/README.md)。App 图标的源文件是 [design/app-icon.svg](design/app-icon.svg)。

## 发布新版本

1. 修改 `Tokei/Sources/Tokei/AppVersion.swift` 里的 `releaseTag` 和 `usage.30s.py` 里的 `_COLLECTOR_VERSION`（省略前缀 `v`），提交并推送到 `main`。
2. 在与远端一致、工作区干净的状态下运行 `./release.sh`，它只负责打版本标签并推送。
3. GitHub Actions 随后运行测试，用 Meterly Release 证书签名，打包 `Meterly-vX.Y.Z.dmg`、签名采集器清单和独立安装包，核对 SHA-256 后发布到 [GitHub Releases](https://github.com/pepsile/meterly/releases) 并生成版本说明。

签名证书存在仓库 Secrets（`MACOS_SIGNING_P12`、`MACOS_SIGNING_P12_PASSWORD`）里。App 安装更新前会校验安装包的 SHA-256 和签名证书指纹，不是这张证书签的包一律拒绝。

## 致谢与许可

Meterly 基于 [cclank/tokei](https://github.com/cclank/tokei)（MIT 协议）v1.0.56 二次开发，已与上游分开维护，不再合并上游更新。原项目的版权归原作者所有，更早的版本记录见上游 [cclank/tokei Releases](https://github.com/cclank/tokei/releases)。

- **许可协议**：MIT
- **菜单栏图标**：取自 [Simple Icons](https://github.com/simple-icons/simple-icons)，按 [CC0 1.0](https://github.com/simple-icons/simple-icons/blob/develop/LICENSE.md) 提供。
