# Meterly

Meterly 是基于 [cclank/tokei](https://github.com/cclank/tokei)（MIT 协议）v1.0.56 二次开发的私人定制版，已与上游分开维护，不再合并上游更新。原项目的版权与许可归原作者所有；下文描述 Meterly 当前的 macOS 功能。

与上游的差异：

- Antigravity 输出速度按「思考 + 回复」÷ 流式时长计算（上游只算回复，速度偏低约 3–4 倍）。
- Claude CLI 登录过期后自动接上续期的令牌；同一额度周期内套餐变更时切分周期。

---

<p align="center">
  <img src="https://img.shields.io/badge/platform-macOS_13+-black?style=flat-square&logo=apple&logoColor=white" alt="macOS 13+">
  <img src="https://img.shields.io/badge/platform-Windows_x64-0078D6?style=flat-square" alt="Windows x64">
  <img src="https://img.shields.io/badge/swift-5.9+-F05138?style=flat-square&logo=swift&logoColor=white" alt="Swift 5.9+">
  <img src="https://img.shields.io/badge/python-3.8+-3776AB?style=flat-square&logo=python&logoColor=white" alt="Python 3.8+">
  <img src="https://img.shields.io/badge/license-MIT-green?style=flat-square" alt="MIT License">
  <a href="https://github.com/cclank/tokei/stargazers"><img src="https://img.shields.io/github/stars/cclank/tokei?style=flat-square&color=yellow" alt="Stars"></a>
  <a href="https://github.com/cclank/tokei/releases"><img src="https://img.shields.io/github/v/release/cclank/tokei?style=flat-square&color=blue" alt="Release"></a>
</p>

<h1 align="center">⏱ Tokei 知度</h1>

<p align="center">
  <strong>macOS / Windows AI 编程用量监控</strong><br>
  <sub>了然于心，掌控全局。</sub><br><br>
  <a href="https://tokei.lanshuagent.com">🌐 官网</a> · <a href="https://github.com/cclank/tokei/releases/latest">⬇️ 下载</a> · <a href="#english">English</a>
</p>

---

## 什么是 Tokei？

Tokei 是一款 **macOS 菜单栏应用**，实时追踪 7 款 AI 编程工具的用量、成本和额度。Token 统计以本地日志为主，额度查询使用对应工具已有的本机登录态。

上游的安装包见 [GitHub Releases](https://github.com/cclank/tokei/releases/latest)。本分支的采集器仅输出下表所列工具。Windows 界面仍包含上游工具选项，构建也会引用已移除的豆包额度脚本。

### 支持的工具

| 工具 | 追踪指标 |
|------|----------|
| **Claude Code** | Token（输入/输出/缓存）、成本、配额、模型 |
| **Codex CLI** | Token、成本、配额、会话 |
| **Gemini / Antigravity CLI** | Token、思考量、成本、模型 |
| **ZCode** | Token（输入/输出/缓存/推理）、成本、模型 |
| **Pi Coding Agent CLI** | Token、成本、缓存命中率、模型、项目 |
| **DeepSeek Harness** | Token（输入/输出/缓存/推理）、成本、模型、项目 |
| **OpenCode** | Token、成本、缓存命中率、模型 |

## 功能一览

### 实时监控
- 30 秒自动刷新，菜单栏直接显示配额/用量
- 菜单栏可选白色或彩色，每个额度数字旁显示对应工具标志
- 双额度、单额度、仅图标 3 档信息量，最窄只占一个状态栏槽位
- 按工具展示卡片，一眼掌握所有 AI 工具状态

### 成本估算
- 基于 API 实际定价估算成本（非订阅费用）
- 后台每天更新 OpenRouter 模型目录，并核对 OpenAI 官网 Standard 价格；发现缺价模型时提前检查，Mac / Windows 共用
- DeepSeek Harness 官方路由按请求时间使用工作日北京时间潮汐价格；OpenRouter 等其他路由仍按价格表计算
- 核对结果保留来源与时间；价格变化后重算缓存费用，不清除 Token 历史，失败时继续使用上次有效价格
- 本地价格覆盖（`pricing_overrides.json`），自定义值仍优先；安装时复制的内置默认值会跟随官方核价更新
- 未知模型沿用同档位上一版或已有兜底价，Codex 模型明细会标明估算参照；详见[自动价格核对](docs/automatic-pricing.md)

### 数据面板
- 每日成本折线图
- 每周热力图
- 工具用量占比分析

### 时间维度
- 今天 / 昨天 / 本周 / 上周 / 本月 / 今年
- 随时切换，对比不同时段用量趋势

### 项目追踪
- 按项目维度查看 Claude Code / Codex / Pi / OpenCode / DeepSeek Harness 用量
- 了解每个项目消耗了多少 Token 和成本

### 多设备同步
- 基于 Git 的跨设备同步（Mac + Linux 服务器）
- Mac 端设置里一键开启
- 远程 Linux 服务器支持 crontab 自动采集和同步
- 也可以让 Claude Code 帮你自动完成全部配置

### 年度回顾（Wrapped）
- 回顾你一整年的 AI 编程旅程
- 总用量、总成本、高峰日、工具偏好等统计

### 久坐提醒
- 感知空闲状态，智能提醒休息
- 可自定义间隔时间

### 隐私优先
- 核心 Token、成本和项目统计均在本机完成，不向 Tokei 服务上传这些用量数据
- 应用活跃统计默认开启，可在「设置 → 隐私与额度 → 应用活跃统计」关闭；升级保留已明确关闭的选择，重新开启于下次启动生效。启用期间，每次应用启动仅尝试上报一次随机安装 ID、Tokei 版本、系统名称和主次版本；服务端记录首次/最近活跃时间及最近一次来源 IP。关闭后停止发送，已发送的数据不会自动删除。安装 ID 独立保存在本机，不进入多设备同步。详情见 [应用活跃统计说明](docs/activity-statistics.md)
- Codex 额度使用本机 Codex 登录态读取官方接口；重置卡每天最多自动查询一次
- Antigravity 额度只连接已运行客户端的 `127.0.0.1` language server，不会自动启动客户端；CSRF 凭据取自进程环境或 IDE 的 `daemon/ls_*.json`、`daemon/hub_*.json`，端口已失效的旧凭据会被丢弃；接口提供 Gemini 4 Argon 独立周额度时单独展示，与原有 Gemini 共享额度分开
- Antigravity 的额度与账号标签只保存在本机缓存，不写入多设备 Git 同步快照
- 其他联网操作包括检查/下载更新，以及手动更新模型价格表

## 快速开始

1. 从 [GitHub Releases](https://github.com/cclank/tokei/releases/latest) 下载最新 DMG
2. 打开 DMG，将 Tokei.app 拖入 Applications 文件夹
3. 首次打开如被 macOS 拦截，在终端运行：`sudo xattr -rd com.apple.quarantine /Applications/Tokei.app`
4. 打开 Tokei 即可

<details>
<summary>从源码构建</summary>

```bash
git clone https://github.com/cclank/tokei.git
cd tokei/Tokei
TOKEI_LOCAL_BUILD=1 bash package.sh
open Tokei.app
```

本地验证包在设置中显示“本地验证版”，不检查线上更新，避免尚未发布的改动被发布包覆盖。
正式发布由 `release.sh` 使用 `TOKEI_LOCAL_BUILD=0` 打包，保留正常的更新功能。

`package.sh` 会优先使用本机可用的 Developer ID / Apple Development
证书，让 Keychain 中的 Provider 密钥在重复构建后仍可访问；没有证书时会回退到
ad-hoc 签名。可用 `TOKEI_CODESIGN_IDENTITY=- bash package.sh` 强制 ad-hoc，或用
`TOKEI_CODESIGN_IDENTITY="证书名称" bash package.sh` 指定签名身份。
这套自动探测只作用于本地源码构建；官方发布的 DMG 一律是 ad-hoc 签名。

</details>

## 多设备同步配置

Tokei 支持通过私有 Git 仓库在多台机器间同步用量数据。

**Mac 端：** 打开设置 → 多设备同步 → 开启，选择一个 Git 仓库目录。

**远程 Linux 服务器：**

```bash
git clone <你的私有仓库> ~/.tokei/sync
curl -fsSL https://dl.lanshuagent.com/tokei/usage.30s.py -o ~/.tokei/usage.30s.py
echo '{"sync_dir":"~/.tokei/sync","device_id":"'$(hostname -s)'","auto_sync":true,"sync_interval":30}' > ~/.tokei/config.json
cat > ~/.tokei/tokei-sync.sh <<'SH'
#!/bin/bash
set -euo pipefail
exec 9>"$HOME/.tokei/sync.lock"
flock -n 9 || exit 0
cd "$HOME/.tokei/sync"
python3 "$HOME/.tokei/usage.30s.py" --json >/dev/null
device_file=$(find . -maxdepth 1 -type f -iname "$(hostname -s).json" -print -quit)
[ -n "$device_file" ] || device_file="./$(hostname -s).json"
for peer_file in ./*.json; do
  [ "$peer_file" = "$device_file" ] && continue
  git restore --staged --worktree -- "$peer_file" 2>/dev/null || true
done
git add -- "$device_file"
git diff --cached --quiet || git commit -qm "chore(sync): update $(hostname -s) usage"
for attempt in 1 2 3; do
  git fetch -q origin main
  if ! git rebase -q origin/main; then
    git rebase --abort 2>/dev/null || true
    exit 1
  fi
  git push -q origin HEAD:main && exit 0
  sleep "$attempt"
done
exit 1
SH
chmod +x ~/.tokei/tokei-sync.sh
# 每 30 分钟自动采集并同步，日志写入 ~/.tokei/sync.log
(crontab -l 2>/dev/null | grep -v 'tokei-sync.sh'; echo '*/30 * * * * ~/.tokei/tokei-sync.sh >> ~/.tokei/sync.log 2>&1') | crontab -
```

## 数据来源

核心 Token、成本和项目统计来自 **本地日志文件**。额度查询使用对应工具已有的本机登录态；需联网的额度功能会在下表标明。

| 工具 | 日志路径 |
|------|----------|
| Claude Code | `~/.claude/projects/<proj>/<session>.jsonl` |
| Codex CLI | `~/.codex/sessions/YYYY/MM/DD/*.jsonl` |
| Gemini / Antigravity CLI | `~/.gemini/antigravity-cli/conversations/*.db`、`~/.gemini/gemini-cli/conversations/*.json`、`${T3CODE_HOME:-~/.t3}/userdata/providers/antigravity/*/antigravity-acp/conversations/*.db` |
| Pi Coding Agent CLI | `~/.pi/agent/sessions/<project>/*.jsonl` |
| DeepSeek Harness | `~/.dsh/sessions/**/session.jsonl.zstd`（优先 App 解压缓存；无缓存平台由采集器直接流式解压） |
| OpenCode | `~/.local/share/opencode/opencode.db`，旧版回退 `storage/message/` |
| ZCode | `~/.zcode/cli/db/db.sqlite` |

## 对比 CodexBar

| 功能 | Tokei | [CodexBar](https://github.com/steipete/CodexBar) |
|------|:-----:|:---------:|
| 支持工具 | 7 | 40+ |
| Token 级用量分析 | ✅ | — |
| 成本估算（317 模型） | ✅ | 部分 |
| 数据面板（图表 + 热力图） | ✅ | — |
| 多时间维度 | 6 个 | — |
| 项目级追踪 | ✅ | — |
| 多设备同步 | ✅ | — |
| 年度回顾 | ✅ | — |
| 防休眠 / 久坐提醒 | ✅ | — |
| 需要联网 | 仅额度查询、更新等功能 | 是 |
| 需要登录 | 核心统计否；外部额度卡复用已有登录态 | 是 |
| 数据来源 | 本地日志为主；可选额度 API | 远程 API |

> CodexBar 在提供商覆盖和配额可见性上表现出色。Tokei 更深入——核心 Token 分析、成本趋势、项目维度拆分与跨设备同步仍以本地日志为主；外部额度卡按需复用现有登录态。

## 更新日志

### Unreleased


- fix(antigravity): 兼容新版会话库把生成时间迁移到 `steps.metadata` 后的 Token 解析
- feat(antigravity): 在现有 Gemini / Antigravity 卡片中读取本机 language server 额度
- privacy: 外部 Provider 默认关闭，API Key 存入 macOS Keychain，账号额度不进入 Git 同步快照
- feat(sync): 多设备同步时采用其他设备的 Claude 额度（本机读不到时用 peer 的，两边都有取更新的一份，按当前时间重算过期标记）

### v1.0.19

- feat: Codex 卡片显示可用重置卡数量、最近到期时间及完整北京时间列表
- feat: 新增最近 7 天额度历史轨迹，每分钟记录一次本地快照
- fix: Codex 额度活动基线跨扫描间隙保持稳定，事件缓存拆分后刷新性能更平稳
- privacy: 重置卡仅缓存数量和到期时间；按天或最近一张到期后更新，未登录及接口失败静默降级

#### 社区贡献

- [**AMortalsOdyssey**](https://github.com/AMortalsOdyssey)：贡献 [额度历史轨迹 #37](https://github.com/cclank/tokei/pull/37)

### v1.0.16
- chore: 自动检查更新频率从 24 小时缩短为 6 小时

### v1.0.15

本版本吸收了 **12 个社区 PR** 的贡献，并完成了一轮安全、同步与性能加固。

- feat: 新增 ZCode 和 Oh My Pi 的真实 Token 数据采集
- feat: Codex 支持按真实模型统计，兼容新版 Gemini CLI、OpenCode SQLite和 Windows 日志路径
- fix: 修正 Codex 分叉会话重复累计、Claude Code 用量少算
- fix: 自动同步调整为每 30 分钟，增强多设备同时提交时的 Git 同步可靠性
- security: 更新包增加域名白名单、SHA-256 校验、随机临时目录和安装失败回滚
- perf: 优化刷新缓存、SQLite 数据读取、数据面板预热及菜单栏紧凑布局

#### 社区贡献

- [**Orime**](https://github.com/orime)：修复 [Codex 分叉会话重复统计 #24](https://github.com/cclank/tokei/pull/24)
- [**Vuri**](https://github.com/vurihuang)：补充 [Oh My Pi 数据采集 #21](https://github.com/cclank/tokei/pull/21)
- [**yanglinzhen**](https://github.com/yanglinzhen1022)：修复 [新版 Gemini CLI 统计 #14](https://github.com/cclank/tokei/pull/14)
- [**阿**](https://github.com/proffitteoy)：贡献 [Windows 日志路径发现 #11](https://github.com/cclank/tokei/pull/11)

### v1.0.13
- feat: 各工具 token 按小时追踪（hours/day_hours），扩展作息分析维度
- feat: 菜单栏新增 6 种可即时切换并持久保存的图标样式（含自绘星轨）
- feat: 菜单栏新增双额度、单额度和仅图标模式，兼顾信息量与占用宽度
- feat: 自绘 Tokei 菜单栏标记和额度刻度环，移除重复时钟与通用符号
- fix: 恢复合并中误删的 _recalc_costs（本地价格表重算，防 GLM 等价格回退）

### v1.0.12
- feat: 开机自启动（设置页「登录时启动」开关）
- fix: Codex token 快照去重，避免重复累计

### v1.0.11
- fix: Codex 跨 rollout 去重，避免子代理和分叉任务重复累计父任务 Token

### v1.0.10
- fix: Codex 实时配额抓取（plan / 周配额 / 重置时间）
- fix: Codex 按时长检测配额窗口，跳过重复 token 快照
- fix: 多设备同步稳定性

### v1.0.9
- fix: 多设备同步按日期边界对齐，修正跨设备采集时差导致的 range 串台

### v1.0.8
- feat: 点击模型行展开详情（输入/输出/缓存读写/命中率/单价）
- feat: 回顾新增「Loop Engineering !!」「Loop滴神」成就（连续 24/7 活跃）
- fix: GLM 5.2 价格映射修复（不再按 Opus 价计算）
- fix: 同步数据成本自动修正（本地价格表重算对端模型成本）

### v1.0.7

### v1.0.6
- perf: 脚本性能优化 10 倍（6.5s→0.6s），CPU 占用从 ~22% 降至 ~1%
- fix: 首次加载失败自动重试 3 次，不再直接显示错误
- fix: Python 路径探测，解决 GUI 应用 PATH 缺失问题

### v1.0.5
- fix: 彻底消除外部 zstd 二进制依赖，根治 Gatekeeper 拦截问题
- fix: Swift 内置 CZstd 解压修复（帧边界精确定位）
- feat: 设置关闭工具卡片后菜单栏同步隐藏对应额度
- feat: 设置页手动检查更新按钮
- fix: 移除过时的 zstd 安装提示

### v1.0.4
- feat: 回顾支持时间周期筛选（今日/本周/本月/今年/全部），模型用量联动
- feat: 新增「永动机」成就（24h 全时段活跃）
- fix: 成就命名优化（俱乐部→先生）
- fix: Claude 额度条缺失时显示 zstd 安装提示

### v1.0.3
- feat: 主页顶部动态升级按钮，有新版本自动显示，一键升级
- feat: 24 小时自动检查更新
- feat: 品牌升级「時計」→「知度」(Token + Insight = Tokei)
- fix: Claude Desktop 配额条不显示（zstd 路径发现 + 二进制打包）
- fix: 下载超时保护（5 分钟）+ 失败自动恢复

### v1.0.2
- feat: 久坐提醒语音播报
- feat: 按模型显示 token 总量 + 缓存命中率
- feat: 设置页 GitHub 链接按钮
- fix: 菜单栏无配额时兜底显示今日总 token 或品牌图标
- fix: 3 处文件句柄泄漏（Claude/Gemini/Pi 扫描）
- fix: OpenCode 成本纳入每日汇总

### v1.0.1
- fix: Claude Code 按 message ID 去重，修复重复计数问题
- fix: Claude Code 扫描 subagent/workflow 日志（之前遗漏）
- fix: Codex 额度过期后自动归零，解决刷新不及时问题
- feat: 设置页增加「检查更新」按钮 + "已是最新"反馈
- fix: 应用内自动更新支持

## Star History

<p align="center">
  <a href="https://star-history.com/#cclank/tokei&Date">
    <img src="https://api.star-history.com/svg?repos=cclank/tokei&type=Date" width="600" alt="Star History Chart">
  </a>
</p>

---

<a id="english"></a>

## English

Tokei is a **macOS menu bar app** that tracks usage, cost, and quotas across **seven AI coding tools** in real-time. Usage analytics are local-first; optional quota cards reuse an existing local sign-in.

**Features:** Real-time monitoring (30s refresh, two menu bar styles, three density modes) · Cost estimation (317 models, OpenRouter pricing) · Dashboard (daily chart, weekly heatmap) · Time ranges (today/week/month/year) · Project-level tracking · Multi-device sync (Git-based, Mac + Linux) · Annual Wrapped · Keep awake · Sit reminder · Privacy-first (local usage logs, explicit quota controls) · [Compare with CodexBar](https://tokei.lanshuagent.com#compare)

**Supported tools:** Claude Code, Codex CLI, Gemini / Antigravity, Pi, OpenCode, ZCode, DeepSeek Harness

For full documentation, visit [tokei.lanshuagent.com](https://tokei.lanshuagent.com).

## License

MIT

菜单栏供应商图形取自 [Simple Icons](https://github.com/simple-icons/simple-icons)，图形资源按 [CC0 1.0](https://github.com/simple-icons/simple-icons/blob/develop/LICENSE.md) 提供。
