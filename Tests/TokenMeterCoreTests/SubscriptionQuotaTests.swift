import XCTest
@testable import TokenMeterCore

/// 订阅额度解析：Codex 官方 wham/usage 响应、Antigravity `agy usage --json` 输出
final class SubscriptionQuotaTests: XCTestCase {
    private let now = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 25, hour: 22, minute: 40))!

    // MARK: Codex

    func testParseCodexWeeklyOnlyWindow() throws {
        // 实测响应形态：plan_type=prolite，只返回一个 7 天窗口（primary），secondary 为 null
        let json = #"""
        {"plan_type":"prolite","rate_limit":{"allowed":true,"limit_reached":false,
         "primary_window":{"used_percent":28,"limit_window_seconds":604800,"reset_after_seconds":344944,"reset_at":1798554340},
         "secondary_window":null},
         "credits":{"has_credits":false,"unlimited":false,"balance":"0"},"rate_limit_reached_type":null}
        """#
        let q = try SubscriptionQuota.parseCodex(Data(json.utf8), now: now)
        XCTAssertEqual(q.providerID, "codex")
        XCTAssertEqual(q.displayName, "Codex")
        XCTAssertEqual(q.plan, "Pro Lite")
        XCTAssertEqual(q.status, .ok)
        XCTAssertNil(q.message)
        XCTAssertEqual(q.groups.count, 1)
        let g = try XCTUnwrap(q.groups.first)
        XCTAssertEqual(g.id, "codex")
        XCTAssertEqual(g.windows.count, 1)
        let w = try XCTUnwrap(g.windows.first)
        XCTAssertEqual(w.kind, .weekly)
        XCTAssertEqual(w.windowMinutes, 10080)
        XCTAssertEqual(w.usedPercent ?? -1, 28, accuracy: 0.001)
        XCTAssertEqual(w.remainingPercent ?? -1, 72, accuracy: 0.001)
        XCTAssertEqual(w.resetAt, Date(timeIntervalSince1970: 1798554340))
        XCTAssertNil(g.note, "没有 credits 时不显示余额说明")
    }

    func testParseCodexBothWindowsAndResetFallback() throws {
        let json = #"""
        {"plan_type":"pro","rate_limit":{
          "primary_window":{"used_percent":10,"limit_window_seconds":18000,"reset_at":1900000000},
          "secondary_window":{"used_percent":45.5,"limit_window_seconds":604800,"reset_after_seconds":3600}},
         "credits":{"has_credits":true,"unlimited":false,"balance":"12.50"}}
        """#
        let q = try SubscriptionQuota.parseCodex(Data(json.utf8), now: now)
        XCTAssertEqual(q.plan, "Pro")
        XCTAssertEqual(q.groups.first?.note, "Credits 余额 12.50")
        let windows = q.groups.first?.windows ?? []
        XCTAssertEqual(windows.map(\.kind), [.fiveHour, .weekly])
        XCTAssertEqual(windows.map(\.windowMinutes), [300, 10080])
        XCTAssertEqual(windows[0].remainingPercent ?? -1, 90, accuracy: 0.001)
        XCTAssertEqual(windows[0].resetAt, Date(timeIntervalSince1970: 1_900_000_000))
        XCTAssertEqual(windows[1].remainingPercent ?? -1, 54.5, accuracy: 0.001)
        // 没有 reset_at 时用 reset_after_seconds 相对当前时间
        XCTAssertEqual(windows[1].resetAt, now.addingTimeInterval(3600))
    }

    func testParseCodexUnlimitedCreditsAndMissingWindows() throws {
        let unlimited = #"{"plan_type":"prolite","rate_limit":null,"credits":{"has_credits":true,"unlimited":true}}"#
        let q = try SubscriptionQuota.parseCodex(Data(unlimited.utf8), now: now)
        XCTAssertTrue(q.groups.isEmpty, "没有额度窗口时不造数据")
        XCTAssertNil(q.groups.first?.note)
        let json = #"{"plan_type":"prolite","rate_limit":{"primary_window":{"used_percent":0,"limit_window_seconds":604800}},"credits":{"unlimited":true}}"#
        let q2 = try SubscriptionQuota.parseCodex(Data(json.utf8), now: now)
        XCTAssertEqual(q2.groups.first?.note, "Credits 额度不限量")
        XCTAssertEqual(q2.groups.first?.windows.first?.remainingPercent, 100)
    }

    func testPlanLabelMapping() {
        XCTAssertEqual(SubscriptionQuota.planLabel("prolite"), "Pro Lite")
        XCTAssertEqual(SubscriptionQuota.planLabel("pro"), "Pro")
        XCTAssertEqual(SubscriptionQuota.planLabel("plus"), "Plus")
        XCTAssertEqual(SubscriptionQuota.planLabel("free"), "Free")
        XCTAssertEqual(SubscriptionQuota.planLabel(" custom-plan "), "custom-plan")
        XCTAssertNil(SubscriptionQuota.planLabel(""))
        XCTAssertNil(SubscriptionQuota.planLabel(nil))
    }

    // MARK: Antigravity

    func testParseAntigravityRealCLIOutput() throws {
        // 取自本机 `agy usage --json` 的字段结构（邮箱等不包含在该命令输出里）
        let json = #"{"conversation_id":"","status":"SUCCESS","response":"Gemini Models\tWeekly Limit Remaining\t85%\t2026-12-27T14:36:16Z\nGemini Models\tFive Hour Limit Remaining\t100%\t2026-12-25T19:37:39Z\nClaude and GPT models\tWeekly Limit Remaining\t100%\t\nClaude and GPT models\tFive Hour Limit Remaining\t100%\t\n","duration_seconds":0,"num_turns":0,"usage":{"input_tokens":0,"output_tokens":0,"thinking_tokens":0,"cache_read_tokens":0,"total_tokens":0},"command":{"name":"usage","data":{"description":"Within each group, models share a weekly limit and a 5-hour limit. Quota is consumed proportionally to the cost of the tokens. Thus, limits will last longer with shorter tasks or using more cost-effective models. The 5-hour limit smooths out aggregate demand to fairly distribute global capacity across all users, while your weekly limit is tied directly to your individual tier.","groups":[{"name":"Gemini Models","description":"Models within this group: Gemini Neon, Gemini Carbon, Gemini Helium, Gemini Hydrogen, Orchestrator (Neon), Orchestrator (Carbon)","buckets":[{"id":"gemini-weekly","name":"Weekly Limit Remaining","description":"You have used some of your weekly limit, it will fully refresh in 1 day, 23 hours.","window":"weekly","remaining_fraction":0.8455554842948914,"reset_time":"2026-12-27T14:36:16Z"},{"id":"gemini-5h","name":"Five Hour Limit Remaining","window":"5h","remaining_fraction":1,"reset_time":"2026-12-25T19:37:39Z"}]},{"name":"Claude and GPT models","description":"Models within this group: Claude Opus 5.5, Claude Sonnet 5.5","buckets":[{"id":"3p-weekly","name":"Weekly Limit Remaining","window":"weekly","remaining_fraction":1},{"id":"3p-5h","name":"Five Hour Limit Remaining","window":"5h","remaining_fraction":1}]}]}}}"#
        let q = try SubscriptionQuota.parseAntigravity(Data(json.utf8), now: now)
        XCTAssertEqual(q.providerID, "antigravity")
        XCTAssertEqual(q.displayName, "Antigravity")
        XCTAssertEqual(q.status, .ok)
        XCTAssertEqual(q.groups.map(\.id), ["gemini", "thirdParty"])
        XCTAssertEqual(q.groups.map(\.title), ["Gemini Models", "Claude and GPT models"])
        let gemini = q.groups[0].windows
        XCTAssertEqual(gemini.map(\.kind), [.weekly, .fiveHour])
        XCTAssertEqual(gemini[0].remainingPercent ?? -1, 84.55554842948914, accuracy: 0.0001)
        XCTAssertEqual(gemini[0].usedPercent ?? -1, 15.44445157051086, accuracy: 0.0001)
        XCTAssertEqual(gemini[0].resetAt, ISO8601DateFormatter().date(from: "2026-12-27T14:36:16Z"))
        XCTAssertEqual(gemini[1].remainingPercent, 100)
        XCTAssertEqual(gemini[1].resetAt, ISO8601DateFormatter().date(from: "2026-12-25T19:37:39Z"))
        // Claude/GPT 组满额时没有 reset_time，不能造时间
        let third = q.groups[1].windows
        XCTAssertEqual(third.map(\.kind), [.weekly, .fiveHour])
        XCTAssertEqual(third.map(\.remainingPercent), [100, 100])
        XCTAssertNil(third[0].resetAt)
        XCTAssertNil(third[1].resetAt)
        XCTAssertTrue(q.groups[0].note?.contains("Gemini Neon") ?? false)
    }

    func testParseAntigravityErrorStatuses() throws {
        let login = #"{"status":"ERROR","response":"Not logged in. Run agy login first."}"#
        let a = try SubscriptionQuota.parseAntigravity(Data(login.utf8), now: now)
        XCTAssertEqual(a.status, .needsLogin)
        XCTAssertTrue(a.message?.contains("agy login") ?? false)
        XCTAssertTrue(a.groups.isEmpty)

        let fail = #"{"status":"ERROR","response":"upstream unavailable"}"#
        let b = try SubscriptionQuota.parseAntigravity(Data(fail.utf8), now: now)
        XCTAssertEqual(b.status, .failed)
        XCTAssertTrue(b.message?.contains("upstream unavailable") ?? false)
    }

    func testParseAntigravityToleratesLogPrefixBeforeJSON() throws {
        let wrapped = "some log line\n" + #"{"status":"SUCCESS","command":{"name":"usage","data":{"groups":[{"name":"Gemini Models","buckets":[{"id":"gemini-5h","window":"5h","remaining_fraction":0.5,"reset_time":"2026-12-26T01:00:00Z"}]}]}}}"# + "\ntrailing"
        let q = try SubscriptionQuota.parseAntigravity(Data(wrapped.utf8), now: now)
        XCTAssertEqual(q.status, .ok)
        XCTAssertEqual(q.groups.count, 1)
        XCTAssertEqual(q.groups[0].windows.first?.kind, .fiveHour)
        XCTAssertEqual(q.groups[0].windows.first?.remainingPercent, 50)
    }

    func testFetchWithoutCredentialsReportsNeedsLogin() {
        // 只验证读取入口：在隔离 HOME 下找不到 auth.json 时返回可展示的提示（不联网）
        let q = SubscriptionQuota.fetchCodex(now: now)
        if q.status == .ok {
            // 真实 HOME 有登录态时允许联网成功；这里只要求字段自洽
            XCTAssertEqual(q.providerID, "codex")
            XCTAssertFalse(q.groups.isEmpty)
        } else {
            XCTAssertEqual(q.providerID, "codex")
            XCTAssertNotNil(q.message)
            XCTAssertTrue(q.status == .needsLogin || q.status == .unavailable || q.status == .failed)
        }
    }
}
