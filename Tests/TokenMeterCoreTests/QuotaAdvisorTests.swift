#if os(macOS)
import XCTest
@testable import TokenMeterCore

final class QuotaAdvisorTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func window(_ kind: QuotaWindowKind, remaining: Double?, minutes: Int? = nil,
                        id: String? = nil,
                        resetIn seconds: TimeInterval?) -> QuotaWindow {
        QuotaWindow(id: id ?? kind.rawValue, kind: kind, windowMinutes: minutes,
                    remainingPercent: remaining, resetAt: seconds.map { now.addingTimeInterval($0) })
    }

    private func provider(_ id: String, _ name: String, groups: [QuotaGroup],
                          status: QuotaStatus = .ok) -> ProviderQuota {
        ProviderQuota(providerID: id, displayName: name, status: status, groups: groups, updatedAt: now)
    }

    func testWeeklyUnderusedAndUnusedRiskNearExpiry() throws {
        let w = window(.weekly, remaining: 100, resetIn: 33 * 3600)
        let a = try XCTUnwrap(QuotaAdvisor.advice(providerID: "antigravity", providerName: "Antigravity",
                                                  groupID: "gemini", groupTitle: "Gemini",
                                                  window: w, now: now))
        XCTAssertEqual(a.id, "antigravity.gemini.weekly")
        XCTAssertEqual(a.durationMinutes, 10_080)
        XCTAssertEqual(a.timeRemainingFraction, 33.0 / 168.0, accuracy: 0.0001)
        XCTAssertEqual(a.elapsedFraction, 1 - 33.0 / 168.0, accuracy: 0.0001)
        XCTAssertEqual(a.pace, .underused)
        XCTAssertEqual(try XCTUnwrap(a.projectedRemainingPercent), 100, accuracy: 0.001)
        XCTAssertTrue(a.expiresSoon)
        XCTAssertTrue(a.unusedRisk)
        XCTAssertEqual(a.alertKey, "quotaAdvisorAlert-antigravity-gemini-weekly-\(Int(w.resetAt!.timeIntervalSince1970))")
    }

    func testEarlyWindowDoesNotExtrapolate() throws {
        let fresh = window(.weekly, remaining: 100, resetIn: 168 * 3600)
        let a = try XCTUnwrap(QuotaAdvisor.advice(providerID: "codex", providerName: "Codex",
                                                  groupID: "codex", groupTitle: "Codex",
                                                  window: fresh, now: now))
        XCTAssertEqual(a.pace, .unknown)
        XCTAssertNil(a.projectedRemainingPercent)
        XCTAssertFalse(a.expiresSoon)
        XCTAssertFalse(a.unusedRisk)

        // 一周已过约 1 天、只用了 5% → 预计到重置还剩约 65%
        let slow = window(.weekly, remaining: 95, resetIn: 144 * 3600)
        let b = try XCTUnwrap(QuotaAdvisor.advice(providerID: "codex", providerName: "Codex",
                                                  groupID: "codex", groupTitle: "Codex",
                                                  window: slow, now: now))
        XCTAssertEqual(try XCTUnwrap(b.projectedRemainingPercent), 65, accuracy: 0.01)
        XCTAssertEqual(b.pace, .underused)
        XCTAssertFalse(b.expiresSoon)
        XCTAssertFalse(b.unusedRisk)
    }

    func testTightAndBalancedPace() throws {
        let fast = window(.fiveHour, remaining: 10, resetIn: 4 * 3600)
        let a = try XCTUnwrap(QuotaAdvisor.advice(providerID: "codex", providerName: "Codex",
                                                  groupID: "codex", groupTitle: "Codex",
                                                  window: fast, now: now))
        XCTAssertEqual(a.pace, .tight)
        XCTAssertEqual(try XCTUnwrap(a.projectedRemainingPercent), 0, accuracy: 0.001)
        XCTAssertFalse(a.expiresSoon)
        XCTAssertFalse(a.unusedRisk)

        let steady = window(.weekly, remaining: 50, resetIn: 72 * 3600)
        let b = try XCTUnwrap(QuotaAdvisor.advice(providerID: "codex", providerName: "Codex",
                                                  groupID: "codex", groupTitle: "Codex",
                                                  window: steady, now: now))
        XCTAssertEqual(try XCTUnwrap(b.projectedRemainingPercent), 100 * (1 - 0.5 / (96.0 / 168.0)),
                       accuracy: 0.01)
        XCTAssertEqual(b.pace, .balanced)

        let slow = window(.fiveHour, remaining: 95, resetIn: 4 * 3600)
        let c = try XCTUnwrap(QuotaAdvisor.advice(providerID: "codex", providerName: "Codex",
                                                  groupID: "codex", groupTitle: "Codex",
                                                  window: slow, now: now))
        XCTAssertEqual(c.pace, .underused)
        XCTAssertEqual(try XCTUnwrap(c.projectedRemainingPercent), 75, accuracy: 0.01)
    }

    func testExpiryRiskThresholds() throws {
        func advise(_ remaining: Double, resetIn: TimeInterval) -> QuotaAdvice {
            QuotaAdvisor.advice(providerID: "codex", providerName: "Codex", groupID: "codex",
                                groupTitle: "Codex", window: window(.weekly, remaining: remaining, resetIn: resetIn),
                                now: now)!
        }
        // 最后 34 小时（占 7 天的 20.2%）还不算即将重置
        XCTAssertFalse(advise(100, resetIn: 34 * 3600).expiresSoon)
        XCTAssertFalse(advise(100, resetIn: 34 * 3600).unusedRisk)
        // 最后 33.6 小时正好是 20%
        XCTAssertTrue(advise(100, resetIn: 33.6 * 3600).expiresSoon)
        XCTAssertTrue(advise(100, resetIn: 33.6 * 3600).unusedRisk)
        // 剩余 30% < 40%：不提醒
        let low = advise(30, resetIn: 20 * 3600)
        XCTAssertTrue(low.expiresSoon)
        XCTAssertFalse(low.unusedRisk)
        // 剩余 45%：预计仍剩约 37.6%，提醒
        let medium = advise(45, resetIn: 20 * 3600)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(medium.projectedRemainingPercent), 30)
        XCTAssertTrue(medium.unusedRisk)
        // 已用完不显示节奏建议，也不触发未用完提醒
        let empty = advise(0, resetIn: 100)
        XCTAssertEqual(empty.pace, .unknown)
        XCTAssertFalse(empty.unusedRisk)
    }

    func testDurationFallbacksAndMissingData() throws {
        XCTAssertEqual(QuotaAdvisor.durationMinutes(for: window(.fiveHour, remaining: 1, resetIn: 1)), 300)
        XCTAssertEqual(QuotaAdvisor.durationMinutes(for: window(.weekly, remaining: 1, resetIn: 1)), 10_080)
        XCTAssertEqual(QuotaAdvisor.durationMinutes(for: window(.daily, remaining: 1, resetIn: 1)), 1_440)
        XCTAssertEqual(QuotaAdvisor.durationMinutes(for: window(.hourly, remaining: 1, resetIn: 1)), 60)
        XCTAssertEqual(QuotaAdvisor.durationMinutes(for: window(.monthly, remaining: 1, resetIn: 1)), 43_200)
        XCTAssertNil(QuotaAdvisor.durationMinutes(for: window(.other, remaining: 1, resetIn: nil)))
        XCTAssertEqual(QuotaAdvisor.durationMinutes(for: window(.other, remaining: 1, minutes: 42, resetIn: 1)), 42)

        // OpenCode 月度窗口没有 windowMinutes，仍可按 30 天估算
        let monthly = try XCTUnwrap(QuotaAdvisor.advice(
            providerID: "opencode-go", providerName: "OpenCode Go", groupID: "opencode-go",
            groupTitle: "OpenCode Go",
            window: window(.monthly, remaining: 61, resetIn: 9 * 86400), now: now))
        XCTAssertEqual(monthly.durationMinutes, 43_200)
        XCTAssertEqual(monthly.pace, .underused)
        XCTAssertFalse(monthly.unusedRisk)

        for bad in [window(.weekly, remaining: nil, resetIn: 3600),
                    window(.weekly, remaining: 90, resetIn: nil),
                    window(.weekly, remaining: 90, resetIn: -1),
                    window(.other, remaining: 90, resetIn: 3600)] {
            XCTAssertNil(QuotaAdvisor.advice(providerID: "x", providerName: "X", groupID: "g",
                                             groupTitle: "G", window: bad, now: now))
        }
        let failed = provider("codex", "Codex", groups: [QuotaGroup(id: "codex", title: "Codex",
                                                                   windows: [window(.weekly, remaining: 90, resetIn: 3600)])],
                              status: .failed)
        XCTAssertTrue(QuotaAdvisor.advice(for: failed, now: now).isEmpty)
    }

    func testProviderGroupOrderingRiskSortingAndAlertKeys() throws {
        let gemini = QuotaGroup(id: "gemini", title: "Gemini", windows: [
            window(.weekly, remaining: 100, id: "gemini-weekly", resetIn: 33 * 3600),
            window(.fiveHour, remaining: 100, id: "gemini-5h", resetIn: 20 * 60),
        ])
        let third = QuotaGroup(id: "thirdParty", title: "Claude and GPT", windows: [
            window(.weekly, remaining: 45, id: "3p-weekly", resetIn: 20 * 3600),
            window(.weekly, remaining: 100, id: "3p-weekly-2", resetIn: 40 * 3600),
        ])
        let ag = provider("antigravity", "Antigravity", groups: [gemini, third])
        let list = QuotaAdvisor.advice(for: [ag], now: now)
        XCTAssertEqual(list.map(\.id), [
            "antigravity.gemini.gemini-weekly", "antigravity.gemini.gemini-5h",
            "antigravity.thirdParty.3p-weekly", "antigravity.thirdParty.3p-weekly-2",
        ])

        let risks = QuotaAdvisor.unusedRisks(for: [ag], now: now)
        XCTAssertEqual(risks.map(\.window.id), ["gemini-5h", "3p-weekly", "gemini-weekly"])
        // 最早重置的窗口排最前
        XCTAssertEqual(risks.count, 3)
        XCTAssertEqual(risks.first?.window.resetAt, now.addingTimeInterval(20 * 60))
        XCTAssertTrue(risks.allSatisfy(\.unusedRisk))

        let key1 = risks[0].alertKey
        XCTAssertTrue(key1.hasPrefix("quotaAdvisorAlert-antigravity-gemini-"))
        // 同一个重置时间 key 稳定；换一个重置周期后 key 改变
        let nextCycle = try XCTUnwrap(QuotaAdvisor.advice(
            providerID: "antigravity", providerName: "Antigravity", groupID: "gemini",
            groupTitle: "Gemini",
            window: window(.fiveHour, remaining: 100, id: "gemini-5h", resetIn: 20 * 60 + 10), now: now))
        XCTAssertNotEqual(key1, nextCycle.alertKey)
    }
}
#endif
