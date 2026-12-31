import XCTest
@testable import TokenMeterCore

/// 其他 agent 非交互调用各类 CLI（codex exec / claude -p / opencode run / agy -p）时的
/// 进程兜底判定；以及常驻服务、空闲交互 TUI、help/version 等不得误判为「运行中」。
final class CrossAgentCLIActivityTests: XCTestCase {
    // MARK: - Codex

    func testActiveCodexExecInvocation() {
        // 真实用法（aidso-backlink-sync/scripts/launch.py）
        let launch = ["/Users/kzhw/.npm-global/bin/codex", "-a", "never", "exec", "--sandbox", "read-only",
                      "-c", "mcp_servers.tavily.enabled=false", "--ephemeral", "--skip-git-repo-check",
                      "-c", "model_reasoning_effort=\"low\"", "--output-schema", "classification.schema.json",
                      "-o", "choice.json", "-"]
        XCTAssertTrue(ActivityDetector.isActiveCodexExecCommand(launch))
        XCTAssertTrue(ActivityDetector.isActiveCodexExecCommand(["codex", "exec", "fix the bug"]))
        XCTAssertTrue(ActivityDetector.isActiveCodexExecCommand(["codex", "exec", "resume", "--last"]))
        XCTAssertTrue(ActivityDetector.isActiveCodexExecCommand(["codex", "exec", "review"]))
    }

    func testInactiveCodexCommands() {
        // ChatGPT.app 的常驻 app-server 与各类服务/瞬时命令
        let appServer = ["/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
                         "-c", "features.code_mode_host=true", "app-server", "--analytics-default-enabled",
                         "--listen", "unix:///tmp/codex.sock"]
        XCTAssertFalse(ActivityDetector.isActiveCodexExecCommand(appServer))
        XCTAssertFalse(ActivityDetector.isActiveCodexExecCommand(["codex", "app-server"]))
        XCTAssertFalse(ActivityDetector.isActiveCodexExecCommand(["codex", "exec-server"]))
        XCTAssertFalse(ActivityDetector.isActiveCodexExecCommand(["codex", "mcp-server"]))
        XCTAssertFalse(ActivityDetector.isActiveCodexExecCommand(["codex", "mcp"]))
        XCTAssertFalse(ActivityDetector.isActiveCodexExecCommand(["codex", "__daemon"]))
        // 交互 TUI / help / version
        XCTAssertFalse(ActivityDetector.isActiveCodexExecCommand(["codex"]))
        XCTAssertFalse(ActivityDetector.isActiveCodexExecCommand(["codex", "--help"]))
        XCTAssertFalse(ActivityDetector.isActiveCodexExecCommand(["codex", "exec", "--help"]))
        XCTAssertFalse(ActivityDetector.isActiveCodexExecCommand(["codex", "--version"]))
        XCTAssertFalse(ActivityDetector.isActiveCodexExecCommand(["codex", "-V"]))
    }

    /// Codex 桌面端 Skysight 的「电脑历史」记忆摘要：SkyComputerUseService 周期性以
    /// `codex exec --ephemeral --thread-source computer_history` 拉起，不是用户任务，
    /// 不能点亮 Codex 的呼吸灯（之前会让 Codex 一直显示运行中）。
    func testCodexInternalBackgroundExecIsNotUserActivity() {
        let skysight = ["/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
                        "exec", "--json", "--skip-git-repo-check", "--ephemeral",
                        "--thread-source", "computer_history", "--ignore-user-config", "--ignore-rules", "-"]
        XCTAssertFalse(ActivityDetector.isActiveCodexExecCommand(skysight))
        XCTAssertFalse(ActivityDetector.isActiveCodexExecCommand(
            ["codex", "exec", "--thread-source=computer_history", "summarize"]))
        XCTAssertFalse(ActivityDetector.isActiveCodexExecCommand(
            ["codex", "exec", "--thread-source", "memory_consolidation", "summarize"]))
        // 用户/其它 agent 正常发起的 codex exec 仍然算运行中
        XCTAssertTrue(ActivityDetector.isActiveCodexExecCommand(["codex", "exec", "fix the bug"]))
        XCTAssertTrue(ActivityDetector.isActiveCodexExecCommand(
            ["codex", "exec", "--ephemeral", "--thread-source", "cli", "fix the bug"]))
        // prompt 里出现的 `--thread-source` 字样只是普通文本，不能误伤
        XCTAssertTrue(ActivityDetector.isActiveCodexExecCommand(
            ["codex", "exec", "explain --thread-source computer_history"]))
    }

