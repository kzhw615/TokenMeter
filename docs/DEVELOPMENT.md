# 开发与构建

面向想改代码、从源码构建或自己发版的维护者。**普通用户请只看 [README](../README.md)。**

## 目录结构

```
Package.swift                    SwiftPM：TokenMeterCore 库 + tokenmeter CLI + TokenMeterApp
Sources/TokenMeterCore/          模型 / 聚合 / 价格 / 扫描缓存 / 行读取器
Sources/TokenMeterCore/Sources/  各工具解析器（实现 UsageSource 协议）
Sources/tokenmeter/              CLI
Sources/TokenMeterApp/           AppKit 菜单栏（NSStatusItem）+ SwiftUI 面板 / 悬浮坞 / 设置窗口
  ├── main.swift                 纯 AppKit 入口（避免 SwiftUI Scene 自建空窗口）
  ├── StatusBarController.swift  菜单栏图标、左键面板、右键菜单
  ├── SideDock.swift             侧边悬浮坞（拖拽 / 吸附 / 融合形态）
  ├── SettingsView.swift         独立设置窗口
  └── Resources/harness/         工具图标 PNG
Scripts/test_isolated.py         使用临时用户目录跑 Swift 测试
Scripts/test_cli.py              命令行端到端回归
Scripts/build_app.sh             构建 + 组装 .app + ad-hoc 签名
Scripts/install.sh               一步到位：构建 + 安装到 /Applications + 重启
Scripts/release.sh               发版：打 tag + 打包 + 创建 GitHub Release
Scripts/make_icons.py            生成 App 图标与菜单栏模板图标
Scripts/make_flames.py           导出火焰图集与静态图
docs/                            本文件 + 发版说明规范
desktop/                         Tauri v2 实验性托盘应用（见下）
.research/                       官方定价页抓取存档（定价依据）
```

## 从源码构建

```bash
./Scripts/install.sh            # 构建 + 安装到 /Applications + 重启（推荐）
# 或只构建不安装：
./Scripts/build_app.sh          # 产出 build/TokenMeter.app 与 build/tokenmeter
open build/TokenMeter.app
```

要求 macOS 14+ 与 Xcode Command Line Tools。构建和安装脚本默认读取根目录的 [VERSION](../VERSION)。开始交付新版本前，先把该文件更新为新的版本号。显式传入版本号时，以传入值为准，便于按标签复现构建。

火焰 PNG 随源码提供。修改火焰画稿时编辑 `Scripts/flame_frames.js`，在装有 Google Chrome、Python Playwright 和 Pillow 的 Mac 上运行 `python3 Scripts/make_flames.py`。它会重新导出 7 张透明图集和一张静态图，保留原有的 App 图标。猛燃和爆燃分别提供面板和大图标两种火星画稿。

平稳、微旺、旺盛、猛燃的图集各有 20 列 × 18 行，360 帧覆盖 6 秒。平稳和微旺隔帧播放，每秒 30 帧，旺盛和猛燃每秒 60 帧。爆燃保留 0.22.11 的两套画稿和 1.48 秒周期，每套 9 列 × 5 行，共 45 帧。导出时 `Scripts/pack_blast.swift` 按原版的整组可见范围裁剪，用 AppKit 把每帧缩到 38 × 38 像素。

菜单栏、悬浮坞与面板共用 `FlameTicker` 的起点，由 `FlameSheet` 通过 Core Animation 切换取图区域，空闲时停止。调整导出规格时同步修改 `TokenMeterApp.swift` 中的 `FlameTier.layout`，检查两种坐标方向下的跨行、首尾衔接和换档。设置 `TOKENMETER_HEARTBEAT`（秒）会改用逐帧诊断模式，测正常播放时应取消该变量。

## CLI

```bash
swift build -c release --product tokenmeter
.build/release/tokenmeter report --range 30d --timing   # --timing 输出各阶段耗时
.build/release/tokenmeter sources                       # 数据源状态（文件数 / 禁用）
.build/release/tokenmeter activity --json               # 当前是否有会话在跑
.build/release/tokenmeter debug-activity                # 各源活动探测耗时 + 状态判定依据
.build/release/tokenmeter verify                        # 数据体检（检查数字层面的隐患）
.build/release/tokenmeter verify --deep -n 10 --json    # 核对静置的 Codex / DSH 文件
.build/release/tokenmeter insights -r 7d --project demo --json
.build/release/tokenmeter sessions --tool Codex -r month --by-tokens
```

## 测试

```bash
python3 Scripts/test_isolated.py
python3 Scripts/test_isolated.py -c release
swift build -c release
python3 Scripts/test_cli.py
# 可选。7,600 份合成 Codex 日志，每类 24 轮，校验数字及主缓存未被重写。
python3 Scripts/test_isolated.py -c release -Xswiftc -DTOKENMETER_BENCHMARK --filter RefreshBenchmark
```

在 macOS 上安装 `zstd` 后运行压缩日志用例。Swift 测试脚本设置临时 `HOME`、`CFFIXED_USER_HOME`、`TM_TEST_HOME` 并清除继承的 `TOKENMETER_*` 配置，结束后删除临时目录。直接运行 `swift test` 会跳过依赖隔离目录的 App 刷新测试。CLI 脚本可用 `--binary 路径` 指定待测程序。

