<p align="center">
  <img src="design/app-icon.svg" width="128" height="128" alt="Meterly 图标">
</p>

<h1 align="center">Meterly</h1>

<p align="center">
  <strong>AI 编程工具用量监控（macOS 菜单栏）</strong><br>
  <a href="https://github.com/pepsile/meterly/releases/latest">下载最新版</a>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/platform-macOS_13+-black?style=flat-square&logo=apple&logoColor=white" alt="macOS 13+">
  <img src="https://img.shields.io/badge/collector-Windows-0078D6?style=flat-square" alt="Windows collector">
  <a href="https://github.com/pepsile/meterly/releases"><img src="https://img.shields.io/github/v/release/pepsile/meterly?style=flat-square&color=blue" alt="Release"></a>
  <img src="https://img.shields.io/badge/license-MIT-green?style=flat-square" alt="MIT License">
</p>

Meterly 是基于 [cclank/tokei](https://github.com/cclank/tokei)（MIT 协议）v1.0.56 二次开发的个人定制版，已与上游分开维护，不再合并上游更新。原项目的版权归原作者所有。

macOS 版在菜单栏显示 7 款 AI 编程工具的 Token 用量、响应速度、成本和额度；Windows 只运行后台采集器，数据同步到 Mac 上查看。

<p align="center">
  <img src="docs/images/main-panel.png" width="640" alt="Meterly 主面板（示例数据）">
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
| **OpenCode** | Token、成本、缓存命中率、模型 |

## 功能

- **主面板**：默认双列卡片，可在「设置 → 工具卡片」改成单列。顶部合计显示所有工具的总 Token、首字延迟中位数（TTFT）和平均输出速度；每张工具卡显示该工具的 Token、TTFT、速度，按模型列出 TTFT、速度、Token 和花费，点模型行可展开输入、输出、缓存读写、推理的 Token 和按单价算出的花费，并附额度条。
- **时间范围**：今日、昨日、本周、上周、本月、本年。
- **菜单栏**：额度数字旁显示对应工具标志，可选白色或彩色，三档信息量。组合模式可选额度、今日 Token、今日费用和输出速度。
- **成本估算**：按 API 定价估算（不是订阅费），每天自动核对模型价格，可用 `pricing_overrides.json` 覆盖，详见[自动价格核对](docs/automatic-pricing.md)。
- **明细**：在主面板内切换汇总、按模型、分析、额度历史和回顾。
- **设置**：主面板里的页面，分通用、工具卡片、菜单栏、多设备同步四个分区；界面外观可选跟随系统、浅色或深色。
- **多设备同步**：多台 Mac 和 Windows 采集器把快照发到自建 HTTPS 服务，Mac 上可查看全部设备、本机或指定设备。多设备同步设置里可查看版本、同步状态、异常和今日用量排名。
- **自动更新**：启动时和每 6 小时检查 GitHub Releases，有新版时主面板标题旁出现升级按钮，点一下即可安装并重启。
- **其他**：防休眠、久坐提醒。

核心统计使用本机日志。Antigravity 优先读取本机语言服务，也支持本机的 T3 Code 登录。开启同步后，快照除设备、用量账本与采集版本外，还可能包含额度窗口、重置时间、账号哈希和周期用量元数据。Antigravity 同步读数不含邮箱、套餐和登录凭据。只连接自己信任的同步服务。

## 分析与提醒

在「明细 → 分析」选择模型、周报、会话或订阅。顶部设备菜单限定分析范围。

- **模型**可选近 7、30、90 天或自定义首尾日期，再按工具和模型筛选。散点图左上方的模型首字等待更短、输出更快。按速度、首字延迟、缓存命中率或花费排行。点击散点或排行中的模型，最多选 4 个模型查看明细和每日趋势。CSV 导出当前筛选范围内的日记录，包含设备、工具和模型。勾选模型不会缩小导出范围。
- **周报**用并排柱形图对照本周或上周与前一周的每日用量。今日、本周、本月的 Token 变化按相同已过天数比较。**订阅**按工具展示每日 API 估价。填入月费后可以查看同币种估价与月费的倍数。月费仅存本机。
- **会话**显示各工具的 Token 占比，可按消耗、费用或时长排序。仅含本机能从缓存还原的会话，时长为有效事件的首尾间隔。打开分析页时，同一工具、模型、项目近 5 分钟用量达到 100 万 Token 会提示。没有时间或归属信息的记录无法完整定位。
- **额度历史**在可估算的当前周期显示剩余 Token、每日预算和消耗进度。设置 → 通用 可切换 Claude 额度来源、开启一位小数和系统通知。低额度及回满通知默认关闭，首次启用需允许通知。默认阈值为 20%、10%、5%。

## 安装

1. 从 [Releases](https://github.com/pepsile/meterly/releases/latest) 下载 `Meterly-vX.Y.Z.dmg`，把 Meterly 拖进「应用程序」。
2. 第一次打开时 macOS 会拦截：Meterly 用的是自签名证书，没有经过 Apple 公证。到「系统设置 → 隐私与安全性」，在页面底部点「仍要打开」。
3. 之后的版本在 App 里点升级即可，不用再手动下载。

Meterly 沿用原版的应用标识 `com.tokei.app` 和数据目录 `~/.tokei`，安装前请先退出并删除旧的 Tokei.app，历史数据会保留。

## 多设备同步

**macOS**：在「设置 → 多设备同步」填写服务器地址和访问密钥，点「保存」或「同步」。自动同步间隔可选 1、5 或 15 分钟。

**Windows**：在仓库根目录运行 `scripts/windows/build-bundle.sh`，生成 `.build/Meterly-Windows-Collector.zip`。在 Windows 上解压，确认已安装 Python 3.10 或以上版本（需包含 `pythonw.exe`），然后用日常使用 AI 工具的账户在解压目录运行：

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\install-collector.ps1
```

按提示输入同步密钥。默认服务器为 `https://sync.tinydocklab.top`，设备名为 `Windows`，可用 `-SyncUrl` 指定其他服务器。采集器在登录期间每 5 分钟静默运行一次；加 `-Uninstall` 可卸载。

**其他无界面设备**：使用同一份 `usage.30s.py`、`pricing.json` 和 `pricing_overrides.json`。在 `~/.tokei/config.json` 中设置 `sync_url`、`device_id`，通过环境变量 `METERLY_SYNC_TOKEN` 或仅当前用户可读的 `~/.tokei/sync-token` 提供密钥，再定时执行 `python3 usage.30s.py --sync`。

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

1. 修改 `Tokei/Sources/Tokei/AppVersion.swift` 里的 `releaseTag` 和 `usage.30s.py` 里的 `_COLLECTOR_VERSION`，后者省略前缀 v。提交并推送到 `main`。
2. 在与远端一致、工作区干净的状态下运行 `./release.sh`。它只负责打版本标签并推送。
3. GitHub Actions 随后运行测试，用 Meterly Release 证书签名，打包 `Meterly-vX.Y.Z.dmg`、签名采集器清单和独立安装包，核对 SHA-256 后发布到 Releases。

签名证书存在仓库 Secrets（`MACOS_SIGNING_P12`、`MACOS_SIGNING_P12_PASSWORD`）里。App 安装更新前会校验安装包的 SHA-256 和签名证书指纹，不是这张证书签的包一律拒绝。

## 更新日志

### v1.1.16

- 减少 Gemini 周剩余额度在菜单栏和卡片上来回跳动的情况。同一账号、同一周期内，小于 1 个百分点的回升需要两次新读数确认，重复刷新缓存不算新读数。额度下降、回满和新周期立即显示。
- 仅平滑显示的百分比，额度历史、低额度提醒和用量估算继续使用原始读数。

### v1.1.15

- 修复 Codex 跨设备汇总时同一 GPT 模型因 `openai/` 前缀不同而分成两行的问题。各设备原有用量和估价相加，不重新计价。不同版本、Pro 变体和 Reserve 用量仍分开显示。
- 主面板的单列和双列卡片都能显示模型全名，长名称自动换行。只有一个模型时，模型行仅显示名称和花费。多个模型时，首字延迟、输出速度和 Token 用量放在第二行。点击模型可展开明细。[查看卡片截图](docs/images/panel-models.png)

### v1.1.14

- 「明细 → 额度历史」的当前周期卡改用圆环显示剩余额度。横条显示已用比例，菱形标出本周期已过的时间，斜纹显示两者的差距。[查看额度卡截图](docs/images/quota-pace.png)
- 用得偏快时，橙色斜纹和预计用尽时间会提醒你。卡片下方保留已用 Token、预计剩余和每日预算，展开「明细」可查看精确用量和各设备占比。
- Claude Code、Codex 和 Antigravity 均支持新布局。数据不足时隐藏无法估算的金额和预算。

### v1.1.13

- 「明细 → 分析」改用图表展示模型、周报、会话和订阅数据。[查看模型页截图](docs/images/model-analysis.png)
- 模型页用散点图对照首字延迟和输出速度。支持按币种查看花费排行，最多并排比较 4 个模型的思考占比和延迟分位数。每日趋势可以展开查看。
- 周报可逐日对照前一周。会话页新增工具用量占比和排行条。订阅页用双列卡片展示每日 API 估价和月费倍数。

### v1.1.12

- 移除「按项目」和「热力图」两个页签。在明细内增加分析页，支持模型趋势与对比、TTFT 分位数、缓存和思考量、日期筛选、CSV、周报、会话排行及订阅估算。
- 额度页增加预算和耗尽预测，通用设置增加提醒、显示精度和 Claude T3 来源。Antigravity 按账号匹配同步读数。
- 增加设备版本与异常提示、今日用量排行、菜单栏组合和可选的独立采集器签名更新。
- 统一主面板与明细页汇总指标。旧快照缺失计时或部分账本费用不一致时给出提示。

### v1.1.11

- 重设计明细 → 回顾里的勋章墙：与主面板卡片统一视觉语言（柔润色系微渐变、柔色描边、右侧低透明大水印、核心数字前置、右上角档位点阵、已解锁与待解锁分区展示，以及横向档位进阶轨展开态）。
- 修复额度历史切换到 Antigravity 时工具栏分成两行：窗口选择器改用按当前选中项定宽的 32pt 紧凑菜单按钮，与工具胶囊和时间分段保持同一行对齐。

### v1.1.10

- 修复依赖同步读数的设备不显示 Antigravity 当前周期卡片和最新过往周期：合并跨设备额度锚点时补上 Antigravity 各周额度池，本机未直连 Antigravity 也能同步看到完整周期与预估。

### v1.1.9

- 修复 OpenCode v2.5+ 的主面板不显示 TTFT 和输出速度：新版把消息计时写在 `session_message` 的 `firstToken` / `streamed` 字段，采集器现在会读取并换算；缓存版本升级后会补算最近数据。

### v1.1.8

- 修复额度回满后「剩余」误显示为上一周期余量（例如实际剩 80% 却显示剩 24%）：回满后几分钟内本机还没读到新窗口时的旧读数，不再被算进新周期。已经写错的周期峰值会自动改回；各台同步设备都更新到这个版本后显示才会恢复。
- 额度分钟快照同时记下读数所属窗口的回满时间，周期归属按它判断。

### v1.1.7

- Antigravity 额度可以从 T3 Code 的登录读取：没开 Antigravity 桌面版时，用 `agy usage` 拿到 Gemini、Claude/GPT 的周额度和 5 小时额度。
- Antigravity 额度读数跨设备同步：本机读不到时用同一账号其他设备的最新读数，额度曲线不再断档，卡片注明读数来自哪台设备。同步内容不含邮箱和套餐。
- 额度提前回满后、第一次使用前不再切出零消耗的短周期，「过往周期对比」不再出现 0.2 天这类假周期。
- 额度曲线在所选时间范围内没有读数时，显示上次读数的时间并可直接切到 1 周，不再误写成「正在开始记录」。

### v1.1.6

- 明细页恢复「回顾」：累计总览、勋章墙（18 个系列，含未解锁的进度和全部档位）、巅峰日 Top 5、活跃时段；「全部设备」按所有同步设备合计，选单台设备只算那台。
- Antigravity 额度周期的 Token 跨设备合计并按设备拆分，不再只算本机会话。
- 主面板去掉底部「今日无用量 · …」一行，没有用量的工具不再列出。

### v1.1.5

- 主面板头部的「全部 / 本机」改成设备下拉菜单，可以单独查看任意一台已同步设备；菜单里显示每台设备的在线状态和上次同步时间。
- 选中单台设备时只显示这台的用量，额度（账号级）只在「全部设备」下显示；明细的趋势、热力图、项目和额度周期 Token 也按所选设备过滤。

### v1.1.4

- 明细页去掉「分享图」按钮（卡片上的单工具分享图保留）；「诊断」移到 设置 → 通用 → 维护与版本。
- 额度历史的工具切换改成带工具色的胶囊，时间范围和汇总、按模型的「今日…本年」改用更宽的分段控件；按项目、热力图、额度历史不再留空的工具栏行。

### v1.1.3

- 卡片的模型表新增 Token 列；模型名下的细条改为该模型的 Token 占比（原来表示速度，和 tok/s 列重复）。
- 点模型行展开分项：输入、输出、缓存读、缓存写、推理各占一行，显示单价、Token 和花费。单价无法解释该模型总花费时（分档计价、日志自带成本、人民币计价等），只显示 Token，单价和花费显示「—」。

### v1.1.2

- 明细和设置改回主面板里的页面：点头部的明细 / 设置在原地切换，再点一次或点 Meterly 标志回到卡片，不再弹出独立窗口。
- 检查更新改为读取 Release 附带的 `latest.json`，不再调用 GitHub API，避免共用出口 IP 被限流时误报网络不通。

### v1.1.1

- 新的 App 图标：小写 m 的两个拱是两只表盘；主面板、分享图片和菜单栏的标志一并换成这个 m。
- 明细和设置改为独立窗口，跟随系统的浅色 / 深色外观；项目和额度历史移到明细窗口侧栏。
- 修复：每次同步都弹窗要求输入登录密码。App 现在把同步密钥直接交给采集器，不再经过系统 `security` 命令读取。

### v1.1.0

Meterly 首个版本，相对上游 Tokei v1.0.56：

- 只保留 7 款工具：Claude Code、Codex、Gemini / Antigravity、ZCode、Pi、DeepSeek Harness、OpenCode。
- 重做主面板：彩色工具卡片，突出 Token、首字延迟和输出速度；合计区显示总 Token，不再显示总成本。
- 菜单栏额度数字旁显示对应工具标志。
- 多设备同步从 Git 仓库改为自建 HTTPS 服务，同步从约半小时缩短到分钟级。
- Windows 版改为只采集、不显示界面的后台采集器。
- 改为从本仓库的 GitHub Releases 自动更新，安装前校验签名证书；移除上游的更新服务和使用统计上报。
- 修复：Antigravity 输出速度把思考 Token 也算进去（上游只算回复，速度偏低约 3–4 倍）；Claude CLI 登录续期后额度不再卡在旧值，套餐变更时切分额度周期。

更早的版本记录见上游 [cclank/tokei](https://github.com/cclank/tokei/releases)。

## 许可

MIT。原始代码来自 [cclank/tokei](https://github.com/cclank/tokei)。

菜单栏工具图形取自 [Simple Icons](https://github.com/simple-icons/simple-icons)，按 [CC0 1.0](https://github.com/simple-icons/simple-icons/blob/develop/LICENSE.md) 提供。