    // MARK: - Claude Code

    func testActiveClaudePrintInvocation() {
        // 实测（14:59:28–14:59:35）：--no-session-persistence 不写任何会话日志
        let observed = ["/Users/kzhw/.local/bin/claude", "-p", "--no-session-persistence",
                        "--output-format", "text", "Reply with the single word OK and nothing else."]
        XCTAssertTrue(ActivityDetector.isActiveClaudePrintCommand(observed))
        XCTAssertTrue(ActivityDetector.isActiveClaudePrintCommand(["claude", "--print", "hello"]))
        XCTAssertTrue(ActivityDetector.isActiveClaudePrintCommand(
            ["claude", "--print", "--output-format", "stream-json", "--verbose", "hello"]))
    }

    func testInactiveClaudeCommands() {
        // Obsidian/Claudian 常驻的 stream-json SDK 进程（不带 --print，不能因为进程常驻就常亮）
        let sdk = ["/Users/kzhw/.local/bin/claude", "--output-format", "stream-json", "--verbose",
                   "--input-format", "stream-json", "--thinking", "adaptive", "--effort", "xhigh",
                   "--model", "sonnet", "--permission-prompt-tool", "stdio",
                   "--disallowedTools", "Task(statusline-setup)", "--setting-sources=user,project,local",
                   "--permission-mode", "bypassPermissions", "--allow-dangerously-skip-permissions",
                   "--include-partial-messages"]
        XCTAssertFalse(ActivityDetector.isActiveClaudePrintCommand(sdk))
        // 交互 TUI / resume / help / version
        XCTAssertFalse(ActivityDetector.isActiveClaudePrintCommand(["claude"]))
        XCTAssertFalse(ActivityDetector.isActiveClaudePrintCommand(["claude", "--resume", "abc"]))
        XCTAssertFalse(ActivityDetector.isActiveClaudePrintCommand(["claude", "--help"]))
        XCTAssertFalse(ActivityDetector.isActiveClaudePrintCommand(["claude", "--version"]))
    }

    // MARK: - OpenCode

    func testActiveOpenCodeRunInvocation() {
        // 实测（14:59:42–14:59:47）：数据库时间戳在结束时才更新
        XCTAssertTrue(ActivityDetector.isActiveOpenCodeRunCommand(
            ["/Users/kzhw/.opencode/bin/opencode", "run", "Reply with the single word OK and nothing else."]))
        XCTAssertTrue(ActivityDetector.isActiveOpenCodeRunCommand(
            ["opencode", "run", "--model", "opencode-go/deepseek-v4.1-flash", "--format", "json", "hello"]))
        XCTAssertTrue(ActivityDetector.isActiveOpenCodeRunCommand(
            ["opencode", "--server", "http://127.0.0.1:4096", "run", "--agent", "build", "hello"]))
        // 顶层 -p/--prompt 直接跑一次任务
        XCTAssertTrue(ActivityDetector.isActiveOpenCodeRunCommand(["opencode", "-p", "hello"]))
        XCTAssertTrue(ActivityDetector.isActiveOpenCodeRunCommand(["opencode", "--prompt", "hello"]))
        XCTAssertTrue(ActivityDetector.isActiveOpenCodeRunCommand(["opencode", "--prompt=hello"]))
    }

