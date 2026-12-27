# Tokei 计算逻辑

Tokei 主要读取本地 AI 工具日志，统计 token 用量与成本。额度查询按工具使用本地日志或已有的本机登录态；需要联网的查询会明确标注并提供开关。

---

## 1. 数据源

| 工具 | 日志路径 | 格式 |
|------|---------|------|
| Claude Code | `~/.claude/*/*.jsonl` | JSONL, `type=assistant` 行含 `message.usage` |
| Gemini / Antigravity CLI | `~/.gemini/antigravity-cli/conversations/*.db`、`~/.gemini/*/chats/session-*.json`、`${T3CODE_HOME:-~/.t3}/userdata/providers/antigravity/*/antigravity-acp/conversations/*.db` | SQLite (`gen_metadata` protobuf) / JSON (`messages[].tokens`) |
| Pi Coding Agent CLI | `~/.pi/agent/sessions/<project>/*.jsonl` | JSONL, `message.usage` |
| DeepSeek Harness | `~/.dsh/sessions/**/session.jsonl.zstd` | 多帧 zstd JSONL，最终 `assistant/message.data.usage` |
| OpenCode | `~/.local/share/opencode/opencode.db`，旧版回退 `~/.local/share/opencode/storage/message/ses_*/msg_*.json` | SQLite/JSON, `tokens` + `cost` |
| ZCode | `~/.zcode/cli/db/db.sqlite` | SQLite, `model_usage` Token 明细 |

---

## 2. Token 字段含义

不同工具的 API 返回口径不同,Tokei 统一为以下展示口径:

| 字段 | 含义 |
|------|------|
| `输入` | 非缓存输入 token(不含 cache_read) |
| `输出` | 输出 token |
| `缓存读` | 命中缓存的输入 token |
| `缓存写` | 写入缓存的输入 token |
| `推理` | 推理/思考 token(Codex reasoning, Gemini thoughts) |

### 各工具原始字段映射

**Claude Code** — `input_tokens` 仅包含非缓存输入:
- 输入 = `input_tokens`
- 输出 = `output_tokens`
- 缓存读 = `cache_read_input_tokens`
- 缓存写 = `cache_creation_input_tokens`

**Codex** — `input_tokens` 已包含缓存,`output_tokens` 已包含推理:
- 输入 = `input_tokens - cached_input_tokens`
- 输出 = `output_tokens`（含 `reasoning_output_tokens`）
- 缓存 = `cached_input_tokens`（`input_tokens` 的子集）
- 推理 = `reasoning_output_tokens`（`output_tokens` 的子集）
- 总量 = `input_tokens + output_tokens`（即 `total_tokens`）

新版日志读取 `token_usage_record.payload.usage`，按 `response_id` 去重；旧版
`event_msg/token_count` 仍兼容。双写时抵扣对应的旧快照，跨增量扫描保存待抵扣状态。
压缩上下文调用也计入；压缩后的上下文大小不当作一次调用用量。主卡片、Dashboard、
回顾及额度历史的 token 总量都不重复加缓存或推理字段。

Codex 的子代理和分叉 rollout 可能重放父任务历史。Tokei 使用 `session_meta.id`
识别当前会话,再从 `forked_from_id` 或
`source.subagent.thread_spawn.parent_thread_id` 找到父会话,并用
`total_token_usage + last_token_usage` 组成快照键扣除子会话开头复制的父会话前缀。
缺少父会话元数据时,只对较长的相同前缀做保守去重,避免把两个独立会话里偶然相同的
token 快照误删。

**Gemini CLI** — `tokens.input` 已包含缓存:
- 输入 = `tokens.input - tokens.cached`
- 输出 = `tokens.output`
- 缓存 = `tokens.cached`
- 思考 = `tokens.thoughts`

**OpenCode** — 字段独立:
- 输入 = `tokens.input`
- 输出 = `tokens.output`
- 缓存读 = `tokens.cache.read`
- 缓存写 = `tokens.cache.write`
- 推理 = `tokens.reasoning`

**Pi Coding Agent CLI** — 字段独立,与 OpenCode 展示口径一致:
- 输入 = `usage.input`
- 输出 = `usage.output`
- 缓存读 = `usage.cacheRead`
- 缓存写 = `usage.cacheWrite`
- 推理 = `usage.reasoning`(如果存在)
- 成本 = `usage.cost.total`(优先使用)

