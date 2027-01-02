#if os(macOS)
import XCTest
import TokenMeterCore
@testable import TokenMeterApp

final class DockQuotaTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func window(_ kind: QuotaWindowKind, _ percent: Double?, after seconds: Double? = nil) -> QuotaWindow {
        QuotaWindow(id: kind.rawValue, kind: kind, remainingPercent: percent,
                    resetAt: seconds.map { now.addingTimeInterval($0) })
    }

    private func codex(_ windows: [QuotaWindow]) -> ProviderQuota {
        ProviderQuota(providerID: "codex", displayName: "Codex", plan: "Pro Lite",
                      groups: [QuotaGroup(id: "codex", title: "Codex", windows: windows)], updatedAt: now)
    }

    func testOnlyMatchingToolsWithUsableDataGetARing() throws {
        var p = codex([window(.weekly, 72, after: 3600)])
        let value = try XCTUnwrap(DockQuota(source: "Codex", providers: [p]))
        XCTAssertEqual(value.limits[0].percent, 72)
        XCTAssertNil(value.items[0].heading)
        XCTAssertEqual(value.plan, "Pro Lite")
        XCTAssertNil(DockQuota(source: "Antigravity", providers: [p]))
        XCTAssertNil(DockQuota(source: "Claude Code", providers: [p]))
        XCTAssertNil(DockQuota(source: "Codex", providers: []))
        XCTAssertNil(DockQuota(source: "Codex", providers: [codex([])]))
        for status: QuotaStatus in [.failed, .needsLogin, .unavailable] {
            p.status = status
            XCTAssertNil(DockQuota(source: "Codex", providers: [p]))
        }
    }

    func testWeeklyCanBeTighterThanShortWindowRegardlessOfOrder() throws {
        let weekly = window(.weekly, 29.6, after: 200_000)
        let fiveHour = window(.fiveHour, 80, after: 600)
        for windows in [[weekly, fiveHour], [fiveHour, weekly]] {
            let q = try XCTUnwrap(DockQuota(source: "Codex", providers: [codex(windows)]))
            XCTAssertEqual(q.limits[0].percent, 29.6)
            XCTAssertEqual(q.limits[0].window.resetAt, weekly.resetAt)
            XCTAssertEqual(q.items.map(\.window), windows)
            XCTAssertEqual(q.items[q.limits[0].index].window, weekly)
        }
    }

    func testAntigravityKeepsGroupsAndPairsEachTimeWithItsOwnWindow() throws {
        let groups = [
            QuotaGroup(id: "gemini", title: "Gemini", windows: [
                window(.weekly, 81, after: 90_000), window(.fiveHour, 51, after: 200)]),
            QuotaGroup(id: "thirdParty", title: "Third party", windows: [
                window(.weekly, 100), window(.fiveHour, 8, after: 999)])
        ]
        for order in [groups, Array(groups.reversed())] {
            let p = ProviderQuota(providerID: "antigravity", displayName: "Antigravity", groups: order)
            let q = try XCTUnwrap(DockQuota(source: "Antigravity", providers: [codex([window(.weekly, 1)]), p]))
            XCTAssertEqual(q.limits.map(\.percent), [51, 8])
            XCTAssertEqual(q.limits.map(\.window.resetAt), [now.addingTimeInterval(200), now.addingTimeInterval(999)])
            XCTAssertEqual(q.compactText, "51%/8%")
            XCTAssertEqual(q.items.compactMap(\.heading), [L10n.t("左环") + " · " + QuotaText.groupTitle(groups[0]),
                                                          L10n.t("右环") + " · " + QuotaText.groupTitle(groups[1])])
            XCTAssertEqual(q.items.map(\.window), groups.flatMap(\.windows))
            let label = q.accessibilityText(now: now)
            for group in groups { XCTAssertTrue(label.contains(QuotaText.groupTitle(group))) }
            for w in groups.flatMap(\.windows) {
                XCTAssertTrue(label.contains(QuotaText.resetLine(w.resetAt, remaining: w.remainingPercent, now: now, countdown: .absoluteOnly)))
            }
            XCTAssertTrue(label.contains(L10n.t("圆环") + " · " + QuotaText.windowTitle(groups[1].windows[1])))
        }
    }

    func testOpenCodeGoUsesMonthlyWhenTightestAndOnlyOnOpenCode() throws {
        let windows = [window(.fiveHour, 95, after: 60), window(.weekly, 80, after: 3600),
                       window(.monthly, 65, after: 1_400_000)]
        let go = ProviderQuota(providerID: "opencode-go", displayName: "OpenCode Go",
                               groups: [QuotaGroup(id: "go", title: "Go", windows: windows)], updatedAt: now)
        let q = try XCTUnwrap(DockQuota(source: "OpenCode", providers: [codex([window(.weekly, 2)]), go]))
        XCTAssertEqual(q.name, "OpenCode Go")
        XCTAssertEqual(q.limits[0].percent, 65)
        XCTAssertEqual(q.items.map(\.window), windows)
        XCTAssertEqual(q.limits[0].window.resetAt, windows.last?.resetAt)
        XCTAssertTrue(q.accessibilityText(now: now).contains(L10n.isEnglish ? "Monthly" : "每月额度"))
        XCTAssertEqual(q.staleAt, now.addingTimeInterval(360))
        XCTAssertNil(DockQuota(source: "OpenCode", providers: [codex(windows)]))
        XCTAssertNil(DockQuota(source: "Codex", providers: [go]))
        XCTAssertFalse(QuotaStore.resetDue(go, since: now, now: now.addingTimeInterval(59)))
        XCTAssertTrue(QuotaStore.resetDue(go, since: now, now: now.addingTimeInterval(60)))
        XCTAssertFalse(QuotaStore.resetDue(go, since: now.addingTimeInterval(60), now: now.addingTimeInterval(61)))
    }

    func testOpenCodeSignOutOrNoSubscriptionClearsPreviousRing() {
        for status: QuotaStatus in [.ok, .failed, .needsLogin, .unavailable] {
            let go = ProviderQuota(providerID: "opencode-go", displayName: "OpenCode Go", status: status)
            XCTAssertEqual(QuotaStore.invalidatesCache(go), status == .needsLogin || status == .unavailable)
        }
    }

    func testClaudeAndCopilotUseOnlyTheirOwnLimitsAndInvalidateOldValues() throws {
        for (source, id) in [("Claude Code", SubscriptionQuota.claudeProviderID),
                             ("Copilot CLI", SubscriptionQuota.copilotProviderID)] {
            let windows = [window(.fiveHour, 43, after: 120), window(.weekly, 0, after: 3600)]
            var value = ProviderQuota(providerID: id, displayName: source,
                                      groups: [QuotaGroup(id: id, title: source, windows: windows)], updatedAt: now)
            let q = try XCTUnwrap(DockQuota(source: source, providers: [codex(windows), value]))
            XCTAssertEqual(q.name, source)
            XCTAssertEqual(q.limits[0].percent, 0)
            XCTAssertEqual(q.limits[0].window.resetAt, windows[1].resetAt)
            XCTAssertFalse(q.isHistorical(at: now))
            XCTAssertTrue(q.isHistorical(at: now.addingTimeInterval(361)))
            XCTAssertNil(DockQuota(source: "Antigravity", providers: [value]))
            for status in [QuotaStatus.needsLogin, .unavailable, .failed] {
                value.status = status
                XCTAssertEqual(QuotaStore.invalidatesCache(value), status != .failed)
                XCTAssertNil(DockQuota(source: source, providers: [value]))
            }
        }
    }

    func testTiesPreferFirstScheduledResetAndMissingDateStaysMissing() throws {
        let p = codex([window(.weekly, 100), window(.daily, 100, after: 3600), window(.hourly, 100, after: 90)])
        let q = try XCTUnwrap(DockQuota(source: "Codex", providers: [p]))
        XCTAssertEqual(q.limits[0].window.resetAt, now.addingTimeInterval(90))
        XCTAssertEqual(q.limits[0].percent, 100)
        let noDate = try XCTUnwrap(DockQuota(source: "Codex", providers: [codex([window(.other, 40)])]))
        XCTAssertNil(noDate.limits[0].window.resetAt)
        XCTAssertTrue(noDate.accessibilityText(now: now).contains(L10n.t("重置时间未知")))
        XCTAssertTrue(q.accessibilityText(now: now).contains(L10n.t("尚未使用")))
    }

    func testEmptyIsDistinctFromUnknownAndInvalidValuesCannotReachTrim() throws {
        let unknown = [window(.weekly, nil), window(.daily, .nan), window(.hourly, .infinity)]
        XCTAssertNil(DockQuota(source: "Codex", providers: [codex(unknown)]))
        for (input, expected) in [(-2.0, 0.0), (0, 0), (0.25, 0.25), (101, 100)] {
            let q = try XCTUnwrap(DockQuota(source: "Codex", providers: [codex(unknown + [window(.fiveHour, input)])]))
            XCTAssertEqual(q.limits[0].percent, expected)
            XCTAssertEqual(q.items[q.limits[0].index].window.remainingPercent, expected)
            XCTAssertTrue(q.items.dropLast().allSatisfy { $0.window.remainingPercent == nil })
        }
    }

    func testClockAndRefreshFailureNeverRefillTheRing() throws {
        var p = codex([window(.fiveHour, 0, after: 45), window(.weekly, 88, after: 3600)])
        let current = try XCTUnwrap(DockQuota(source: "Codex", providers: [p]))
        XCTAssertFalse(current.isHistorical(at: now))
        XCTAssertTrue(current.isHistorical(at: now.addingTimeInterval(45)))
        XCTAssertTrue(current.accessibilityText(now: now.addingTimeInterval(46)).contains(L10n.t("已到重置时间，等待刷新")))
        XCTAssertEqual(current.limits[0].percent, 0)
        p.warning = "Offline"
        let cached = try XCTUnwrap(DockQuota(source: "Codex", providers: [p]))
        XCTAssertTrue(cached.isHistorical(at: now))
        XCTAssertEqual(cached.limits[0].percent, 0)
        XCTAssertEqual(cached.updatedAt, now)
        XCTAssertTrue(cached.accessibilityText(now: now).contains(L10n.t("刷新失败，显示上次结果")))
    }

    func testNearBoundariesAndLiveCountdown() {
        XCTAssertTrue(QuotaText.remainingText(0.2).contains("<1%"))
        XCTAssertTrue(QuotaText.remainingText(99.6).contains(">99%"))
        XCTAssertEqual(QuotaText.resetLine(nil, remaining: 99.6), L10n.t("重置时间未知"))
        let end = now.addingTimeInterval(4.2)
        XCTAssertTrue(QuotaText.resetLine(end, remaining: 0, now: now, countdown: .live)
            .contains(L10n.isEnglish ? "5s" : "5 秒"))
        XCTAssertEqual(QuotaText.resetLine(end, remaining: 0, now: end, countdown: .live), L10n.t("已到重置时间，等待刷新"))
    }

    func testPanelSummaryUsesSameGroupWindowAndResetAsDock() throws {
        let limited = window(.fiveHour, 7.5, after: 600)
        let group = QuotaGroup(id: "thirdParty", title: "Third party",
                               windows: [window(.weekly, 89, after: 80000), limited])
        let other = QuotaGroup(id: "gemini", title: "Gemini", windows: [window(.daily, 10, after: 60)])
        let p = ProviderQuota(providerID: "antigravity", displayName: "Antigravity",
                              groups: [other, group], updatedAt: now)
        let q = try XCTUnwrap(DockQuota(provider: p))
        XCTAssertEqual(q, DockQuota(source: "Antigravity", providers: [p]))
        XCTAssertEqual(q.compactText, "10%/8%")
        let hint = QuotaText.summaryHelp(p, quota: q, now: now)
        XCTAssertTrue(hint.contains(QuotaText.windowTitle(limited)))
        XCTAssertTrue(hint.contains(QuotaText.groupTitle(group)))
        XCTAssertTrue(hint.contains(QuotaText.groupTitle(other)))
        XCTAssertTrue(hint.contains(QuotaText.resetLine(other.windows[0].resetAt, remaining: 10, now: now)))
        XCTAssertTrue(hint.contains(QuotaText.resetLine(limited.resetAt, remaining: 7.5, now: now)))
    }

    func testAntigravityExhaustionAndUnknownDoNotOverrideOtherGroup() throws {
        func split(_ first: Double?, _ second: Double?) -> ProviderQuota {
            ProviderQuota(providerID: "antigravity", displayName: "Antigravity", groups: [
                QuotaGroup(id: "thirdParty", title: "Claude & GPT", windows: [
                    window(.weekly, second == nil ? nil : 50, after: 10000), window(.fiveHour, second, after: 45)]),
                QuotaGroup(id: "gemini", title: "Gemini", windows: [
                    window(.weekly, 96, after: 20000), window(.fiveHour, first, after: 130)])
            ], updatedAt: now)
        }

        let p = split(86, 0)
        let q = try XCTUnwrap(DockQuota(provider: p))
        XCTAssertEqual(q.compactText, "86%/0%")
        XCTAssertEqual(q.limits.map(\.index), [1, 3])
        XCTAssertEqual(q.limits.map(\.window.kind), [.fiveHour, .fiveHour])
        XCTAssertFalse(q.isHistorical(at: now))
        XCTAssertTrue(q.isHistorical(at: now.addingTimeInterval(46)))
        XCTAssertEqual(q.items[2].window.remainingPercent, 50)
        let hint = QuotaText.summaryHelp(p, quota: q, now: now)
        for limit in q.limits {
            XCTAssertTrue(hint.contains(try XCTUnwrap(limit.heading)))
            XCTAssertTrue(hint.contains(QuotaText.remainingText(limit.percent)))
            XCTAssertTrue(hint.contains(QuotaText.resetLine(limit.window.resetAt, remaining: limit.percent, now: now)))
        }
        XCTAssertEqual(DockQuota(provider: split(0, 75))?.compactText, "0%/50%")
        XCTAssertEqual(DockQuota(provider: split(0, 0))?.compactText, "0%/0%")
        XCTAssertEqual(DockQuota(provider: split(0.2, nil))?.compactText, "<1%/—")
        var only = p
        only.groups.removeFirst()
        XCTAssertEqual(DockQuota(provider: only)?.compactText, "86%")
        XCTAssertFalse(QuotaText.summaryHelp(only, quota: DockQuota(provider: only)).contains(L10n.t("左环")))
    }

    func testCompactQuotaDistinguishesUnavailableEmptyAndLastKnownValues() throws {
        XCTAssertEqual(QuotaText.remainingText(nil, compact: true), "—")
        XCTAssertEqual(QuotaText.remainingText(.nan, compact: true), "—")
        XCTAssertEqual(QuotaText.remainingText(0, compact: true), "0%")
        XCTAssertEqual(QuotaText.remainingText(0.2, compact: true), "<1%")
        XCTAssertEqual(QuotaText.remainingText(99.7, compact: true), ">99%")
        XCTAssertEqual(QuotaText.remainingText(100, compact: true), "100%")
        var p = codex([window(.weekly, 0, after: 30)])
        let current = try XCTUnwrap(DockQuota(provider: p))
        XCTAssertNil(current.limits[0].heading)
        let expired = QuotaText.summaryHelp(p, quota: current, now: now.addingTimeInterval(31))
        XCTAssertTrue(expired.contains(L10n.t("已到重置时间，等待刷新")))
        XCTAssertTrue(expired.contains(L10n.t("上次结果")))
        p.warning = "Offline"
        XCTAssertTrue(QuotaText.summaryHelp(p, quota: DockQuota(provider: p), now: now)
            .contains(L10n.t("刷新失败，显示上次结果")))
        p.status = .needsLogin
        p.message = "Sign in"
        XCTAssertNil(DockQuota(provider: p))
        XCTAssertEqual(QuotaText.summaryHelp(p, quota: nil, now: now), "Sign in")
    }

    func testOldSnapshotsKeepTheirDateAndAreMutedUntilRefreshed() throws {
        let q = try XCTUnwrap(DockQuota(source: "Codex", providers: [codex([window(.weekly, 70)])]))
        let tomorrow = now.addingTimeInterval(86400)
        XCTAssertTrue(q.isHistorical(at: tomorrow))
        XCTAssertFalse(q.isHistorical(at: now.addingTimeInterval(61)))
        XCTAssertNotEqual(QuotaText.updatedText(now, now: tomorrow), QuotaText.updatedText(now, now: now))
    }

    func testQuotaAdvisorTextsFlowIntoDockAndSummaryHelp() throws {
        let weekly = QuotaWindow(id: "gemini-weekly", kind: .weekly, windowMinutes: 10_080,
                                 remainingPercent: 100, usedPercent: 0,
                                 resetAt: now.addingTimeInterval(33 * 3600))
        let group = QuotaGroup(id: "gemini", title: "Gemini", windows: [weekly])
        let p = ProviderQuota(providerID: "antigravity", displayName: "Antigravity",
                              groups: [group], updatedAt: now)
        let advice = try XCTUnwrap(QuotaAdvisor.advice(for: p, now: now).first)
        XCTAssertTrue(advice.unusedRisk)
        let line = try XCTUnwrap(QuotaText.advisorLine(advice))
        XCTAssertTrue(line.contains("100%"))
        let notice = QuotaText.expiryNotice(advice, now: now)
        XCTAssertTrue(notice.contains("Antigravity"))
        XCTAssertTrue(notice.contains(QuotaText.windowTitle(weekly)))
        let q = try XCTUnwrap(DockQuota(provider: p))
        let hint = QuotaText.summaryHelp(p, quota: q, now: now)
        XCTAssertTrue(hint.contains(line))
        XCTAssertTrue(q.accessibilityText(now: now).contains(line))

        // 刚重置的周期不外推，不额外显示节奏行
        let fresh = QuotaWindow(id: "fresh", kind: .weekly, windowMinutes: 10_080,
                                remainingPercent: 100, usedPercent: 0,
                                resetAt: now.addingTimeInterval(7 * 86400))
        let freshGroup = QuotaGroup(id: "gemini", title: "Gemini", windows: [fresh])
        let freshProvider = ProviderQuota(providerID: "antigravity", displayName: "Antigravity",
                                          groups: [freshGroup], updatedAt: now)
        let unknown = try XCTUnwrap(QuotaAdvisor.advice(for: freshProvider, now: now).first)
        XCTAssertNil(QuotaText.advisorLine(unknown))
    }

    @MainActor func testTipPlacementStaysOnTheCorrectScreenAndOutOfTheDock() async {
        for display in [CGRect(x: 0, y: 40, width: 1440, height: 800),
                        CGRect(x: -1920, y: -270, width: 1920, height: 1080)] {
            for right in [true, false] {
                let dock = CGRect(x: right ? display.maxX - 64 : display.minX, y: display.minY, width: 64, height: 400)
                for y in [display.minY + 8, display.midY, display.maxY - 8] {
                    let f = DockQuotaHoverArea.frame(size: CGSize(width: 296, height: 314),
                                                     dock: dock, centerY: y, visible: display)
                    XCTAssertTrue(display.contains(f))
                    XCTAssertEqual(right ? f.maxX : f.minX, right ? dock.minX : dock.maxX)
                    if y == display.midY { XCTAssertEqual(f.midY, y) }
                }
            }
        }
    }

    @MainActor func testOfflineStoreDoesNotStartFetchesOnRefresh() async {
        let store = QuotaStore()
        store.refreshIfStale()
        store.refreshNow()
        XCTAssertFalse(store.refreshing)
        XCTAssertTrue(store.providers.isEmpty)
    }
}
#endif