    func testInactiveOpenCodeCommands() {
        // 常驻后台服务（实测 1 天以上的 `opencode serve --service`）
        XCTAssertFalse(ActivityDetector.isActiveOpenCodeRunCommand(
            ["/Users/kzhw/.opencode/bin/opencode", "serve", "--service"]))
        XCTAssertFalse(ActivityDetector.isActiveOpenCodeRunCommand(["opencode", "serve"]))
        XCTAssertFalse(ActivityDetector.isActiveOpenCodeRunCommand(["opencode", "web"]))
        XCTAssertFalse(ActivityDetector.isActiveOpenCodeRunCommand(["opencode", "acp"]))
        XCTAssertFalse(ActivityDetector.isActiveOpenCodeRunCommand(["opencode", "mcp"]))
        // 额度查询等一次性 CLI 命令（README 中的 api --standalone experimental.usage.limits）不算任务
        XCTAssertFalse(ActivityDetector.isActiveOpenCodeRunCommand(
            ["opencode", "api", "--standalone", "experimental.usage.limits"]))
        // 交互 TUI / 目录名恰好是 run / help / version
        XCTAssertFalse(ActivityDetector.isActiveOpenCodeRunCommand(["opencode"]))
        XCTAssertFalse(ActivityDetector.isActiveOpenCodeRunCommand(["opencode", "/path/run"]))
        XCTAssertFalse(ActivityDetector.isActiveOpenCodeRunCommand(["opencode", "run", "--help"]))
        XCTAssertFalse(ActivityDetector.isActiveOpenCodeRunCommand(["opencode", "--help"]))
        XCTAssertFalse(ActivityDetector.isActiveOpenCodeRunCommand(["opencode", "--version"]))
    }

    // MARK: - Antigravity

    func testActiveAgyPrintInvocations() {
        XCTAssertTrue(ActivityDetector.isActiveAgyCommand(["agy", "-p", "hello"]))
        XCTAssertTrue(ActivityDetector.isActiveAgyCommand(["/Users/kzhw/.local/bin/agy", "--print", "hello"]))
        XCTAssertTrue(ActivityDetector.isActiveAgyCommand(["agy", "--prompt", "hello"]))
        XCTAssertTrue(ActivityDetector.isActiveAgyCommand(["agy", "--prompt=hello"]))
        XCTAssertTrue(ActivityDetector.isActiveAgyCommand(["agy", "-p", "usage"]))
        XCTAssertTrue(ActivityDetector.isActiveAgyCommand(["agy", "--server", "-p", "hello"]))
    }

    func testInactiveAgyCommands() {
        // 空闲交互 TUI、ACP、额度查询、Web UI 服务、prompt-interactive、help/version
        XCTAssertFalse(ActivityDetector.isActiveAgyCommand(["agy"]))
        XCTAssertFalse(ActivityDetector.isActiveAgyCommand(["agy", "--continue"]))
        XCTAssertFalse(ActivityDetector.isActiveAgyCommand(["/bin/agy", "acp", "--gemini-dir", "demo"]))
        XCTAssertFalse(ActivityDetector.isActiveAgyCommand(["agy", "usage", "--json"]))
        XCTAssertFalse(ActivityDetector.isActiveAgyCommand(["agy", "--hub"]))
        XCTAssertFalse(ActivityDetector.isActiveAgyCommand(["agy", "--hub", "--hub-port", "4400"]))
        XCTAssertFalse(ActivityDetector.isActiveAgyCommand(["agy", "--prompt-interactive", "hello"]))
        XCTAssertFalse(ActivityDetector.isActiveAgyCommand(["agy", "-i", "hello"]))
        XCTAssertFalse(ActivityDetector.isActiveAgyCommand(["agy", "-p", "--help"]))
        XCTAssertFalse(ActivityDetector.isActiveAgyCommand(["agy", "--version"]))
    }

    // MARK: - State defaults

    func testCLIProcessStateDefaults() {
        let state = ActivityDetector.CLIProcessState()
        XCTAssertFalse(state.antigravity)
        XCTAssertFalse(state.codebuddy)
        XCTAssertFalse(state.ohMyPi)
        XCTAssertFalse(state.codexExec)
        XCTAssertFalse(state.claudePrint)
        XCTAssertFalse(state.openCodeRun)
    }
}