**DeepSeek Harness** — 底层字段互斥保存，卡片主口径与 Harness 自身一致:
- 输入 = `inputTokens + cacheReadTokens + cacheWriteTokens`
- 输出 = `outputTokens`（已包含 `reasoningTokens`）
- 缓存读、缓存写、推理作为输入/输出的组成明细展示
- 总量 = 输入 + 输出
- `deepseek-official` 路由固定采用 DeepSeek 官方直连价，不受 OpenRouter 价格更新影响
- 官方直连使用人民币原价，按下文历史切点和峰谷时段计费；第三方保留渠道价格

### 持久账本与日志清理

Codex、Claude、Pi、DeepSeek Harness 按可识别来源保存日快照。同日旧会话日志消失后，保留旧来源，再累计新来源；
同一来源的重复扫描不重复加总。Codex 无现存日志时仍从账本提供历史，Dashboard 和回顾
同时使用保留的模型及小时明细。来源标识以散列保存，并发保存合并来源，解析口径升级
可替换对应来源的旧快照。

旧版仅有日汇总的账本保留无法归属的余额，不把旧日总量与当前日志直接相加。
旧模型明细与余额不一致时归入 `unknown`；旧小时明细超过余额时不继续使用该小时分布，
保留有可靠时间戳的新记录。因此旧历史的小时合计可能小于总量，而不会伪造归属。
升级前已删除且未留存的调用无法重建；同一来源内部被截断、以及仅有数据库日汇总的
扫描器，仍无法凭日总量推断所有缺失事件。账本保护不是供应商逐请求账单的完整核销。

## 3. 缓存命中率

两种公式,取决于 `input` 是否包含缓存:

### Claude / Pi / OpenCode（输入不含缓存）

```
hit% = cache_read / (cache_read + cache_write + input) × 100
```

分母是全部输入 token(缓存读 + 缓存写 + 非缓存输入)。

### Codex / Gemini(input 已含缓存)

```
hit% = cached / input × 100
```

`input` 本身已包含 `cached`,所以直接用 `cached / input`。

---

## 4. 成本估算

### 定价来源(三级查找)

```
优先级: pricing_overrides.json > pricing.json > _DEFAULT_PRICES(内置兜底)
```

- `pricing.json` — 从 OpenRouter API 同步(`--update-prices`),每 1M token 美元单价
- `pricing_overrides.json` — 本地修正(write1h 价格、别名、缺漏),更新不覆盖
- `_DEFAULT_PRICES` — 内置硬编码,离线兜底

### DeepSeek 官方 API 人民币潮汐价格

DeepSeek Harness 的 `provider=deepseek-official`，以及 OpenCode 明确记录的 `providerID=deepseek` / `deepseek-official`，按请求时间使用官方人民币价格。未知渠道不凭模型名推断为官方；OpenRouter 等第三方继续使用其渠道价格。

下表单位均为 **人民币 / 百万 token**，每格按缓存命中输入 / 缓存未命中输入 / 输出排列：

| 生效时间（北京时间） | Flash 非高峰 | Flash 高峰 | Pro 非高峰 | Pro 高峰 |
|---|---|---|---|---|
| 2026-08-17 00:00 之前 | 0.02 / 1 / 2 | 同左 | 0.025 / 3 / 6 | 同左 |
| 2026-08-17 00:00 起 | 0.05 / 1.5 / 4.5 | 0.10 / 3 / 9 | 0.15 / 4.5 / 13.5 | 0.30 / 9 / 27 |
| 2026-09-10 12:00 起 | 0.02 / 1 / 4 | 0.04 / 2 / 8 | 不变 | 不变 |

