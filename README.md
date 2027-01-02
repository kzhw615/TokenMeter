# TokenMeter

macOS 菜单栏 token 用量统计器，灵感来自 [CodeBurn](https://codeburn.app/zh-CN/docs/menubar)：
常驻菜单栏显示**当日含缓存 token 总量 + 预估费用**，左键点开完整面板，右键出功能菜单。
支持 **17 个 AI 编程工具**（含 Google Antigravity、oh-my-pi、CodeBuddy）的用量统计与实时任务状态，并把其他工具（如 Cursor、Gemini CLI、Trae）的 CSV 导出导入统计，**纯本地运行**：只读本机会话日志，不上传任何数据。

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
  - **总览明细**　标题旁有小箭头的三栏都可以点。鼠标移入时，当前栏会高亮。点击后可在弹窗顶部切换明细和异常提醒。
  - **订阅额度**　默认只显示能读到剩余比例的订阅，额度用完会显示 0%。一行最多显示三家，其余点「更多」查看。悬停可看各组当前受限的周期和重置时间，点工具名查看全部周期。
    - 点标题右侧的「显示」可勾选要看的订阅，选择会保留。全部取消后仍可从这里重新勾选，或打开「自动选择可读取的订阅」。选择只影响主面板，悬浮坞和后台查询不变。
    - 时钟表示上次读数。手选的订阅暂时读不到额度时显示破折号，点开可查看原因。点「刷新」可重查，Claude Code 只重新读取最近的本地快照。TokenMeter 只在本机缓存额度快照，不保存登录凭据。
    - **Codex** 每分钟通过本机 ChatGPT 登录态查询官方接口，显示套餐、每周和 5 小时额度及 Credits 余额。
    - **Antigravity** 约每 5 分钟调用 `agy usage --json`。左半环和第一个百分比表示 Gemini，右半环和第二个百分比表示 Claude 与 GPT。每组分别取每周和 5 小时额度中较低的剩余比例。例如 `86%/0%` 表示 Gemini 仍有 86%，Claude 与 GPT 这一组已用完。
    - **OpenCode Go** 约每 5 分钟通过官方 CLI 的 `opencode api --standalone experimental.usage.limits` 读取当前工作区的 5 小时、每周和每月额度。月度以官方账单周期为准。请在支持该命令的 OpenCode CLI 中登录订阅所在工作区，无需另填密钥。确认已退出登录或工作区没有 Go 后会清除旧额度。
    - **Claude Code** 在「订阅额度 → 显示 → Claude Code → 接入设置」确认接入一次。需要 Claude Code 2.1.80+ 和支持[状态栏额度](https://code.claude.com/docs/en/statusline#rate-limit-usage)的 Claude 订阅。正常对话收到回复后才有读数，按实际返回显示 5 小时和 7 天额度，过期窗口自动移除。纯 API Key 用量不会换算成订阅余额。
      - 确认后才会修改 Claude Code 用户设置中的 `statusLine`，默认文件为 `~/.claude/settings.json`。已有命令会继续接收原始输入并显示原有输出。可从同一入口断开。项目级状态栏覆盖用户设置时，该项目可能没有读数。TokenMeter 仅保存百分比、重置时间及读取时间，不向 Claude 发送提问。
    - **GitHub Copilot CLI** 安装并登录支持 [`account.getQuota`](https://github.com/github/copilot-sdk/blob/main/docs/features/usage-and-billing.md#account-quota-and-premium-interactions) 的官方 CLI 后自动查询。约每 5 分钟读取一次，使用当前账号，不开启聊天。兼容多周期和旧版月度高级请求额度。无限、未知及代码补全额度不计入剩余比例。该接口仍属实验功能，旧版 CLI 可能需要升级。
    - **额度利用助手**　结合每个额度窗口的剩余额度、窗口时长与重置时间，按当前速度外推到重置时预计还剩多少，提示「可能用不完 / 节奏正常 / 可能提前用完」。当窗口进入最后 20% 且还剩 40% 以上额度时，面板「订阅额度」下方会显示即将重置提醒，悬浮提示与 `tokenmeter quota` 同步显示节奏建议，并可在「设置 → 额度利用助手」开启系统通知：每个窗口每个重置周期最多提醒一次，开启时请求通知权限。
  - **点击用量**查看会话排行，按用量或费用排序。顶部显示可归属用量与所选总量。支持 Codex、DSH、Claude Code、新版 WorkBuddy、Antigravity、Oh My Pi 和 CodeBuddy。Claude Code 子代理文件单列，旧版 WorkBuddy traces 等无法可靠识别会话的记录仍计入总量。界面只显示会话短标识，不展示对话正文或日志路径；会话行的**文件夹按钮**可直接打开所属项目文件夹（DSH / Codex / Claude Code / Oh My Pi / WorkBuddy / CodeBuddy 且能解析到真实目录时），**日志按钮**用于在 Finder 中显示会话日志。
  - **点击预估费用**查看比上期多花或少花在哪。按项目、工具、模型或三者组合查看增减额，按变化的绝对值排序，展开可以核对输入、输出、缓存读写。两期都按当前价目表计算。今天只比较双方已结束的小时，凌晨不足一小时不计算变化。全部历史没有上期。
  - **点击缓存命中率**查看缓存读写带来的预估净节省。范围以打开弹窗时左上角的日期、工具和项目为准。「今天」从本地零点算起，包含本小时已统计的用量。选「全部」才累计所有已记录的历史。计算时先假设缓存读写都按普通输入单价计费，再减去实际采用的缓存估价。结果可为负，缺价部分单独提示。命中率本身仍为缓存读 /（输入 + 缓存读）。
  - **右键任一总览卡片**可打开「异常提醒」。默认关闭。设定阈值后，按工具观察最近 10 分钟新增的含缓存用量，覆盖全部项目。每个工具 20 分钟内最多提醒一次。增量来自连续的完整扫描，启动、长时间暂停或读取失败后重新取基准。日志批量落盘时，观察时间可能晚于实际调用时间。
  - 按工具（agent harness）条形榜：token 量、占比、费用
  - 按模型榜：token 量、占比、费用、来源工具
  - 名称显示不全时，将鼠标停在项目行或工具、模型名称上即可查看全名。带 `≈` 的项目会同时说明名称来源。
  - 按项目榜：从日志 cwd / 项目目录解析仓库名（含 dsh 的 unicode 转义目录名解码），回答"哪个 repo 最烧钱"。隐藏目录里的独立 git 仓库（如 `~/.omp/local-plugins/omp-shortcut-hints`）也算项目；OpenMausBot 任务工作区显示为「OpenMausBot 任务」。
  - **非项目会话**：不在项目目录里启动的会话不再混进项目榜，单列在「按项目」下方并按原因分组——**临时目录**（/tmp、/var/folders）、**家目录**（~）、**工具/任务目录**、**未知项目**，每类可悬停看原因。Oh My Pi 这类 cwd 是临时/家目录的会话，还会用该会话工具调用实际工作目录投票推断项目（最高票 ≥3 且 ≥1.5× 次高票才采用；名称带 `≈` 和「推断」说明，平票不猜）。
  - **环比**：与上一个等长周期对比（近 7 天 vs 前 7 天），并给出本月按当前速度的**整月预测**
  - 每日用量：**柱状图**（固定最近 30 天，缺失日补零）与 **GitHub 风格日历热力图**（全部历史、8 档配色）可切换，切换有淡入淡出
  - 日历格子可点选：下方显示当天总量、费用，以及按模型/工具拆分的前 5 项；切到日历默认选中今天
  - 逐小时用量图：今天/昨天范围为当日 24 小时明细；其他范围为按钟点分布汇总
  - **使用习惯**：周几 × 小时 的 7×24 热力图（统计**全部历史**，与所选范围无关），回答「一周里什么时候最烧钱」
  - **项目 × 模型 / 工具 × 模型**：点开任意项目或工具行，展开它用到的模型构成（token、占比与费用）
  - 统计进行时显示**真实进度条**（已处理 / 总文件数）+ 当前数据源 + 剩余时间估算 + 灰色骨架屏占位，不再空白干等
  - **面板导出 CSV 和小票**沿用当前日期、工具、项目与含缓存选项。CSV 保存前可核对范围、行数与合计。小票可单独选日期，预览、复制和保存使用同一份数据。菜单栏右键的「导出今日全部用量 CSV」独立导出今天的全部项目和工具。读取失败时暂停受影响范围的导出，仍可单独选择正常的工具。
  - 记住滚动位置：下次打开面板直接停在原处，不再先闪顶部
  - 键盘：`⌘R` 刷新、`Esc` 关闭、`⌘,` 打开设置；切换别的应用时自动收起
  - 悬浮坞底部工具图标显示运行、待阅读、空闲三种状态。悬停或通过辅助功能可查看工具名、状态及判断依据。工具顺序可自定义：**在坞里长按图标约 0.35 秒后上下拖动直接换位**，或在设置里拖动工具名排序，或右键该工具选「上移 / 下移」；设置里可一键「恢复默认顺序」。
  - **悬浮坞额度环**　Codex、Antigravity、OpenCode（Go 订阅）、Claude Code 和 Copilot CLI 图标外的亮弧表示剩余订阅额度。同一模型组取剩余比例最低的周期，独立的模型组分段显示。悬停图标可查看各周期的百分比、本地重置时间和倒计时，小环标出各段对应的周期。停在左侧状态灯上仍可查看任务详情。
    - 剩余不超过 30% 时转橙，不超过 10% 时转红，用完显示红色虚线空环。没有可用数据时不画环。刷新失败或到期后，旧读数会变暗，等新数据返回再更新。
    - 与面板共用额度数据，悬停不会额外发起查询。工具开始运行时图标渐亮，待阅读时保持全亮，空闲后渐暗。开启 macOS「减少动态效果」可关闭图标渐变、扫光和卡片入场动画。
  - 侧边悬浮坞：贴边吸附在屏幕左/右边缘的**纯黑舱体**（凹弧喇叭口融进屏边、始终置顶、全空间可见、四角全透明），显示今日用量/费用/燃烧速率或命中率；按住拖拽脱离为圆角浮块，松手滑向较近一侧并形变融合；设置可切换左/右、位置记忆、双击回位；**点击打开与菜单栏图标相同的完整面板**（复用同一个窗口，不会弹出第二个重叠面板），解决菜单栏空间被其他 App 挤压的问题
  - 数据源诊断放在设置窗口的「数据来源」卡片里（面板内不再占位），也可用 CLI `tokenmeter sources` 查看
- **订阅回本与跨工具套餐**：
  - 「设置 → 订阅与回本」的「订阅制工具」用于单工具包月（例如 ChatGPT 里的 Codex、Claude 里的 Claude Code）：标记工具、填月费并选择每月重置日与时刻，按各自扣费周期评估回本倍率。
  - 「设置 → 订阅与回本」的「跨工具订阅套餐」用于跨多个工具共享的包月套餐：填套餐名、Provider（日志里的供应商标识，如 `opencode-go`）、月费和「重置时间」（「每月 X 日 HH:mm」选择器，如 OpenCode Go $10/月、每月 15 日 10:00 重置就选「每月 15 日 10:00」）。日志中能识别 Provider 的来源有 OpenCode（`providerID`）、DSH（模型命名空间或 provider 字段）、Oh My Pi（`provider` 字段）和 OpenMausBot（模型命名空间如 `opencode-go/...`）；同一 Provider 在所有工具里的调用会合并计算，同一工具里走其他 Provider/API 的用量不会被误算进套餐。其他来源仍然使用单工具订阅。
  - **重置时间可设置（每月固定循环）**：每个跨工具套餐、每个单工具订阅都能单独选择「重置时间」：界面是「每月 [1–31 日] [HH:mm]」选择器（默认每月 1 日 00:00），**不是一次性日期**；选定的日期与时刻每月重复，例如设为每月 15 日 10:00，在 1 月 2 日查看时当前周期为 **2026-12-15 10:00 至 2027-01-15 10:00**，下个月 2 月 15 日 10:00 起又是新周期（当前显示为 1 月 15 日 10:00 至 2 月 15 日 10:00）。选择器下方单独显示「下次重置 2027-01-15 10:00 · 距下次重置 …」与当前周期范围。遇到没有该日期的短月取月末并保留时刻（例如每月 31 日 08:15 → 2 月 28/29 日 08:15）。「订阅回本」按各订阅各自的当前周期汇总等效价值并计算回本倍率，面板、`tokenmeter subscriptions`、`/subscriptions` 与 MCP 都显示周期范围与重置时间。用量按小时分桶：整点重置最精确；非整点重置时，重置所在小时整桶归入上一周期（例如 10:30 重置时 10:00–10:59 桶算上一周期，新周期从 11:00 桶开始）。月费按整月计入；预算提醒与「预估费用」卡片的按量/订阅拆分仍按自然日/月或当前所选时间范围，不随扣费周期改变。
  - 主面板新增「订阅回本」区块：显示各订阅当前周期的总等效价值、月费合计、整体回本倍率、净省或未回本，并按跨工具套餐和单工具订阅逐项显示重置时间、当前周期范围、等效价值（套餐额外列出各工具拆分）。同一笔调用同时被套餐与单工具订阅覆盖时，等效价值只算一次（从单工具回本中扣除套餐已覆盖部分）；但两个配置的月费都会计入，建议不要重复标记同一套餐。若已有工具同时被标记，套餐编辑器会给出提示。
  - 「预估费用」卡片在命中订阅时把副标题拆成「按量 / 订阅」；「按工具」榜给套餐覆盖的工具标「套餐」、单工具订阅标「订阅」，展开工具行可看套餐等效与单工具回本倍率。「设置 → 预算告警排除订阅（工具与套餐）」开启时，预算提醒、菜单栏超预算变红以及 MCP/HTTP 的 `/budget` 都只统计未命中订阅的按量费用。
  - CLI：`tokenmeter subscriptions [--json]` 查看各订阅当前扣费周期的回本（`--json` 的 `cycle` 含 `anchorDay`、`resetHour`、`resetMinute`、`startDay`/`endDay`/`resetDay`、`startAt`/`endAt`）；MCP 新增 `tokenmeter_subscriptions`（共 6 个只读工具）；HTTP 新增 `/subscriptions`。
- **AI 复盘与问数**：点击面板标题栏的 ✨ 按钮，使用本机已登录的 Codex / Claude Code / OpenCode 生成用量复盘，或直接用自然语言提问（如「哪个项目最费？」「缓存命中怎么样？」）。只发送汇总数字、额度提示和最多 12 条会话短标题（前 30 字，可在设置关闭），不发送完整对话，也不保存分析结果；工具选择在「设置 → AI 复盘与问数」。CLI 可用 `tokenmeter review` / `tokenmeter ask "问题" [--ai-provider codex|claude|opencode|auto]`。
- **给其他 Agent 的自监控接口**：
  - `tokenmeter mcp`：MCP stdio server，提供 `tokenmeter_usage`、`tokenmeter_live`、`tokenmeter_quota`、`tokenmeter_budget`、`tokenmeter_status`、`tokenmeter_subscriptions` 六个只读工具，让 Codex、Claude Code 等 Agent 在启动重任务前查询额度/预算/用量/订阅回本，或在任务中了解当前燃烧情况。Codex 配置示例（`~/.codex/config.toml`，请用绝对路径）：
    ```toml
    [mcp_servers.tokenmeter]
    command = "/Users/you/.local/bin/tokenmeter"
    args = ["mcp"]
    ```
    Claude Code 可用 `claude mcp add tokenmeter -- ~/.local/bin/tokenmeter mcp`。
  - `tokenmeter serve [--port 8765]`：只读 HTTP JSON API，仅监听 `127.0.0.1`，端点 `/health`、`/status`、`/usage?range=today&tool=&project=&include_cache=1&limit=8`、`/live`、`/quota?fresh=0`、`/budget`、`/subscriptions`。
  - 只读本机用量/额度/预算并复用扫描缓存；不提供写入或执行接口；`/quota?fresh=1` 或 MCP `fresh=true` 才会实时查询订阅额度。
- **导入外部用量（CSV）**：Cursor、Gemini CLI、Trae 等工具的本地日志不含 token 级用量时，可把官方用量导出整理成 CSV，用 `tokenmeter import usage.csv [--tool 工具] [--replace]` 写入 `~/Library/Application Support/TokenMeter/imports/`，之后与本地来源同口径统计、筛选、计价和导出。
  - 表头：`date,hour,tool,model,project,input,output,cache_read,cache_write`；`date` 必填（`YYYY-MM-DD`），`model` 必填，`hour` 可选（0–23，默认 0），`tool` 可用 `--tool` 统一指定，`project` 缺省为 `-`。逗号千分位、引号字段（RFC 4180）、常见别名（`day`/`source`/`input_tokens`/`output_tokens`/`cache_read_input_tokens`/`cache_creation_input_tokens` 等）均可识别。坏行会报行号并拒绝导入；重复文件名需 `--replace` 才会覆盖。导入会归一化并检查缺价模型，提示在设置 → 模型价格表补充。
  - 示例：`tokenmeter import cursor-usage.csv --tool Cursor`；归一化后的 CSV 位于导入目录，也可直接放入该目录由「导入用量」来源扫描（每行计 1 次请求）。
- **实时 Agent 指挥台**：面板新增「实时指挥台」区块，展示运行中工具（今日用量/费用/最后活动）、活跃与近期会话（项目/工具/模型、用量费用、短标题、最后写入时间；**文件夹按钮打开项目目录**，**日志按钮在 Finder 中显示会话日志**）以及异常提示（运行中但长时间无新日志、单会话消耗过高、缓存命中率偏低、长任务）。CLI 用 `tokenmeter live [--json]` 查看同一份数据。
- **CLI** 支持 `report`、`top`、`insights`、`sessions`、`subscriptions`、`quota`、`live`、`review`、`ask`、`serve`、`mcp`、`import`、`export`、`watch`、`verify`、`sources`、`activity`。完整参数见 `tokenmeter --help`。
  - `tokenmeter subscriptions [--json]` 查看跨工具套餐与单工具订阅在当前各自扣费周期（重置日期+时刻）的等效价值、月费、回本倍率、周期范围及按工具拆分。
  - `tokenmeter quota [--json]` 查看 Codex、Antigravity、OpenCode Go、Claude Code 和 Copilot CLI 的订阅额度与重置时间。独立 CLI 用户也可把 `tokenmeter claude-statusline` 设为 Claude Code 状态栏命令，建议使用可执行文件的绝对路径。
  - `tokenmeter insights -r 7d --project my-app --json` 查看指定项目的费用变化和缓存净节省。
  - `tokenmeter sessions -r month --tool Codex --by-tokens -n 5` 按用量列出前五个会话。省略 `--by-tokens` 时按费用排列。
  - `tokenmeter export -r 7d --tool "Claude Code" --project my-app --exclude-cache --out usage.csv` 按工具和项目精确匹配。未归属项目使用 `--project -`。不含缓存只改变用量合计，CSV 保留各分项及费用。
  - `tokenmeter verify --deep -n 20 --json` 从缓存中按修改时间由近到远，抽取最多 20 份静置至少 60 秒、指纹未变的 Codex 或 DSH 文件，重新解析并比较四项用量和请求数。默认上限 10。不会写回扫描结果。此核对只覆盖所选本地文件，无法证明供应商账单正确。
  - `top -n 5` 排行（模型/项目/工具）、`export -r 7d --out x.csv` 导出明细
  - `watch --interval 3` 实时刷新、`verify` 数据体检、`activity --json` 当前在跑什么
  - 英文输出：`TOKENMETER_LANG=en tokenmeter report`
- **打开面板**时优先显示当天、同语言、同时区、同价目表的完整汇总快照。没有可复用缓存时先预览今天和昨天，历史补齐后再启用导出、明细和提醒。预览不会覆盖完整的启动快照。
- **数据体检**会提示非法日期、未来日期、异常大值、异常命中率、读取失败、有日志但没解析出用量及缺少价格等问题。未来日期的记录会保留用于核对，到对应日期才进入报表和预算。
- **数据来源页**：每个源一行，显示今日用量、扫描文件数、最后写入时间，以及该源自述的说明（如「该版本 Qoder 未在本地记录 token 用量」）
- **文件级增量扫描**会保留 Codex 未写完的尾行，DSH 压缩日志只提交完整帧。首次升级会定向重读旧 DSH 条目。后续如果解压失败，会保留上次可用结果并报告异常，下轮重试。
- **日志变化自动刷新**在面板展开时按 20 秒、收起且活跃时按 60 秒、空闲时按 180 秒节流。有待执行的刷新时，打开面板立即触发。对持续打开的日志，复用活动探测读到的修改时间补充系统目录事件。另有每 30 分钟的兜底统计。启用用量突增提醒后会额外检查采样间隔。
- 设置日、月预算（USD）后，达到 80% 或 100% 时请求系统通知。系统接受后才记为已提醒，失败会在后续统计时重试。
- **界面支持中英文**：设置里可切换「跟随系统 / 中文 / English」；数字单位也跟着语言走（中文用 万/亿，英文用 K/M/B）
- **独立设置窗口**（页脚「设置」/右键菜单/`⌘,` 打开）：**左侧模块目录 + 右侧对应内容**，切换模块不会丢失正在编辑的未保存内容（如项目规则、订阅套餐草稿）。目录含：外观（6 种主题色、菜单栏显示样式、开机自启）、侧边悬浮坞（含悬浮坞显示的工具）、预算提醒、额度利用助手、AI 复盘与问数、订阅与回本（单工具订阅 + 跨工具订阅套餐）、项目归类规则、模型价格（直接写 pricing.json，可一键恢复内置表）、数据与体检（数据来源 + 数据体检）、关于

## 支持的数据源

通过 **T3 Code** 发起的调用归入实际工具。升级后会自动补计本机仍保留的历史记录，无需清空缓存。比如通过 Antigravity 调用 Claude，用量归入「Antigravity」，模型列表中仍显示 Claude。其他工具继续按各自的本地日志统计，远端服务未在本机留下用量时无法补计。

| 来源 | 日志位置 | 取数字段 |
| --- | --- | --- |
| Claude Code | `~/.claude/projects/**/*.jsonl`（含 subagents） | `type=assistant` 的 `message.usage{input_tokens,cache_creation_input_tokens,cache_read_input_tokens,output_tokens}`，按 message.id 去重 |
| Codex CLI / Desktop | `~/.codex/sessions/**/rollout-*.jsonl` 与 `.jsonl.zst`、`archived_sessions/`，以及 `~/.t3/userdata/usage/codex-samples/*/*.jsonl` | 原生记录取 `token_count` 的 `info.last_token_usage`（单次增量）。T3 的补充记录取 `token_usage_record`，按线程和响应去重，归入原 Codex 会话。 |
| DSH（DeepSeek Harness） | `~/.dsh/sessions/*/*/session.v*.jsonl.zstd`（zstd） | `assistant/message` 事件的 `data.usage{inputTokens,outputTokens,cacheReadTokens,cacheWriteTokens}`；模型取 `data.stream` 里 finish chunk 的 `replayState.response.model` |
| WorkBuddy | `~/.workbuddy/projects/**/*.jsonl` 和 `~/.workbuddy/traces/*/trace_*.jsonl` | 新版读取 `providerData.usage`，旧版读取 generation span 的 `span_end.toolOutput`。两个目录都参与扫描、监听与活动探测。 |
| OpenCode（含 OpenChamber 等客户端） | `~/.local/share/opencode/opencode.db` | 兼容两套表结构：旧 `message` 表的 `data.tokens{input,output,reasoning,cache{read,write}}`/`data.modelID`；新 `session_message` + `session_v2` 的 `data.tokens`/`data.model.id` |
| Hermes | `~/.hermes/state.db` + `~/.hermes/profiles/*/state.db` | `session_model_usage` 表（input/output/cache_read/cache_write_tokens、last_seen） |
| ZCode | `~/.zcode/cli/db/db.sqlite` | `model_usage` 表（model_id、started_at、input/output/reasoning/cache_creation/cache_read_input_tokens） |
| Kiro | `~/Library/Application Support/KiroUser/globalStorage/kiro.kiroagent/dev_data/devdata.sqlite` | `tokens_generated` 表 |
| Copilot CLI | `~/.copilot/cli/state.db` | `local_runtime_token_usage` 表 |
| MiniMax Code | `~/.minimax/runtime-state.sqlite` | `token_usage` 表 |
| Qoder | 旧版 `~/.qoder*/db.sqlite`；macOS Electron 版 `~/Library/Application Support/com.qoder{c,n}*.../main.sqlite` | 旧布局取 `chat_message.token_info/model_info`；Electron 布局取 `chat_session_messages.payload_json` 里的 usage（**实测该版本本地不写用量**，面板会提示） |
| OpenMausBot | `~/.openmausbot/usage/*.jsonl` + `~/.openmausbot/events/*.ndjson` | 已结束回合读 usage 行（模型名去掉 `chatgpt-http::` / `auto/` 等驱动前缀）；正在进行的回合从事件流实时汇总，长任务期间统计也会更新 |
| oh-my-pi（omp） | `~/.omp/agent/sessions/**/*.jsonl` | 主对话取 `message.usage{input,output,cacheRead,cacheWrite}`（role=assistant）；标题生成、补全预测等辅助调用取 `model_usage` 行的 `usage`（单独计费，同样计入）。项目取会话 `cwd` 的目录名。 |
| CodeBuddy（CodeBuddy Code CLI，T3 Code 里的 Codebuddy Code） | `~/.codebuddy/traces/<pid>/trace_*.jsonl` | `span_end` 的 `type=generation`：`inputTokens`/`outputTokens`/`model`；`inputTokens` 含 `cached_tokens`（在 `toolOutput` 的 `usage.prompt_tokens_details`），扣出记作 cacheRead。项目从 `~/.codebuddy/logs/<日期>/<项目>__*.log` 的 `Workspace Path:` 首行按会话映射。 |
| Antigravity（Google） | `~/.gemini/{antigravity,antigravity-ide,antigravity-cli,antigravity-acp}/` 和 `~/.t3/userdata/providers/antigravity/*/antigravity-acp/` 下的 `brain/*/.system_generated/logs/` | 读取 `PLANNER_RESPONSE` 的模型和用量，项目取自所在目录的 `conversation_summaries.workspace_uris`。同一会话只取一份转录，优先使用 `transcript_full.jsonl`，缺失或为空时读取 `transcript.jsonl`，跳过 `chunks/` 切片。 |
| Reasonix | `~/.reasonix/usage.jsonl` | 每行 usage 字段 |
| Droid | `~/.factory/sessions/**` | 会话 JSON 的 `tokenUsage` 字段 |
| 导入用量 | `~/Library/Application Support/TokenMeter/imports/*.csv` | 归一化 CSV：`date,hour,tool,model,project,input,output,cache_read,cache_write`；用 `tokenmeter import` 写入或手动放置 |

所有来源均为「存在即扫描」：本机没有对应日志时自动跳过，不影响其他来源。
Cursor、Gemini CLI、Trae、Grok Bot 的本地日志不含可解析的 token 级用量（云端计费 / 加密库），未直接接入；可使用上面的 CSV 导入（Grok Bot 等若提供用量导出同样适用）。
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
tokenmeter import usage.csv --tool Cursor   # 导入外部 CSV 用量（重复时加 --replace）
```

## 自动更新

- 启动时检查一次（距上次检查不足 20 小时会跳过），运行期间**每天 10:00** 再检查一次
- 有新版本时，面板顶部出现提示条、右上角出现橙色更新图标
- 点「一键更新」：自动下载 → 校验完整性 → 替换应用 → 重启；失败会回滚到旧版本
- 不想更新就点 × 忽略；也可以点「下载页」自己去下载
- 只比对版本号，不上传任何数据

关闭自动检查（高级）：`defaults write local.tokenmeter.menubar disableUpdateCheck -bool YES`

## 预估价格

内置价目表覆盖 **110+ 个模型**（USD / 1M tokens，2027-01 更新），按「明细价优先 → 型号前缀 → 家族兜底」的顺序匹配：

- **OpenAI**：GPT-6 系列（astra 10/50、6.1-sol 2/10、6.1-terra 1/5、6-luna 0.1/0.5）、GPT-5.6 / 5.5 / 5.4、GPT-5 Mini、codex 系列等
- **Anthropic**：Opus 5.5（4/20）、Opus 4.8/4.7/4.6/4.5（5/25）、Fable 5 / 5.1、Mythos 5.1、Sonnet 5.5/5（2/10）、Sonnet 4.6（3/15）、Haiku 5.5（0.1/0.5）、Haiku 4.5（1/5）
- **Google**：Gemini 4 Argon / Carbon（4/20，缓存读 0.2）、Neon（3/15，缓存读 0.15）、Hydrogen / Helium（1.5/7.5，缓存读 0.075）、3.1 Pro（2/12）、3.8 / 3.7 Flash（0.75/3.75）
- **Antigravity Orchestrator 内部别名**：规划/执行角色 ID 按对应 Gemini 4 模型计价——`gemini-pro-orchestrator-neon` → Gemini 4 Neon（3/15，缓存读 0.15）；`gemini-pro-orchestrator`（旧名 Carbon）/ `gemini-pro-orchestrator-carbon` → Gemini 4 Carbon（4/20，缓存读 0.2）；`gemini-pro-orchestrator-argon` / `gemini-pro-orchestrator-g1-pro` → Gemini 4 Argon（4/20，缓存读 0.2）；`gemini-flash-worker-agy` 执行模型 → Gemini 4 Hydrogen（1.5/7.5，缓存读 0.075）
- **CodeBuddy `auto` 调度占位**：`auto` 是 CodeBuddy 的 Auto 模型调度标记，日志不记录被路由到的具体模型，官方按订阅积分计费、没有单一 token 单价；因此不单列模型、不列入未定价提示，但其 tokens 仍计入工具与总量
- **DeepSeek**：V4 Pro（标准价 1.32/3.96）、V4.1 Flash（0.3/1.2）、Chat（0.28/0.42）（均按公开价目原值计价）
- **国产模型**：GLM-5.3 / 5.2 / 5.1（1.4/4.4）、GLM-5.3-FlashX / Flash、DeepSeek、MiniMax M3.1 / M3 / M2.7、Kimi K3.1 / K3 / K2.7 / K2.6、MiMo V2.6 / V2.5、通义千问、混元 HY4 / HY3、阶跃 Step、美团 LongCat
- **其他**：Grok 4.7 / 4.6 / 4.5 / 4 Fast、Cursor Composer 2.5
- **家族兜底价**：未单列的型号按家族估价（GLM 1.4/4.4、豆包方舟 0.11/0.28、MiniMax 0.3/1.2、混元 0.15/0.4、千问 0.4/1.2、阶跃 0.5/2、MiMo 0.4/2）
- **免费模型**：GLM-4.7-Flash 官方免费，费用记 0

**项目归类规则**：在「设置 → 项目归类规则」直接维护（添加/修改/删除、逐条校验、保存后自动刷新统计），或手动编辑 `~/Library/Application Support/TokenMeter/project-rules.json`，写「路径前缀 → 项目」映射，把临时目录（如隔离 QA 工作区）或未归属路径里跑的会话算回项目：
```json
{"version": 1, "rules": [{"prefix": "/private/tmp/ledger-", "project": "记账"}]}
```
编辑器会拒绝空/相对路径前缀、空项目名、项目名 `-`、重复前缀，并标出对应行；修正后才能保存。前缀最长优先；命中的用量在按项目榜里带「规则」小标，展开有说明。改动后刷新/下次扫描会自动重解析未归属项目与已按规则归类的缓存条目（不会全量重扫）；普通已归属项目的已缓存会话不受前缀改动影响，之后新写入或重解析的会话才会应用规则。文件不存在时无效果。

**自定义价格**：编辑 `~/Library/Application Support/TokenMeter/pricing.json`（首次启动自动生成）。
格式 `{"prices":[{"pattern":"子串(小写无关)","input":2,"output":10,"cacheRead":0.1,"cacheWrite":2.5}]}`，
同一家族中更具体的匹配优先。例如先写 `qwen`，再写 `qwen-new`，后者仍会命中 `qwen-new`。互不包含的规则按行顺序取第一条。悬停面板里的模型名可查看命中的规则。编辑器会拒绝空模型名、重复规则、负数和无效价格，并指出出错行。保存后会按新价重算现有用量。

> 文件里带 `templateVersion` 字段表示这是自动生成的模板：**升级新版本时会自动换成最新价目**，你在其中自行添加的型号会被保留。
> 若你把 `templateVersion` 删掉，则该文件会被视为完全自定义表，不再随版本更新。

未命中任何规则的模型费用记 0，并在面板底部与 `tokenmeter verify` 中提示。

## 性能

在 Apple Silicon 上用 7,600 份**合成** Codex 日志做了本地对照。旧版取自 `v0.21.7`，当前源码按 Release 编译。每次追加一条 37 tokens 的记录，并检查统计值。单位为毫秒，表中为中位数。

| 场景 | v0.21.7 | 当前源码 | 每版样本 |
| --- | ---: | ---: | ---: |
| 常驻统计模型，无新记录 | 112 | 66 | 24 |
| 常驻统计模型，追加一条 | 952 | 111 | 24 |
| 单次命令行查询，无新记录 | 128 | 128 | 16 |
| 单次命令行查询，追加一条 | 184 | 129 | 16 |

常驻模型从调用刷新计到发布统计结果，包含文件缓存保存。命令行为 `report -r today --json --timing` 的完整进程耗时。表中未计系统传递日志事件、界面绘制或异步写入启动快照的时间，也无法据此推断耗电。实际速度会随来源数量、压缩比例和机器负载变化。可参考[开发文档](docs/DEVELOPMENT.md)复测。

日常刷新只重读变动文件，小幅变动先写差量。按日期去重后再做日期校验。相同小时内，若用量、价格、来源状态、语言和缓存版本等条件都不变，面板复用已有的七个范围汇总。

## 已知限制

- Cursor、Gemini CLI、Pi、Grok、OpenClaw、Kimi 无可解析的 token 级本地日志，未接入（CodeBuddy Code CLI 新版已在 `~/.codebuddy/traces` 写用量，已接入）
- **Qoder 当前版本不在本地记录用量**：`logs/.../segments/*.jsonl` 里的 `turn.finished` 虽然有 token 字段但恒为 0，主库对应字段也缺失，真实用量在服务端。数据源已接好，哪天它开始写用量无需改代码即可统计
- **Trae / Trae SOLO CN 无法支持**：`ModularData/ai-agent/database.db` 为加密库（文件头非 SQLite），其余仅 Electron 会话日志
- 费用为**估算**：按官方公开单价 × 本地日志口径折算，不等于实际账单（折扣、Batch、区域加价、高峰时段等未计入）
- Codex `token_count` 为会话内增量事件，极早期版本日志若无该事件则统计不到
- 首次扫描大日志（数 GB + 数千个压缩会话）需要几分钟，面板显示真实进度与骨架屏；之后为秒级增量
- **任务状态是估算**：17 个工具里只有 WorkBuddy 提供真实已读回执（`sessions.unread`）；DSH 用日志尾部事件（`turn/end` 表示结束）判定；Antigravity CLI、CodeBuddy CLI、Oh My Pi、OpenCode 以及 Codex / Claude Code 的非交互调用（`agy -p`、`omp --print`、`opencode run`、`codex exec`、`claude -p/--print` 等）另看对应 CLI 进程是否在运行（它们可能整轮结束才落盘，或因 `--ephemeral` / `--no-session-persistence` 完全不落盘）；其余数据源靠「日志新鲜度 + 最近 10 分钟」启发式，长工具执行期间可能提前判定为结束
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

- 扫描缓存位于 `~/Library/Caches/TokenMeter/`。主文件 `scan-v1.json` 和差量文件 `scan-v1.json.changes` 一起构成当前扫描结果。另有读写锁和分语言的启动快照。排查时可先用 `tokenmeter verify --deep`，或用 `tokenmeter report --no-cache` 全量对照。
- 自定义定价：`~/Library/Application Support/TokenMeter/pricing.json`（删除即恢复内置价格表）

## 许可

MIT License（见 [LICENSE](LICENSE)）。价格表数据来源于各厂商公开定价页，仅用于本地估算。
微旺、旺盛和猛燃的焰形改编自 Chirag 的《Fire flame》，适用 Lottie Simple License。[火焰素材许可](Assets/Flame-LICENSE.txt)
