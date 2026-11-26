# TokenMeter

macOS 菜单栏 token 用量统计器，灵感来自 [CodeBurn](https://codeburn.app/zh-CN/docs/menubar)：
常驻菜单栏显示**当日含缓存 token 总量 + 预估费用**，左键点开完整面板，右键出功能菜单。
支持 **15 个 AI 编程工具**（含 Google Antigravity）的用量统计与实时任务状态，**纯本地运行**：只读本机会话日志，不上传任何数据。

## 功能

- **菜单栏**：`⬢ 1234.5万 · $1.23`（当日含缓存总量 + 预估费用）
  - **左键**打开面板 / **右键**（或 Ctrl+点击）弹出菜单：打开面板、设置…、立即刷新统计（⌘R）、检查更新…、退出（⌘Q）
  - **燃烧动画**随实时速率分五档，菜单栏火焰从 12 pt 连续放大到 23 pt，面板和悬浮坞同步显示火势。
  - 平稳时焰尖轻摆，微旺（≥4K tokens/s）时向一侧卷起；旺盛（≥15K）时双焰交错。猛燃（≥30K）会随横甩迸出金色火星，爆燃（≥50K）时火舌沿焰身上卷，火星更密。
  - **宽度自适应**：菜单栏拥挤时自动收起速率、只留用量（147pt → 81pt）；设置里可选「自动 / 总是显示 / 不显示」
  - 空闲时火苗停在静止档，不跑动画
- **面板**（左键点击菜单栏图标）：
  - 范围切换：今天 / 昨天 / 近 7 天 / 近 30 天 / 本月 / 上月 / 全部（一行分段选择器，带弹性滑块，按系统本地时区）
  - 口径切换：含缓存 / 不含缓存（影响用量与占比；费用按分量计价不受影响），选择会记住
  - 总览卡片：用量、预估费用、缓存命中率（= 缓存读 / (输入 + 缓存读)）
  - 按工具（agent harness）条形榜：token 量、占比、费用
  - 按模型榜：token 量、占比、费用、来源工具
  - 按项目榜：从日志 cwd / 项目目录解析仓库名（含 dsh 的 unicode 转义目录名解码），回答"哪个 repo 最烧钱"
  - **环比**：与上一个等长周期对比（近 7 天 vs 前 7 天），并给出本月按当前速度的**整月预测**
  - 每日用量：**柱状图**（固定最近 30 天，缺失日补零）与 **GitHub 风格日历热力图**（全部历史、8 档配色）可切换，切换有淡入淡出
  - 日历格子可点选：下方显示当天总量、费用，以及按模型/工具拆分的前 5 项；切到日历默认选中今天
  - 逐小时用量图：今天/昨天范围为当日 24 小时明细；其他范围为按钟点分布汇总
  - **使用习惯**：周几 × 小时 的 7×24 热力图（统计**全部历史**，与所选范围无关），回答「一周里什么时候最烧钱」
  - **项目 × 模型 / 工具 × 模型**：点开任意项目或工具行，展开它用到的模型构成（token、占比与费用）
  - 统计进行时显示**真实进度条**（已处理 / 总文件数）+ 当前数据源 + 剩余时间估算 + 灰色骨架屏占位，不再空白干等
  - **导出 CSV**：把当前范围的明细（日期×工具×模型×项目×各分项 tokens×费用）导出，方便自己对账
  - 记住滚动位置：下次打开面板直接停在原处，不再先闪顶部
  - 键盘：`⌘R` 刷新、`Esc` 关闭、`⌘,` 打开设置；切换别的应用时自动收起
  - 悬浮坞底部工具状态列：15 个 harness 全部配官方品牌图标，三态指示灯（运行/待阅读/空闲）
  - 侧边悬浮坞：贴边吸附在屏幕左/右边缘的**纯黑舱体**（凹弧喇叭口融进屏边、始终置顶、全空间可见、四角全透明），显示今日用量/费用/燃烧速率或命中率；按住拖拽脱离为圆角浮块，松手滑向较近一侧并形变融合；设置可切换左/右、位置记忆、双击回位；**点击弹出完整大面板窗口**，解决菜单栏空间被其他 App 挤压的问题
  - 数据源诊断放在设置窗口的「数据来源」卡片里（面板内不再占位），也可用 CLI `tokenmeter sources` 查看
- **CLI**：`tokenmeter [report|top|export|watch|verify|sources|activity]`，完整参数见 `tokenmeter --help`
  - `top -n 5` 排行（模型/项目/工具）、`export -r 7d --out x.csv` 导出明细
  - `watch --interval 3` 实时刷新、`verify` 数据体检、`activity --json` 当前在跑什么
  - 英文输出：`TOKENMETER_LANG=en tokenmeter report`
- **首屏秒级出数**：冷启动先扫最近 2 天改动过的日志，**约 20 秒**就能看到今天/昨天的真实数据，其余历史在后台补齐（旧版要空等 6–7 分钟）
- **数据体检**：内置自检会主动发现「数字可能算错了」的情况——非法/未来日期、异常大的单条分桶、缓存命中率异常、有日志但没解析出用量、模型缺价格等，设置窗口里直接列出
- **数据来源页**：每个源一行，显示今日用量、扫描文件数、最后写入时间，以及该源自述的说明（如「该版本 Qoder 未在本地记录 token 用量」）
- **文件级扫描缓存 + 增量解析**：首次全量需要几分钟；之后日常刷新**零点几秒**完成
  - 压缩日志（DSH 的 zstd）按**帧边界增量解析**：只解压新追加的帧，几 MB 的活跃会话几乎零成本
  - 活跃文件的缓存判定允许「比上次更大」（append-only），不会因为文件一直在写就每次全量重解析
  - 缓存格式向后兼容，升级新版本**不会**触发全量重建
- **日志变化自动刷新**：监听各工具日志目录，按需节流——面板展开 20s / 燃烧中 45s / 完全空闲 120s（不会为了刷新而持续轮询耗电）
- 预算告警：设置日/月预算（USD），达到 80% / 100% 发系统通知（每档每周期一次）；超支时菜单栏文字变红；面板显示预算进度条
- **界面支持中英文**：设置里可切换「跟随系统 / 中文 / English」；数字单位也跟着语言走（中文用 万/亿，英文用 K/M/B）
- **独立设置窗口**（页脚「设置」/右键菜单/`⌘,` 打开）：外观（6 种主题色、菜单栏显示样式、开机自启）、侧边悬浮坞、预算提醒、悬浮坞显示的工具、模型价格表编辑器（直接写 pricing.json，可一键恢复内置表）、关于

## 支持的数据源

| 来源 | 日志位置 | 取数字段 |
| --- | --- | --- |
| Claude Code | `~/.claude/projects/**/*.jsonl`（含 subagents） | `type=assistant` 的 `message.usage{input_tokens,cache_creation_input_tokens,cache_read_input_tokens,output_tokens}`，按 message.id 去重 |
| Codex CLI / Desktop | `~/.codex/sessions/**/rollout-*.jsonl` 与 `.jsonl.zst`（新版会话为 zstd 压缩）、`archived_sessions/` | `event_msg.payload.type=token_count` 的 `info.last_token_usage`（单次增量），模型取 `session_meta.payload.model` / `thread_settings.model` / `base_instructions.provenance.model` |
| DSH（DeepSeek Harness） | `~/.dsh/sessions/*/*/session.v*.jsonl.zstd`（zstd） | `assistant/message` 事件的 `data.usage{inputTokens,outputTokens,cacheReadTokens,cacheWriteTokens}`；模型取 `data.stream` 里 finish chunk 的 `replayState.response.model` |
| WorkBuddy | `~/.workbuddy/traces/*/trace_*.jsonl` | generation span 的 `span_end.toolOutput`（原始 chat.completion 响应数组）里的 `usage{prompt_tokens, completion_tokens, prompt_tokens_details.cached_tokens/cache_write_tokens}`；被 `tracePayloadTruncated` 截断的 toolOutput 用碎片提取兜底 |
| OpenCode（含 OpenChamber 等客户端） | `~/.local/share/opencode/opencode.db` | 兼容两套表结构：旧 `message` 表的 `data.tokens{input,output,reasoning,cache{read,write}}`/`data.modelID`；新 `session_message` + `session_v2` 的 `data.tokens`/`data.model.id` |
| Hermes | `~/.hermes/state.db` + `~/.hermes/profiles/*/state.db` | `session_model_usage` 表（input/output/cache_read/cache_write_tokens、last_seen） |
| ZCode | `~/.zcode/cli/db/db.sqlite` | `model_usage` 表（model_id、started_at、input/output/reasoning/cache_creation/cache_read_input_tokens） |
| Kiro | `~/Library/Application Support/KiroUser/globalStorage/kiro.kiroagent/dev_data/devdata.sqlite` | `tokens_generated` 表 |
| Copilot CLI | `~/.copilot/cli/state.db` | `local_runtime_token_usage` 表 |
| MiniMax Code | `~/.minimax/runtime-state.sqlite` | `token_usage` 表 |
| Qoder | 旧版 `~/.qoder*/db.sqlite`；macOS Electron 版 `~/Library/Application Support/com.qoder{c,n}*.../main.sqlite` | 旧布局取 `chat_message.token_info/model_info`；Electron 布局取 `chat_session_messages.payload_json` 里的 usage（**实测该版本本地不写用量**，面板会提示） |
| OpenMausBot | `~/.openmausbot/usage/*.jsonl` | 每行 usage 字段（模型名去掉 `chatgpt-http::` / `auto/` 等驱动前缀） |
| Antigravity（Google） | `~/.gemini/{antigravity,antigravity-ide,antigravity-cli}/brain/*/.system_generated/logs/transcript_full.jsonl` | `PLANNER_RESPONSE` 事件的 `model` / `input_tokens` / `cache_read_tokens` / `output_tokens`；项目取 `conversation_summaries.workspace_uris`。只读 `transcript_full`，跳过 `chunks/` 切片避免重复计量 |
| Reasonix | `~/.reasonix/usage.jsonl` | 每行 usage 字段 |
| Droid | `~/.factory/sessions/**` | 会话 JSON 的 `tokenUsage` 字段 |

所有来源均为「存在即扫描」：本机没有对应日志时自动跳过，不影响其他来源。
Cursor、Gemini CLI、Trae、Grok Bot 的本地日志不含可解析的 token 级用量（云端计费 / 加密库），未接入。
新增来源只需实现 `TokenMeterCore.UsageSource` 协议；日志格式变化请提 `new-source` issue。

### 统计口径说明

- **含缓存** = 输入 + 输出 + 缓存读 + 缓存写（= 请求的 prompt + completion 总量）
- **不含缓存** = 纯新鲜输入 + 输出（缓存读、缓存写都不计）
- 缓存读 / 缓存写分别按各家官方缓存单价计费；不同统计工具对「缓存写是否算新鲜输入」处理不同，TokenMeter 两种口径同时提供、可一键切换

## 安装与运行

**要求**：macOS 14 或更高版本。

1. 到 [Releases](https://github.com/kzhw615/TokenMeter/releases/latest) 下载 `TokenMeter.app.zip`
2. 解压后把 `TokenMeter.app` 拖进「应用程序」文件夹
3. 首次打开：右键点 App →「打开」（未签名应用需要这一次确认）
4. 菜单栏出现图标即成功；点图标看面板，右键出菜单

开机自启：设置窗口 → 外观 → 勾选「登录时自动启动」。

### 关于「屏幕录制」权限

悬浮坞的液态玻璃折射需要屏幕录制权限（采样坞背后的内容做折射，纯本地、不外传）：

- **授权一次即可**：发布包用固定的自签名身份签名，各版本共用同一身份，
  所以 macOS 的授权在升级后会保留，不用每次重新点
- 若折射效果消失，坞的右键菜单会多出一项「允许背景折射与自动字色…」，点它即可恢复
- 想完全避开这个权限：设置里把坞材质换成「黑色」（纯色，不需要任何权限）

> 首次运行会扫描历史日志（几 GB，约 6–7 分钟），面板会显示进度条；之后是秒级增量刷新。
> 想从源码构建或使用 CLI，见 [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md)。

**命令行工具已随 App 一起安装**，无需额外步骤：

```bash
/Applications/TokenMeter.app/Contents/Resources/tokenmeter report    # 直接用完整路径
# 或安装到 PATH（install.sh 会自动放到 ~/.local/bin）
tokenmeter report
```

CLI 用户可以只用命令行，不需要安装 App：

```bash
tokenmeter report                 # 今天
tokenmeter report --range 30d     # 近 30 天
tokenmeter report --range all --json
tokenmeter sources                # 查看数据源状态
```

## 自动更新

- 启动时检查一次（距上次检查不足 20 小时会跳过），运行期间**每天 10:00** 再检查一次
- 有新版本时，面板顶部出现提示条、右上角出现橙色更新图标
- 点「一键更新」：自动下载 → 校验完整性 → 替换应用 → 重启；失败会回滚到旧版本
- 不想更新就点 × 忽略；也可以点「下载页」自己去下载
- 只比对版本号，不上传任何数据

关闭自动检查（高级）：`defaults write local.tokenmeter.menubar disableUpdateCheck -bool YES`

## 预估价格

内置价目表覆盖 **110+ 个模型**（USD / 1M tokens，2026-11 更新），按「明细价优先 → 型号前缀 → 家族兜底」的顺序匹配：

- **OpenAI**：GPT-6 系列（astra 10/50、6.1-sol 2/10、6.1-terra 1/5、6-luna 0.1/0.5）、GPT-5.6 / 5.5 / 5.4、GPT-5 Mini、codex 系列等
- **Anthropic**：Opus 5.5（4/20）、Opus 4.8/4.7/4.6/4.5（5/25）、Fable 5 / 5.1、Mythos 5.1、Sonnet 5.5/5（2/10）、Sonnet 4.6（3/15）、Haiku 5.5（0.1/0.5）、Haiku 4.5（1/5）
- **Google**：Gemini 4 Argon / Carbon（2/10）、3.1 Pro（2/12）、3.8 / 3.7 Flash（0.75/3.75）
- **DeepSeek**：V4 Pro（标准价 1.32/3.96）、V4.1 Flash（0.3/1.2）、Chat（0.28/0.42）。**高峰时段（北京时间工作日 9-12 / 14-18）按标准价，其余时段 50%**
- **国产模型**：GLM-5.3 / 5.2 / 5.1（1.4/4.4）、GLM-5.3-FlashX / Flash、DeepSeek、MiniMax M3.1 / M3 / M2.7、Kimi K3.1 / K3 / K2.7 / K2.6、MiMo V2.6 / V2.5、通义千问、混元 HY4 / HY3、阶跃 Step、美团 LongCat
- **其他**：Grok 4.7 / 4.6 / 4.5 / 4 Fast、Cursor Composer 2.5
- **家族兜底价**：未单列的型号按家族估价（GLM 1.4/4.4、豆包方舟 0.11/0.28、MiniMax 0.3/1.2、混元 0.15/0.4、千问 0.4/1.2、阶跃 0.5/2、MiMo 0.4/2）
- **免费模型**：GLM-4.7-Flash 官方免费，费用记 0

**自定义价格**：编辑 `~/Library/Application Support/TokenMeter/pricing.json`（首次启动自动生成）。
格式 `{"prices":[{"pattern":"子串(小写无关)","input":2,"output":10,"cacheRead":0.1,"cacheWrite":2.5}]}`，
按顺序第一个命中的 pattern 生效。

> 文件里带 `templateVersion` 字段表示这是自动生成的模板：**升级新版本时会自动换成最新价目**，你在其中自行添加的型号会被保留。
> 若你把 `templateVersion` 删掉，则该文件会被视为完全自定义表，不再随版本更新。

未命中任何规则的模型费用记 0，并在面板底部与 `tokenmeter verify` 中提示。

## 性能

数字都是本机实测（Apple Silicon，约 1.3 万条分桶 / 7600 个日志文件）：

| 场景 | 数值 |
| --- | --- |
| 空闲常驻 CPU（含 30fps 火苗动画） | **约 8%** 单核 |
| 内存 footprint | 约 **106 MB** |
| 增量扫描（热缓存） | **约 140 ms** |
| 冷启动首屏数据 | 约 **20 秒**（后台补齐历史） |
| 冷启动首次全量 | 6~7 分钟（仅一次） |
| 聚合汇总（七个范围） | 约 **0.28 秒** |

做法上值得一提的几处：

- 火焰动画走 `CALayer.contents` 而不是每帧重设 `NSImage`/`button.image`——后者会让整条菜单栏重新合成（实测 28% → 8%）
- 目录只遍历一次、遍历时顺手取 `mtime/size`，指纹查询不再重复 `stat`（Codex 扫描 110ms → 59ms）
- 逐桶缓存模型名/价格/日期，避免每个桶都做字符串归一和价格表线性匹配
- 压缩日志按 zstd **帧边界增量解析**，只解压新追加的部分
- 面板关闭时销毁 SwiftUI 视图树，不跟随数据重绘

## 已知限制

- Cursor、Gemini CLI、CodeBuddy、Pi、Grok、OpenClaw、Kimi 无可解析的 token 级本地日志，未接入
- **Qoder 当前版本不在本地记录用量**：`logs/.../segments/*.jsonl` 里的 `turn.finished` 虽然有 token 字段但恒为 0，主库对应字段也缺失，真实用量在服务端。数据源已接好，哪天它开始写用量无需改代码即可统计
- **Trae / Trae SOLO CN 无法支持**：`ModularData/ai-agent/database.db` 为加密库（文件头非 SQLite），其余仅 Electron 会话日志
- 费用为**估算**：按官方公开单价 × 本地日志口径折算，不等于实际账单（折扣、Batch、区域加价、高峰时段等未计入）
- Codex `token_count` 为会话内增量事件，极早期版本日志若无该事件则统计不到
- 首次扫描大日志（数 GB + 数千个压缩会话）需要几分钟，面板显示真实进度与骨架屏；之后为秒级增量
- **任务状态是估算**：15 个工具里只有 WorkBuddy 提供真实已读回执（`sessions.unread`）；DSH 用日志尾部事件（`turn/end` 表示结束）判定；其余数据源只能靠「日志新鲜度 + 最近 10 分钟」启发式，长工具执行期间可能提前判定为结束
- `codex-auto-review`（Codex 内部自动审查模型）官方无公开单价，默认记 0，可在 pricing.json 补

## 跨平台状态

| 平台 | 状态 |
| --- | --- |
| macOS | ✅ 完整体验：菜单栏 App + CLI |
| Windows | ✅ CLI（`tokenmeter.exe`）已真机验证（Win10 19045 / Swift 6.4.2，2026-11-09）：jsonl 系数据源（Claude Code / Codex / DSH / WorkBuddy 等）可用；**不提供托盘应用**（Windows 打包链维护成本过高）；SQLite 系来源暂为 macOS 专属；DSH 压缩日志需 `zstd.exe` 在 PATH；中文输出先 `chcp 65001` |
| Linux | ❌ 不支持（不提供 CLI 也不做编译验证）。请在 macOS 或 Windows 上使用 |

Windows 构建：安装 [Swift 工具链](https://www.swift.org/install/windows/) 后 `swift build --target tokenmeter -c release`，产物 `.build\release\tokenmeter.exe`；中文输出请先 `chcp 65001` 切换控制台 UTF-8。WSL 内的 harness 日志扫描在规划中（Phase 3）。

## 开发与构建

想改代码、从源码构建、或自己发版？见 [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md)。

本机数据位置（排查问题时有用）：

- 扫描缓存：`~/Library/Caches/TokenMeter/scan-v1.json`（按文件大小 + mtime 指纹增量复用，删掉即重建）
- 自定义定价：`~/Library/Application Support/TokenMeter/pricing.json`（删除即恢复内置价格表）

## 许可

MIT License（见 [LICENSE](LICENSE)）。价格表数据来源于各厂商公开定价页，仅用于本地估算。
微旺、旺盛和猛燃的焰形改编自 Chirag 的《Fire flame》，适用 Lottie Simple License。[火焰素材许可](Assets/Flame-LICENSE.txt)