- 高峰为北京时间周一至周五 09:00–12:00、14:00–18:00，其余时段为非高峰。
- Flash 兼容 `deepseek-flash`、`deepseek-v4.1-flash`、旧 V4 Flash 和 vision-exp 名称；Pro 不在 9 月 14 日切换为 Flash。
- 价格来自[官方人民币表](https://api-docs.deepseek.com/zh-cn/quick_start/pricing/)，新切点依据[9 月 10 日公告](https://www.deepseek.com/en/news/deepseek-v4-1-flash/)。历史表独立保留，不用新价反算旧调用。
- `cost` 始终表示美元，`cost_cny` 表示人民币。官方人民币费用不重复计入美元字段。采集、同步和原始导出保留原币。应用从 v1.1.21 起默认显示美元，可在「设置 → 通用 → 显示币种」切换人民币。
- 显示时先按币种汇总，再使用[欧洲央行同日参考汇率](https://www.ecb.europa.eu/stats/eurofxref/eurofxref-daily.xml)折算。每美元人民币数为 CNY/EUR 报价除以 USD/EUR 报价。美元合计为 `cost + cost_cny / 汇率`，人民币合计为 `cost × 汇率 + cost_cny`。各历史区间按当前缓存的同一汇率估算，不回写历史。订阅月费保留录入币种，切换显示币种不会更改月费或里程碑门槛。
- 每天刷新一次，设置显示报价日。失败保留最近一次有效报价，30 分钟后再试。需要换算却没有可用报价时显示「—」，同币种金额照常显示。
- Harness 与 OpenCode 的计费缓存版本升级，仍有原始日志的记录重新核算。仅剩旧账本且无法确认渠道和请求时间的历史费用保留原美元记录，不猜测兑换或重新定价。
- 聚合行可能包含同模型的官方与第三方调用，保留两币种金额，不以聚合 token 重算。此类行不展示可能误导的渠道单价。
- 其他工具仍保留各自日志/渠道计价路径；缺乏官方渠道身份的记录不会强制改为人民币。

### 模型名归一化

本地模型名 → OpenRouter canonical ID:
- `claude-opus-4-8` → `anthropic/claude-opus-4.8`
- `gpt-5.5` → `openai/gpt-5.5`
- `gemini-3.5-flash` → `google/gemini-3.5-flash`
- `:free` / `-free` 后缀去除,按基础价计算
- 未知模型按 `anthropic/claude-opus-4.8` 兜底(偏保守)

### Claude Code 成本公式

```
cost = input/1M × price_in
     + output/1M × price_out
     + cache_read/1M × price_cache_read
     + write_cost

write_cost:
  如果 API 返回 cache_creation.ephemeral_5m/1h 分档:
    = ephemeral_5m/1M × write5m_price + ephemeral_1h/1M × write1h_price
  否则:
    = cache_write/1M × write5m_price
```

### Claude Code 侧调用（cost-state）

Claude Code 的部分辅助调用没有单独的 `type=assistant` 用量行，例如 Haiku 处理网页搜索和读取、主模型压缩上下文。

会话结束时，Claude Code 将这些用量写入 `cost-state` 的 `modelUsage`，按模型保存整个会话的 Token、缓存档位、搜索次数和估算费用。续聊时从上次记录恢复后继续累加。

Tokei 将每行 `cost-state` 换算成一段用量。

```
本段增量 = 这一行 − 上一行            （任一数值回落 → 视为重新计数，整行即本段）
本段已记 = 本段内 assistant 消息用量  （主会话文件按行号；同会话 subagents/*.jsonl 按时间）
侧调用   = max(0, 本段增量 − 本段已记)，逐个模型、逐个字段
成本     = 按价格表计 Token + 搜索次数 × $0.01（消息和侧调用分别计入）
```

- 每段按模型生成事件，以本段最后一条带时间戳的记录归日。缓存写先扣除消息已记录的 5 分钟和 1 小时用量，再对剩余部分计价。
- 长提示费率取决于单次请求。对有长提示费率的模型，侧调用优先用 Claude Code 的有效 `costUSD` 增量扣除消息费用，缺少有效差值时按基础费率估算。
- 账本沿用主会话文件的来源标识，重复结算行的增量为 0。
- 「按模型」的搜索次数来自 `cost-state` 和消息里的 `web_search_requests`，按上述规则去重。网页读取次数只来自模型消息的 `web_fetch_requests`。仅记录工具调用和结果的 WebFetch 日志无法归属到处理网页的模型。
- 会话还没结束（没有 cost-state）时看不到侧调用，结束后下一轮扫描补上。
- 实测：`claude-haiku-5-5` 输入 14,092 / 输出 680 / 搜索 1 次，按此口径算得 $0.0117492，与 Claude Code 记录的 `costUSD` 完全一致。

缓存写入价格两档:
- `write5m` = OpenRouter 的 `cache_write` 价(5 分钟 TTL)
- `write1h` = Anthropic 为 `2 × input_price`(1 小时 TTL)

### Codex 成本公式

```
cost = (input - cached)/1M × price_in
     + cached/1M × price_cache_read
     + output/1M × price_out
```

高上下文加价(input > 272K tokens):
- 输入价 × 2
- 缓存价 × 2
- 输出价 × 1.5

### Gemini CLI 成本公式

```
cost = non_cached_input/1M × price_in
     + cached/1M × price_cache_read
     + (output + thoughts)/1M × price_out
```

思考 token 按输出价计费。

Antigravity Orchestrator 的内部名称需要映射到实际模型：

| 日志模型 | API 价格参照 | 输入 / 输出 / 缓存读（美元 / 百万 token） |
| --- | --- | --- |
| `gemini-pro-orchestrator-g1-pro` / `gemini-pro-orchestrator-argon` | Gemini 4 Argon | 2 / 10 / 0.10 |
| `gemini-pro-orchestrator` | Gemini 4 Carbon | 2 / 10 / 0.10 |
| `gemini-flash-worker-agy` | Gemini 4 Hydrogen | 1.5 / 7.5 / 0.075 |

模型角色来自 [Antigravity 官方说明](https://antigravity.google/docs/models#orchestrator)，
价格按 [Google 官方价目表](https://aistudio.google.com/docs/pricing)于 2026-11-17 核对。
Carbon / Argon 表内优惠价截至 2026-11-30。这里估算 API 等价成本，订阅额度和实际扣款由服务方决定。
旧日账本只重算这些内部名称的成本，保留 Token、计时和其他模型；思考 Token 单独标为「推理」。

### Pi Coding Agent CLI / OpenCode 成本

Pi 优先使用会话 JSONL 中的 `usage.cost.total`；OpenCode 优先读取 SQLite `message.data` 中的 `cost` 字段，旧版 JSON 文件同口径。若 Pi 成本字段缺失，或 OpenCode 成本为 0 且模型能匹配价格表，则按统一价格表用 input/output/cache_read/cache_write 回退估算。

## 5. 额度/配额

### Claude(套餐用量)

从 Claude Desktop 的 Chromium HTTP 缓存读取 `/usage` 响应(zstd 压缩):
- `q5` — 5 小时窗口已用百分比
- `q7` — 日窗口已用百分比
- `q5_reset` / `q7_reset` — 重置时间

### Codex(rate_limits)

从 rollout JSONL 中 `rate_limits` 字段读取:
- 根据 `window_minutes` 识别窗口,不依赖 primary / secondary 的固定含义
- `p5` — 5 小时窗口已用百分比(`window_minutes=300`)
- `pw` — 周窗口已用百分比(`window_minutes=10080`)
- `r5` / `rw` — 重置时间
- `plan_type` — 套餐类型

兼容 Codex 新旧返回结构:旧结构通常是 primary=5h、secondary=周;新结构可能只有 primary=周。

### Codex Luna Reserve(第二缸油)

OpenAI 给 Codex 的 fallback 额度:常规高级模型额度见底后,会话切到 `gpt-reserve`,
单独计量、单独重置,不占用主额度。日志特征:

- 用量:`turn_context`/`session_meta` 的 `payload.model` 为 `gpt-reserve`;
  同一文件可先走主额度后切 Reserve,因此事件级以 `token_count` 的
  `rate_limits` 为准(`limit_name=gpt-reserve` 或 `limit_id=base_model_inference`,
  主额度是 `limit_id=codex`)
- 额度:`limit_name=gpt-reserve` 的 `primary`(周窗口)的已用百分比与重置时间,
  与主额度独立展示
- 成本:Reserve 按 Luna 级别计价(`openai/gpt-5.6-luna` $0.20/$1.20),
  不吃 `gpt-5.5` 兜底;展示名为 `Luna Reserve` 而非裸 `GPT`
- 主用量/Daily/回顾/项目足迹均扣除 Reserve 部分,互不重叠

重置卡使用当前 Codex 登录态只读查询
`/backend-api/wham/rate-limit-reset-credits`。本地仅缓存可用数量和到期时间，不保存卡片
ID、邀请信息或个人资料；每天最多自动查询一次，最近一张卡到期后立即更新，失败后
6 小时再试。未登录或仅使用 API Key 时不请求；401/403 静默隐藏或沿用未过期缓存，
Codex 刷新登录 Token 后立即重试。

## 6. 时间区间

所有工具按相同的 6 个区间聚合:

| 区间 | 含义 |
|------|------|
| `today` | 今天(本地时区) |
| `yesterday` | 昨天 |
| `week` | 本周(周一起) |
| `last_week` | 上周 |
| `month` | 本月 |
| `year` | 本年 |

同一条记录可能同时属于多个区间(如今天的数据同时计入 today / week / month / year)。

---

## 7. 总 Token 数

菜单栏显示的"总 token"是当前会话(最近修改的 JSONL 文件)的全部 token 总和:

```
session_total = input + output + cache_read + cache_write
```

卡片内各区间的总 token 同理,按区间累加各字段后求和。

### Codex 续跑日志分段

同一 thread ID 可对应多个运行时日志分段，不能按记录数只选最大的文件。对含 response ID 的分段保留未覆盖响应，再在同任务分段间按 response ID 去重；冷扫描、增量追加和归档副本使用一致口径。旧日志无响应身份时保留既有副本选择策略。采集器 revision 5 / Codex parser 5 触发旧缓存重建。

### 续跑与历史账本边界修复

- Codex 分段覆盖关系变化（包括多个分段变为单个完整分段）时重建去重结果；旧格式通知先于响应记录时，已计入的事件补齐 response ID。增量扫描与重新扫描使用相同的响应身份。
- DeepSeek Harness 从无来源明细的旧账本迁移时，已完整重建 token 的零余额不再保留旧币种费用；仍有无法重建的历史 token 时保留旧费用，不猜测历史汇率或渠道。
- OpenCode 仅有按日汇总的历史账本且日志不完整时，保留原日快照，避免新计价版本覆盖更大的历史总量。此时费用保持旧口径，直到现存日志恢复完整；无法据此精确分离被删除记录和后续新增调用。
- 项目排行显示人民币费用；活动热图颜色按每日 token 量计算，费用标签仍按美元、人民币分别显示，币种之间不相加。

### Antigravity 额度周期和容量估算

- 额度读数优先取本机正在运行的 Antigravity 桌面版或命令行语言服务；读不到时，用 T3 Code 的 Antigravity 登录运行 `antigravity usage --json`（agy 1.5.22 起支持，与 T3 Code 的额度面板同一做法）。登录凭据复制到临时目录供这次运行使用，运行结束即删除，T3 的原文件不改动；读数缓存 5 分钟。`1970-01-01` 的重置时间表示窗口尚未使用，按无重置时间处理。
- 额度是账号级的：每台设备上传自己读到的各窗口已用百分比和重置时间，账号只以邮箱哈希标识，不上传邮箱、套餐或读取细节。本机读不到时，使用同一账号其他设备 20 分钟内的最新读数；本机未登录时只接收唯一可识别账号的最新读数，多账号冲突时暂停回退并提示诊断。缺少账号标识的设备不参与匹配。借来的读数只用于显示和额度轨迹，不记为本机的周期锚点，也不再从本机上传。
- 提前回满后到第一次使用之前，窗口的重置时间会随当前时间不断后移。这期间的空读数与下一条读数的窗口重叠，属于同一个周期：周期从回满时刻算起，到最终确定的重置时间为止，不再切出零消耗的短周期。窗口整期空闲、与下一条不重叠的读数仍单独成段。
- 周期统计、预测和额度轨迹与现有周额度口径保持一致，仅记录 Gemini、Claude/GPT 的周额度；官方单列 Argon 周额度时，Argon 用量从共享 Gemini 池中分离。
- 周期 Token 与 API 成本合并本机和匹配账号的同步设备所记录的 Antigravity conversation DB 生成事件，排除 Gemini CLI JSON/JSONL。按会话与事件身份去重，以秒级时间戳精确截取 `[周期开始, min(周期结束, 当前秒 + 1))`。
- 输入计数已含缓存读取，Token 总数为 `input + output + thoughts`，缓存不再重复相加。费用沿用各事件模型的当前价格。
- `antigravity_quota_usage.json` 仅保留事件身份哈希、时间、模型与 Token 元数据，独立于合并 Gemini 账本，避免重复计入全局统计；源数据清理后仍可重算最近约一年的周期，价格更新也可重新计价。
- 整周期容量估算为 `参与统计的设备已记录 Token / 已用额度百分比 × 100`，API 成本同理。这是按已记录模型组合折算的满额度容量，额度读数为账号级，缺少同步读数或事件的设备可能使估计偏低。
- Antigravity 有非零有效额度读数和已记录用量就直接估算，不设 3% 起算门槛；读数过期、用量为零或结果超出数值范围时不显示估算。无法归属的非零用量仅使已记录用量标注为近似，不关闭整个额度池的预测；零 Token 记录不影响完整性。不同周额度池的百分比互不合并。

### 菜单栏与托盘 Token 用量

- 显示内容可选额度百分比、Token 或组合，用量来源独立保存，默认 Claude、Codex；已有额度设置保持原值。今日与卡片使用同一设备范围和计数规则，Codex 包含单列的重置卡用量，`reason` 已包含在输出中，不再相加。
- 本周期沿用额度轨迹的当前周期，以实际重置时间匹配（容差 120 秒），不能用自然周汇总代替。Claude、Codex 使用周周期，Antigravity 按对应额度窗口计算。本机模式只取周期设备明细中的本机部分，全部设备模式取周期合计；未知设备归属不冒充本机用量。
- Gemini / Antigravity 的今日用量沿用合并卡片；本周期按设备范围合计 Antigravity 各个当前周额度池，不含 5 小时窗口及 Gemini CLI。缺少任何已知周额度池的周期记录时显示「—」，不把部分合计作为完整用量。
- 缺失、过期或不匹配的周期显示「—」，已确认的零用量显示 `0`，近似周期保留 `≈` 标记。Mac 双用量按来源顺序取前两项，单用量取最大的工具，悬停显示精确数值；Windows 在托盘悬停提示中显示，过长时使用紧凑数值以适应系统长度限制。

### 1.1.12 分析与提醒

- 相同日期、设备和工具集合下，主面板和汇总页合并有效请求直方图取 TTFT 中位数，输出速度为有效输出总量除以有效耗时。命中率使用缓存读除以未命中输入、缓存读和缓存写之和，零命中的工具也计入分母。详见[输出速度口径](docs/output-speed.md)。
- 分析以设备账本中的本地日期为准，首尾天都计入。按工具和模型分组。P90、P95 用有效直方图累计数量定位向上取整的秩，在桶内插值。历史快照缺少直方图时不能还原分位数。缺少计时的日期留空。未命中输入估价按当前已知基础输入单价估算，无法复原逐请求长上下文和折扣。思考占比只用同时有思考和回复数量的记录，Codex 先从输出中扣除已包含的思考量。
- 每日模型费用合计与历史日费用不同的记录保留原始数据，分析使用模型明细并提示。周报按周一开始，同期采用上一 ISO 周年相同周和相同已过天数。无对应周期或基期没有消耗则不提供变化百分比。订阅比较为本月同币种 API 估价除以月费，不代表真实账单或官方额度。
- 会话按工具、设备、匿名会话标识合并。跨天时长只加总各天的首末事件间隔，缺一天计时则未知。近五分钟激增统计只处理有时间戳的本地缓存事件，不向服务器提交新增会话明细。
- 周期剩余量等于估计整期容量减去已记录用量。每日预算以剩余天数均分，不足一天按一天。用量进度超过时间进度时，耗尽时刻按周期起点加已过时长除以已用比例估算。新周期数据稀少、使用强度或模型组合变化都会影响估算。
- 低额度通知仅在启用并授权后，按来源和重置窗口判断新鲜读数是否向下跨过阈值。跨多个阈值只发最低项。回满要求观测到窗口前进、旧窗口已结束和 100% 的新读数。首次采样不发通知。小幅波动仅平滑显示，不改变原读数。
- Claude T3 来源按实例记录，可手动确认与 Claude 登录共用历史。未关联时分开显示。Antigravity 新读数与周期按账号哈希隔离，旧版缺少账号标签的历史保留在磁盘，不能自动归到新账号。
