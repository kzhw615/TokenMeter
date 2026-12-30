import XCTest
@testable import TokenMeterCore

/// Oh My Pi `--print` 进程兜底：非交互模式整轮结束前不写会话日志，需靠进程判定「运行中」。
final class OmpActivityTests: XCTestCase {
    func testActiveOmpPrintInvocation() {
        // 实测进程参数（Codex 调 omp 做 geo-audit QA）
        let real = ["/Users/kzhw/.local/bin/omp", "--cwd", "/private/tmp/geo-audit-1230-y8ce2lmg/helper-qa",
                    "--model", "opencode-go/deepseek-v4.1-flash", "--print", "--mode", "text",
                    "--untrusted-project", "--no-tools", "--offline", "--no-extensions",
                    "--no-skills", "--no-rules", "--no-context"]
        XCTAssertTrue(ActivityDetector.isActiveOmpCommand(real))
        XCTAssertTrue(ActivityDetector.isActiveOmpCommand(["omp", "-p", "hello"]))
    }

    func testInactiveOmpCommands() {
        // 常驻 worker daemon
        XCTAssertFalse(ActivityDetector.isActiveOmpCommand(["omp", "__omp_worker_daemon"]))
        XCTAssertFalse(ActivityDetector.isActiveOmpCommand(["omp", "__omp_worker"]))
        // 空闲的交互 TUI 只有一个 omp 进程，不能算在跑
        XCTAssertFalse(ActivityDetector.isActiveOmpCommand(["omp"]))
        XCTAssertFalse(ActivityDetector.isActiveOmpCommand(["/Users/kzhw/.local/bin/omp", "--continue"]))
        // 瞬时命令
        XCTAssertFalse(ActivityDetector.isActiveOmpCommand(["omp", "--help"]))
        XCTAssertFalse(ActivityDetector.isActiveOmpCommand(["omp", "-h"]))
        XCTAssertFalse(ActivityDetector.isActiveOmpCommand(["omp", "--version"]))
        XCTAssertFalse(ActivityDetector.isActiveOmpCommand(["omp", "-v"]))
    }

    func testCLIProcessStateDefaults() {
        let st = ActivityDetector.CLIProcessState()
        XCTAssertFalse(st.antigravity)
        XCTAssertFalse(st.codebuddy)
        XCTAssertFalse(st.ohMyPi)
    }
}