CI 在推送 main 或创建 PR 时运行隔离测试和 CLI 回归。大样本计时只在显式启用时运行。计时从调用模型刷新起，到结果发布为止，先预热再分别报告无变化和追加日志的中位数与 P95。绝对耗时随机器变化，回归断言覆盖结果、快照复用和差量落盘。

> Linux 不是支持目标，CI 也不再编译验证 Linux。如果新增了依赖 SQLite3 等 Apple 专属能力的数据源，
> 注意不要在不带平台门控的共享代码（如 `ActivityDetector`）里直接引用它们。

## 发版流程

```bash
# 1. 本地验证：构建 + 安装 + 重启，确认 App 正常
./Scripts/install.sh <新版本号>

# 2. 发版：打 tag + 推送 + 打包附件 + 创建 GitHub Release
./Scripts/release.sh <新版本号> "$(cat notes.md)"
```

附 Release Notes 写作规范见 [RELEASE_NOTES_GUIDE.md](RELEASE_NOTES_GUIDE.md)：**面向用户描述「影响 + 需要做什么」**，不写开发机数据、第三方对比与内部术语。

修改已发布版本的说明：

```bash
gh release edit vX.Y.Z --notes-file /tmp/notes.md
```

## 数据与缓存

- 文件缓存保存在 `~/Library/Caches/TokenMeter/`。主文件 `scan-v1.json` 使用 v9 格式，`scan-v1.json.changes` 保存与主文件指纹绑定的修改及删除记录。macOS 上 App 和 CLI 共用 `.lock` 文件锁。差量大于 512 KiB 与主文件大小的 20% 中的较大值时重写主文件。读缓存请用 `ScanCache.load()`，单独解析主文件会忽略近期更新。
- Codex 增量偏移以已消费的记录为准，DSH 按 zstd 完整帧更新。旧 DSH 条目会单独迁移。大文件追加前抽样校验已消费内容的开头、中间和结尾，总计最多 12 KiB。这无法发现所有原地改写。若本地时区与缓存标记不同，要从日志时间戳重建本地日期和小时。旧 v9 无时区信息时先沿用本机时区。
- 汇总启动快照 `summary-v1-{zh,en}.json` 使用内部格式 4，仍能读取完整的格式 3。格式 4 只在 `all` 保存共用的趋势、日历和习惯矩阵，读取时还原七个范围。各范围的日统计、小时、排行、环比和预测分别保存。启动时要求同一天、时区和价格表匹配，预览或来源读取失败不会覆盖完整快照。
- 日志只追加任务状态时，仍扫描文件、保存读取偏移、更新会话索引。若上次扫描完整，缓存版本、统计小时、语言、时区、价格、来源状态和用量签名都匹配，且变动后的分桶内容和重复次数逐项相同，可复用汇总。并发合并后重新扫描。
- 排查差异时优先运行 `verify --deep --json`。它比较静置文件的四项计数和请求数，不写回汇总或扫描结果。另用 `report --no-cache` 对照全读。检查 `checked`、`skipped`、`unreadable` 和 `differences`，没有完成重算时无法判定缓存一致。
- 自定义定价：`~/Library/Application Support/TokenMeter/pricing.json`

## 关闭自动更新检查

```bash
defaults write local.tokenmeter.menubar disableUpdateCheck -bool YES
```

## 跨平台 CLI（Windows）

Windows 只提供 CLI（菜单栏 App 为 macOS 专属）。**Linux 不受支持**：

```bash
swift build -c release --target tokenmeter
```

- Windows：需安装 [Swift 工具链](https://www.swift.org/install/windows/)；DSH 压缩日志需 `zstd.exe` 在 PATH；中文输出先 `chcp 65001`
- SQLite 系数据源（OpenCode / Hermes / ZCode / Kiro / Copilot CLI / MiniMax / Qoder）为 macOS 专属
- Linux：不保证可编译（部分模块依赖 macOS 专属框架），不提供支持

## 实验性：Tauri 托盘应用

`desktop/` 是 Tauri v2 托盘应用（设计目标 Windows / Linux / macOS），复用 CLI 的全部统计能力（sidecar 调 `report --json` / `activity --json`）。

> ⚠️ 仅在 macOS 上 smoke 验证过，**不作为官方支持目标**：Windows 打包链（WiX/NSIS/sidecar 权限）维护成本过高。Windows 用户请用 CLI。

构建步骤：

1. 放置 sidecar：`./Scripts/prepare-sidecar.sh`
   （Windows 手动：`swift build --target tokenmeter -c release` 后把 `tokenmeter.exe` 复制为 `desktop/src-tauri/binaries/tokenmeter-x86_64-pc-windows-msvc.exe`）
2. 安装 [Rust](https://rustup.rs) 与 tauri-cli：`cargo install tauri-cli --version ^2`
3. `cd desktop/src-tauri && cargo tauri build` → 安装包在 `target/release/bundle/`

Tauri 版不支持右键菜单、无悬浮坞。
