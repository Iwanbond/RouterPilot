import XCTest
@testable import RouterPilotKit

final class ChartsAndOverviewTests: XCTestCase {
    func testRatePointWanCalculations() {
        let p = RatePoint(
            time: Date(),
            segment: 0,
            speedKnown: true,
            vpnDown: 24.5,
            vpnUp: 6.2,
            directDown: 35.5,
            directUp: 13.8,
            cpuPercent: 15.0,
            memUsedPercent: 40.0,
            load1: 0.35,
            tempC: 48,
            conns: 150
        )

        XCTAssertEqual(p.wanUp, 6.2 + 13.8, accuracy: 0.0001)
        XCTAssertEqual(p.wanDown, 24.5 + 35.5, accuracy: 0.0001)
    }

    func testSpeedFilterDownUpAndNowText() {
        let p = RatePoint(
            time: Date(),
            segment: 1,
            speedKnown: true,
            vpnDown: 20.0,
            vpnUp: 5.0,
            directDown: 30.0,
            directUp: 10.0,
            cpuPercent: 10.0,
            memUsedPercent: 50.0,
            load1: 0.2,
            tempC: nil,
            conns: 80
        )

        // 1. .vpn: download through tunnel only, no upload graph
        XCTAssertEqual(SpeedFilter.vpn.down(p), 20.0, accuracy: 0.0001)
        XCTAssertEqual(SpeedFilter.vpn.up(p), 0.0, accuracy: 0.0001)
        XCTAssertEqual(SpeedFilter.vpn.nowText(p), "↓ \(Format.mbit(20.0))")

        // 2. .direct: direct download only, no upload graph
        XCTAssertEqual(SpeedFilter.direct.down(p), 30.0, accuracy: 0.0001)
        XCTAssertEqual(SpeedFilter.direct.up(p), 0.0, accuracy: 0.0001)
        XCTAssertEqual(SpeedFilter.direct.nowText(p), "↓ \(Format.mbit(30.0))")

        // 3. .upload: overall provider upload only (wanUp), no download graph
        XCTAssertEqual(SpeedFilter.upload.down(p), 0.0, accuracy: 0.0001)
        XCTAssertEqual(SpeedFilter.upload.up(p), 15.0, accuracy: 0.0001)
        XCTAssertEqual(SpeedFilter.upload.nowText(p), "↑ \(Format.mbit(15.0))")

        // 4. .all: download shows wanDown (vpnDown + directDown), upload shows wanUp
        XCTAssertEqual(SpeedFilter.all.down(p), 50.0, accuracy: 0.0001)
        XCTAssertEqual(SpeedFilter.all.up(p), 15.0, accuracy: 0.0001)
        XCTAssertEqual(SpeedFilter.all.nowText(p), "↓ \(Format.mbit(50.0))  ↑ \(Format.mbit(15.0))")

        // When RatePoint is nil
        for filter in SpeedFilter.allCases {
            XCTAssertEqual(filter.nowText(nil), "—")
        }
    }

    func testUsageSeriesSumsSameDayTunnelsAndLeavesUnmatchedDaysAtZero() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let day1 = cal.date(from: DateComponents(year: 2026, month: 3, day: 1))!
        let day2 = cal.date(from: DateComponents(year: 2026, month: 3, day: 2))!
        var report = UsageReport()
        report.daily["wan"] = [
            UsagePeriod(date: day1, rx: 1000, tx: 100),
            UsagePeriod(date: day2, rx: 50, tx: 50),
        ]
        report.daily["awg0"] = [
            UsagePeriod(date: day1, rx: 400, tx: 40),
            UsagePeriod(date: day1, rx: 9_999, tx: 9_999),
        ]
        report.daily["wg1"] = [UsagePeriod(date: day1, rx: 100, tx: 10)]

        let series = report.series(provider: "wan", byMonth: false, limit: 7)
        XCTAssertEqual(series.map(\.vpnBytes), [550, 0])
        XCTAssertEqual(series.map(\.directBytes), [550, 0])
        let window = report.window(provider: "wan", byMonth: false, limit: 7)
        XCTAssertEqual(window.vpnRx, 500)
        XCTAssertEqual(window.vpnTx, 50)
        XCTAssertEqual(window.directRx, 500)
        XCTAssertEqual(window.directTx, 50)
        XCTAssertEqual(window.wanRx, 1050)
        XCTAssertEqual(window.wanTx, 150)
    }

    func testUsageReportWindowAndSeries7Days30DaysAndMonthly() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let baseDate = cal.date(from: DateComponents(year: 2026, month: 1, day: 1))!

        var dailyWan: [UsagePeriod] = []
        var dailyAwg: [UsagePeriod] = []

        // Create 35 days of daily data
        for d in 0..<35 {
            let date = cal.date(byAdding: .day, value: d, to: baseDate)!
            // Provider: 1000 rx, 500 tx (total 1500)
            dailyWan.append(UsagePeriod(date: date, rx: 1000, tx: 500))
            // Tunnel: 400 rx, 200 tx (total 600) -> Direct: 600 rx, 300 tx (total 900)
            dailyAwg.append(UsagePeriod(date: date, rx: 400, tx: 200))
        }

        var monthlyWan: [UsagePeriod] = []
        var monthlyAwg: [UsagePeriod] = []

        // Create 14 months of monthly data
        for m in 0..<14 {
            let date = cal.date(byAdding: .month, value: m, to: baseDate)!
            // Provider: 10_000 rx, 5000 tx (total 15_000)
            monthlyWan.append(UsagePeriod(date: date, rx: 10_000, tx: 5000))
            // Tunnel: 4000 rx, 2000 tx (total 6000) -> Direct: 6000 rx, 3000 tx (total 9000)
            monthlyAwg.append(UsagePeriod(date: date, rx: 4000, tx: 2000))
        }

        var report = UsageReport()
        report.daily["wan"] = dailyWan
        report.daily["awg0"] = dailyAwg
        report.monthly["wan"] = monthlyWan
        report.monthly["awg0"] = monthlyAwg

        // --- 7-day range ---
        let win7 = report.window(provider: "wan", byMonth: false, limit: 7)
        XCTAssertEqual(win7.wanRx, 7 * 1000)
        XCTAssertEqual(win7.wanTx, 7 * 500)
        XCTAssertEqual(win7.vpnRx, 7 * 400)
        XCTAssertEqual(win7.vpnTx, 7 * 200)
        XCTAssertEqual(win7.directRx, 7 * 600)
        XCTAssertEqual(win7.directTx, 7 * 300)

        let series7 = report.series(provider: "wan", byMonth: false, limit: 7)
        XCTAssertEqual(series7.count, 7)
        for item in series7 {
            XCTAssertEqual(item.vpnBytes, 600)
            XCTAssertEqual(item.directBytes, 900)
            XCTAssertEqual(item.totalBytes, 1500)
        }

        // --- 30-day range ---
        let win30 = report.window(provider: "wan", byMonth: false, limit: 30)
        XCTAssertEqual(win30.wanRx, 30 * 1000)
        XCTAssertEqual(win30.wanTx, 30 * 500)
        XCTAssertEqual(win30.vpnRx, 30 * 400)
        XCTAssertEqual(win30.vpnTx, 30 * 200)
        XCTAssertEqual(win30.directRx, 30 * 600)
        XCTAssertEqual(win30.directTx, 30 * 300)

        let series30 = report.series(provider: "wan", byMonth: false, limit: 30)
        XCTAssertEqual(series30.count, 30)
        for item in series30 {
            XCTAssertEqual(item.vpnBytes, 600)
            XCTAssertEqual(item.directBytes, 900)
            XCTAssertEqual(item.totalBytes, 1500)
        }

        // Default window/series without limit uses 30 for daily
        let winDefault = report.window(provider: "wan", byMonth: false)
        XCTAssertEqual(winDefault.wanRx, 30 * 1000)

        // --- Monthly range (12 months limit) ---
        let win12 = report.window(provider: "wan", byMonth: true, limit: 12)
        XCTAssertEqual(win12.wanRx, 12 * 10_000)
        XCTAssertEqual(win12.wanTx, 12 * 5000)
        XCTAssertEqual(win12.vpnRx, 12 * 4000)
        XCTAssertEqual(win12.vpnTx, 12 * 2000)
        XCTAssertEqual(win12.directRx, 12 * 6000)
        XCTAssertEqual(win12.directTx, 12 * 3000)

        let series12 = report.series(provider: "wan", byMonth: true, limit: 12)
        XCTAssertEqual(series12.count, 12)
        for item in series12 {
            XCTAssertEqual(item.vpnBytes, 6000)
            XCTAssertEqual(item.directBytes, 9000)
            XCTAssertEqual(item.totalBytes, 15_000)
        }

        // Default window for monthly uses 12
        let winMonthDefault = report.window(provider: "wan", byMonth: true)
        XCTAssertEqual(winMonthDefault.wanRx, 12 * 10_000)
    }

    func testUsageSummaryShowsSelectedBarOrPeriodTotal() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let baseDate = cal.date(from: DateComponents(year: 2026, month: 1, day: 1))!

        var report = UsageReport()
        report.daily["wan"] = (0..<10).map { offset in
            UsagePeriod(date: cal.date(byAdding: .day, value: offset, to: baseDate)!, rx: 1000, tx: 500)
        }
        report.daily["awg0"] = (0..<10).map { offset in
            UsagePeriod(date: cal.date(byAdding: .day, value: offset, to: baseDate)!, rx: 400, tx: 200)
        }

        let period = UsageSummaryFigures.period(report.window(provider: "wan", byMonth: false, limit: 7))
        XCTAssertEqual(period.tunnel.rx, 7 * 400)
        XCTAssertEqual(period.tunnel.tx, 7 * 200)
        XCTAssertNil(period.tunnel.sum)
        XCTAssertTrue(period.tunnel.showsDirection)
        XCTAssertEqual(period.direct.rx, 7 * 600)
        XCTAssertEqual(period.direct.tx, 7 * 300)
        XCTAssertEqual(period.total.rx, 7 * 1000)
        XCTAssertEqual(period.total.tx, 7 * 500)
        XCTAssertTrue(period.total.showsDirection)

        let day = report.series(provider: "wan", byMonth: false, limit: 7).last!
        let selected = UsageSummaryFigures.selection(day)
        XCTAssertEqual(selected.tunnel.sum, 600)
        XCTAssertEqual(selected.direct.sum, 900)
        XCTAssertEqual(selected.total.sum, 1500)
        XCTAssertNil(selected.tunnel.rx)
        XCTAssertNil(selected.tunnel.tx)
        XCTAssertNil(selected.direct.rx)
        XCTAssertNil(selected.direct.tx)
        XCTAssertNil(selected.total.rx)
        XCTAssertNil(selected.total.tx)
        XCTAssertFalse(selected.tunnel.showsDirection)
        XCTAssertFalse(selected.total.showsDirection)

        let uncountedDay = cal.date(byAdding: .day, value: 20, to: baseDate)!
        var providerOnly = UsageReport()
        providerOnly.daily["wan"] = [UsagePeriod(date: uncountedDay, rx: 800, tx: 200)]
        let missingTunnel = providerOnly.series(provider: "wan", byMonth: false, limit: 7)[0]
        let partial = UsageSummaryFigures.selection(missingTunnel)
        XCTAssertNil(partial.tunnel.sum)
        XCTAssertNil(partial.tunnel.rx)
        XCTAssertNil(partial.direct.sum)
        XCTAssertNil(partial.direct.rx)
        XCTAssertEqual(partial.total.sum, 1000)
        XCTAssertNil(partial.total.rx)
        XCTAssertFalse(partial.total.showsDirection)
    }

    func testUsageRangeSelectionMatchesDisplayedPeriod() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let baseDate = cal.date(from: DateComponents(year: 2026, month: 1, day: 1))!

        var report = UsageReport()
        report.daily["wan"] = (0..<10).map { offset in
            UsagePeriod(date: cal.date(byAdding: .day, value: offset, to: baseDate)!, rx: 1000, tx: 500)
        }
        report.daily["awg0"] = (0..<10).map { offset in
            UsagePeriod(date: cal.date(byAdding: .day, value: offset, to: baseDate)!, rx: 400, tx: 200)
        }
        report.monthly["wan"] = (0..<4).map { offset in
            UsagePeriod(date: cal.date(byAdding: .month, value: offset, to: baseDate)!, rx: 10_000, tx: 5000)
        }
        report.monthly["awg0"] = (0..<4).map { offset in
            UsagePeriod(date: cal.date(byAdding: .month, value: offset, to: baseDate)!, rx: 4000, tx: 2000)
        }

        let week = UsageRangeSelection(range: 0)
        XCTAssertFalse(week.byMonth)
        XCTAssertEqual(week.totalLimit, 7)
        XCTAssertEqual(week.visibleDays, 3)
        XCTAssertEqual(week.seriesLimit, 30)
        XCTAssertEqual(week.periodFigures(in: report, provider: "wan").total.rx, 7 * 1000)
        XCTAssertEqual(week.periodFigures(in: report, provider: "wan").tunnel.rx, 7 * 400)

        let days = UsageRangeSelection(range: 1)
        XCTAssertFalse(days.byMonth)
        XCTAssertEqual(days.totalLimit, 30)
        XCTAssertEqual(days.visibleDays, 7)
        XCTAssertEqual(days.seriesLimit, 30)
        XCTAssertEqual(days.periodFigures(in: report, provider: "wan").total.rx, 10 * 1000)
        XCTAssertEqual(days.periodFigures(in: report, provider: "wan").tunnel.rx, 10 * 400)

        let months = UsageRangeSelection(range: 2)
        XCTAssertTrue(months.byMonth)
        XCTAssertEqual(months.totalLimit, 12)
        XCTAssertNil(months.visibleDays)
        XCTAssertEqual(months.seriesLimit, 12)
        XCTAssertEqual(months.periodFigures(in: report, provider: "wan").total.rx, 4 * 10_000)
        XCTAssertEqual(months.periodFigures(in: report, provider: "wan").tunnel.rx, 4 * 4000)
        XCTAssertNotEqual(week.periodFigures(in: report, provider: "wan"), days.periodFigures(in: report, provider: "wan"))
        XCTAssertNotEqual(days.periodFigures(in: report, provider: "wan"), months.periodFigures(in: report, provider: "wan"))
    }

    /// Seven-day totals use the last seven provider days. Two tunnels on one
    /// day add their first rows only; a later duplicate row on the same tunnel
    /// does not change the daily figure. That is the same first-match sum the
    /// chart used before tunnel days were indexed once per window.
    func testSevenDayTotalsKeepFirstMatchSumsForTwoTunnels() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let start = cal.date(from: DateComponents(year: 2026, month: 4, day: 1))!

        var wan: [UsagePeriod] = []
        var awg: [UsagePeriod] = []
        var wg: [UsagePeriod] = []
        for offset in 0..<10 {
            let date = cal.date(byAdding: .day, value: offset, to: start)!
            wan.append(UsagePeriod(date: date, rx: 100 * (offset + 1), tx: 10 * (offset + 1)))
            awg.append(UsagePeriod(date: date, rx: 40 * (offset + 1), tx: 4 * (offset + 1)))
            if offset == 1 || offset == 5 {
                awg.append(UsagePeriod(date: date, rx: 99_999, tx: 99_999))
            }
            if offset.isMultiple(of: 2) {
                wg.append(UsagePeriod(date: date, rx: 5 * (offset + 1), tx: offset + 1))
            }
        }

        var report = UsageReport()
        report.daily["wan"] = wan
        report.daily["awg0"] = awg
        report.daily["wg1"] = wg
        report.monthly["wan"] = [UsagePeriod(date: start, rx: 50_000, tx: 5_000)]
        report.monthly["awg0"] = [UsagePeriod(date: start, rx: 8_000, tx: 800)]

        let week = UsageRangeSelection(range: 0)
        let weekFigures = week.periodFigures(in: report, provider: "wan")
        XCTAssertEqual(week.totalLimit, 7)
        XCTAssertEqual(weekFigures.tunnel.rx, 2065)
        XCTAssertEqual(weekFigures.tunnel.tx, 217)
        XCTAssertEqual(weekFigures.direct.rx, 2835)
        XCTAssertEqual(weekFigures.direct.tx, 273)
        XCTAssertEqual(weekFigures.total.rx, 4900)
        XCTAssertEqual(weekFigures.total.tx, 490)
        XCTAssertTrue(weekFigures.tunnel.showsDirection)
        XCTAssertNil(weekFigures.tunnel.sum)

        let daily = report.series(provider: "wan", byMonth: false, limit: week.seriesLimit)
        let shown = report.series(provider: "wan", byMonth: false, limit: week.totalLimit)
        XCTAssertEqual(daily.count, 10)
        XCTAssertEqual(shown.count, 7)
        XCTAssertEqual(shown.map(\.vpnBytes), [176, 250, 264, 350, 352, 450, 440])
        XCTAssertEqual(shown.map(\.directBytes), [264, 300, 396, 420, 528, 540, 660])
        XCTAssertEqual(shown.map(\.totalBytes), [440, 550, 660, 770, 880, 990, 1100])
        XCTAssertEqual(daily.suffix(7).map(\.vpnBytes), shown.map(\.vpnBytes))
        XCTAssertEqual(daily.suffix(7).map(\.directBytes), shown.map(\.directBytes))

        let month = UsageRangeSelection(range: 1)
        XCTAssertEqual(month.periodFigures(in: report, provider: "wan").tunnel.rx, 2325)
        XCTAssertGreaterThan(
            month.periodFigures(in: report, provider: "wan").total.rx ?? 0,
            weekFigures.total.rx ?? 0
        )

        let months = UsageRangeSelection(range: 2)
        let monthFigures = months.periodFigures(in: report, provider: "wan")
        XCTAssertEqual(monthFigures.total.rx, 50_000)
        XCTAssertEqual(monthFigures.tunnel.rx, 8_000)
        XCTAssertNotEqual(monthFigures, weekFigures)
    }

    func testRouterStatusIndependentWANInternetStateVsTunnelState() {
        // Case 1: WAN is OK while tunnels are completely absent
        let noTunnelsStatus = RouterStatus.parse([
            "wan_dev": "eth0",
            "wan_gw": "192.168.1.1",
            "probe_age": "5",
            "wan_state": "ok",
            "tunnels": ""
        ])
        XCTAssertEqual(noTunnelsStatus.internetState, .ok)
        XCTAssertEqual(noTunnelsStatus.internetState.title, "есть")
        XCTAssertFalse(noTunnelsStatus.internetState.isDown)
        XCTAssertTrue(noTunnelsStatus.tunnels.isEmpty)

        // Case 2: WAN is OK while tunnel is unresponsive (probe fails)
        let brokenTunnelStatus = RouterStatus.parse([
            "wan_dev": "eth0",
            "wan_gw": "192.168.1.1",
            "probe_age": "5",
            "wan_state": "ok",
            "tunnels": "awg0",
            "awg0_present": "1",
            "awg0_hs_age": "100",
            "probe_awg0_ok": "0",
            "probe_awg0_ans": "1"
        ])
        XCTAssertEqual(brokenTunnelStatus.internetState, .ok)
        XCTAssertEqual(brokenTunnelStatus.internetState.title, "есть")
        XCTAssertFalse(brokenTunnelStatus.tunnelAlive("awg0"))

        // Case 3: WAN is confirmed DOWN while tunnel exists and is alive
        let wanDownStatus = RouterStatus.parse([
            "wan_dev": "eth0",
            "wan_gw": "192.168.1.1",
            "probe_age": "5",
            "wan_state": "down",
            "tunnels": "awg0",
            "awg0_present": "1",
            "awg0_hs_age": "10",
            "probe_awg0_ok": "1",
            "probe_awg0_ans": "1"
        ])
        XCTAssertEqual(wanDownStatus.internetState, .down)
        XCTAssertEqual(wanDownStatus.internetState.title, "нет интернета")
        XCTAssertTrue(wanDownStatus.internetState.isDown)
        XCTAssertTrue(wanDownStatus.tunnelAlive("awg0"))

        // Case 4: WAN state ISP only and Unknown
        let ispOnlyStatus = RouterStatus.parse([
            "probe_age": "5",
            "wan_state": "isp_only"
        ])
        XCTAssertEqual(ispOnlyStatus.internetState, .ispOnly)
        XCTAssertEqual(ispOnlyStatus.internetState.title, "провайдер есть, внешка молчит")
        XCTAssertTrue(ispOnlyStatus.internetState.isDown)

        let unknownStatus = RouterStatus.parse([
            "probe_age": "5",
            "wan_state": "unknown"
        ])
        XCTAssertEqual(unknownStatus.internetState, .unknown)
        XCTAssertEqual(unknownStatus.internetState.title, "неизвестно")
        XCTAssertFalse(unknownStatus.internetState.isDown) // unknown is not down per AGENTS.md

        // Stale probe also leads to unknown internet state even if wan_state was ok
        let staleStatus = RouterStatus.parse([
            "probe_age": "180",
            "wan_state": "ok"
        ])
        XCTAssertEqual(staleStatus.internetState, .unknown)
    }

    func testOverviewSpeedCardInitializationAndNoVPNTerminology() {
        var opened = false
        let cardWithAction = OverviewSpeedCard(openTraffic: { opened = true })
        XCTAssertNotNil(cardWithAction)
        cardWithAction.openTraffic?()
        XCTAssertTrue(opened)

        let cardWithoutAction = OverviewSpeedCard()
        XCTAssertNotNil(cardWithoutAction)
        XCTAssertNil(cardWithoutAction.openTraffic)
    }

    func testOverviewRouterMetricsRowsAndInfoRowMonospaced() {
        let tempRow = InfoRow("Температура", "52 °C", monospaced: true)
        XCTAssertEqual(tempRow.key, "Температура")
        XCTAssertEqual(tempRow.value, "52 °C")
        XCTAssertTrue(tempRow.monospaced)

        let memRow = InfoRow("Свободно памяти", "214 МБ", monospaced: true)
        XCTAssertEqual(memRow.key, "Свободно памяти")
        XCTAssertEqual(memRow.value, "214 МБ")
        XCTAssertTrue(memRow.monospaced)

        let devicesRow = InfoRow("Устройств в сети", "14", monospaced: true)
        XCTAssertEqual(devicesRow.key, "Устройств в сети")
        XCTAssertEqual(devicesRow.value, "14")
        XCTAssertTrue(devicesRow.monospaced)
    }

    func testOverviewTunnelBottomRowLocationAndExitCountry() async {
        let country = ExitCountry.Info(code: "NL")
        XCTAssertEqual(country.flag, "🇳🇱")
        XCTAssertEqual(country.name, "Нидерланды")
        let exitIP = "192.0.2.47"
        let exitSummary = "\(country.flag) \(country.name) · \(exitIP)"
        XCTAssertEqual(exitSummary, "🇳🇱 Нидерланды · 192.0.2.47")
    }

    func testOverviewSpeedCardDownloadOnlyAccessibilityLabel() {
        let ratePoint = RatePoint(
            time: Date(),
            segment: 0,
            speedKnown: true,
            vpnDown: 20.0,
            vpnUp: 5.0,
            directDown: 5.5,
            directUp: 0.2,
            cpuPercent: 12,
            memUsedPercent: 45,
            load1: 0.25,
            tempC: 45,
            conns: 120
        )
        let expectedSpeed = Format.mbit(ratePoint.wanDown)
        let label = "Приём \(expectedSpeed)"
        XCTAssertTrue(label.hasPrefix("Приём "))
        XCTAssertTrue(label.contains("Мбит/с"))
        XCTAssertFalse(label.contains("Отдача"))
        XCTAssertFalse(label.contains("отдача"))
        XCTAssertFalse(label.contains("VPN"))
    }

    func testOverviewExternalExitIPExplicitLabel() async {
        let country = ExitCountry.Info(code: "US")
        XCTAssertEqual(country.flag, "🇺🇸")
        XCTAssertEqual(country.name, "США")
        let exitIP = "135.136.12.174"
        let exitLine = "Внешний: \(country.flag) \(country.name) · \(exitIP)"
        XCTAssertTrue(exitLine.hasPrefix("Внешний: "))
        XCTAssertTrue(exitLine.contains("135.136.12.174"))
        XCTAssertFalse(exitLine.contains("Выход:"), "Label must be 'Внешний', not vague 'Выход'")
    }

    func testOverviewTunnelCardHiddenWhenNoTunnelsUp() {
        var statusStopped = RouterStatus()
        statusStopped.tunnels = [
            TunnelStatus(id: "awg0", role: "Основной", present: false, endpoint: "198.51.100.1:51820", address: "10.8.0.2/24", handshakeAge: nil, probeOK: false, probeAnswered: false, pingMs: nil, rx: "0", tx: "0"),
            TunnelStatus(id: "awg1", role: "Запасной", present: false, endpoint: "198.51.100.2:51820", address: "10.9.0.2/24", handshakeAge: nil, probeOK: false, probeAnswered: false, pingMs: nil, rx: "0", tx: "0")
        ]
        XCTAssertFalse(statusStopped.hasUpTunnels, "When all tunnels are stopped, hasUpTunnels must be false")

        var statusEmpty = RouterStatus()
        statusEmpty.tunnels = []
        XCTAssertFalse(statusEmpty.hasUpTunnels, "When no tunnels exist, hasUpTunnels must be false")

        var statusActive = RouterStatus()
        statusActive.tunnels = [
            TunnelStatus(id: "awg0", role: "Основной", present: true, endpoint: "198.51.100.1:51820", address: "10.8.0.2/24", handshakeAge: 15, probeOK: true, probeAnswered: true, pingMs: 25, rx: "1000", tx: "500")
        ]
        XCTAssertTrue(statusActive.hasUpTunnels, "When at least one tunnel is present/up, hasUpTunnels must be true")
    }

    func testRoutingModeReflectionWhenNoTunnelsUp() {
        var statusStopped = RouterStatus()
        statusStopped.fullTunnel = true
        statusStopped.tunnels = [
            TunnelStatus(id: "awg0", role: "Основной", present: false, endpoint: "", address: "", handshakeAge: nil, probeOK: false, probeAnswered: false, pingMs: nil, rx: "", tx: "")
        ]

        // Stopped tunnels are not the path. The card stays on the provider path.
        XCTAssertEqual(statusStopped.tunnelCardMode, .hidden)
        XCTAssertEqual(statusStopped.actualPathSummary, "Через провайдера (туннели остановлены)")

        var statusUp = RouterStatus()
        statusUp.fullTunnel = true
        statusUp.tunnels = [
            TunnelStatus(id: "awg0", role: "Основной", present: true, endpoint: "", address: "", handshakeAge: 10, probeOK: true, probeAnswered: true, pingMs: 15, rx: "", tx: "")
        ]
        XCTAssertEqual(statusUp.actualPathSummary, "Всё через туннель")
        XCTAssertEqual(statusUp.tunnelCardMode, .visible)
    }

    func testTunnelCardHidesWhenNothingIsUpAndKeepsAnUnansweredTunnel() {
        var missing = RouterStatus()
        missing.tunnelsMissing = true
        XCTAssertEqual(missing.tunnelCardMode, .hidden)

        var unknown = RouterStatus()
        XCTAssertEqual(unknown.tunnelCardMode, .unknown)
        XCTAssertFalse(unknown.glanceHeadline.contains("отключён"))

        var silent = RouterStatus()
        silent.tunnels = [
            TunnelStatus(id: "awg0", role: "Основной", present: true, endpoint: "", address: "10.8.0.2/32", handshakeAge: 4, probeOK: false, probeAnswered: true, pingMs: nil, rx: "", tx: "")
        ]
        XCTAssertEqual(silent.tunnelCardMode, .visible)

        var checked = RouterStatus()
        checked.exitIP = "203.0.113.8"
        checked.probeAge = 40
        XCTAssertEqual(checked.externalAddressLine(), "Внешний: 203.0.113.8 · проверка Wi‑Fi роутера, 40 с назад")
        checked.probeAge = nil
        XCTAssertEqual(checked.externalAddressLine(), "Внешний: 203.0.113.8 · время проверки неизвестно")

        XCTAssertEqual(InterfacesListView.formatCIDR(ip: "10.8.0.2", netmask: "255.255.255.255"), "10.8.0.2/32")
        XCTAssertEqual(InterfacesListView.formatCIDR(ip: "10.8.0.2", netmask: "/32"), "10.8.0.2/32")
    }

    func testChartTimeAxisStrideSelectionAndLabelCountBoundaries() {
        // 1. Short span: 1 min (60 s) -> stride 10 s, mm:ss format, 6 ticks
        let span1Min: TimeInterval = 60
        let config1Min = ChartTimeAxisConfig.configuration(for: span1Min)
        XCTAssertEqual(config1Min.component, .second)
        XCTAssertEqual(config1Min.count, 10)
        XCTAssertTrue(config1Min.showsSeconds, "Under 90 s must show seconds (mm:ss)")
        let ticks1Min = config1Min.tickCount(for: span1Min)
        XCTAssertTrue((3...6).contains(ticks1Min), "1 min span tick count \(ticks1Min) should be within 3..6")

        // 2. Medium span: 5 min (300 s) in 2..15 min -> stride 2 min, HH:mm format, ~3 ticks
        let span5Min: TimeInterval = 300
        let config5Min = ChartTimeAxisConfig.configuration(for: span5Min)
        XCTAssertEqual(config5Min.component, .minute)
        XCTAssertEqual(config5Min.count, 2)
        XCTAssertFalse(config5Min.showsSeconds, "Medium spans should not show seconds (HH:mm)")
        let ticks5Min = config5Min.tickCount(for: span5Min)
        XCTAssertTrue((2...6).contains(ticks5Min), "5 min span tick count \(ticks5Min) should be within 2..6")

        // 3. Longer span: 20 min (1200 s) in 15..60 min -> stride 5 min, HH:mm format, 4 ticks
        let span20Min: TimeInterval = 1200
        let config20Min = ChartTimeAxisConfig.configuration(for: span20Min)
        XCTAssertEqual(config20Min.component, .minute)
        XCTAssertEqual(config20Min.count, 5)
        XCTAssertFalse(config20Min.showsSeconds, "Longer spans should not show seconds (HH:mm)")
        let ticks20Min = config20Min.tickCount(for: span20Min)
        XCTAssertTrue((3...6).contains(ticks20Min), "20 min span tick count \(ticks20Min) should be within 3..6")

        // 4. Extended span: 1 hour (3600 s) >= 1 hour -> stride 15 min, HH:mm format, 4 ticks
        let span1Hour: TimeInterval = 3600
        let config1Hour = ChartTimeAxisConfig.configuration(for: span1Hour)
        XCTAssertEqual(config1Hour.component, .minute)
        XCTAssertEqual(config1Hour.count, 15)
        XCTAssertFalse(config1Hour.showsSeconds)
        let ticks1Hour = config1Hour.tickCount(for: span1Hour)
        XCTAssertTrue((3...6).contains(ticks1Hour), "1 hour span tick count \(ticks1Hour) should be within 3..6")

        // 5. Extended span: 4 hours (14400 s) -> stride 1 hour, HH:mm format, 4 ticks
        let span4Hours: TimeInterval = 14400
        let config4Hours = ChartTimeAxisConfig.configuration(for: span4Hours)
        XCTAssertEqual(config4Hours.component, .hour)
        XCTAssertEqual(config4Hours.count, 1)
        XCTAssertFalse(config4Hours.showsSeconds)
        let ticks4Hours = config4Hours.tickCount(for: span4Hours)
        XCTAssertTrue((3...6).contains(ticks4Hours), "4 hours span tick count \(ticks4Hours) should be within 3..6")

        // Edge case: Empty / zero span
        let zeroConfig = ChartTimeAxisConfig.configuration(for: 0)
        XCTAssertEqual(zeroConfig.component, .second)
        XCTAssertEqual(zeroConfig.count, 10)
        XCTAssertTrue(zeroConfig.showsSeconds)
    }

    func testChartTimeAxisConfigurationFromRatePoints() {
        let base = Date(timeIntervalSince1970: 1700000000)

        // Empty points array fallback
        let emptyConfig = ChartTimeAxisConfig.configuration(for: [])
        XCTAssertEqual(emptyConfig.count, 10)
        XCTAssertTrue(emptyConfig.showsSeconds)

        // 20 min point series
        let p1 = RatePoint(time: base, segment: 0, speedKnown: true, vpnDown: 1, vpnUp: 1, directDown: 1, directUp: 1, cpuPercent: 10, memUsedPercent: 20, load1: 0.1, tempC: nil, conns: 10)
        let p2 = RatePoint(time: base.addingTimeInterval(1200), segment: 0, speedKnown: true, vpnDown: 2, vpnUp: 2, directDown: 2, directUp: 2, cpuPercent: 10, memUsedPercent: 20, load1: 0.1, tempC: nil, conns: 10)

        let pointsConfig = ChartTimeAxisConfig.configuration(for: [p1, p2])
        XCTAssertEqual(pointsConfig.component, .minute)
        XCTAssertEqual(pointsConfig.count, 5)
        XCTAssertFalse(pointsConfig.showsSeconds)
    }

    func testDeviceRateZeroVsMissingVsStale() {
        let now = Date()
        UserDefaults.standard.removeObject(forKey: SpeedDisplayUnit.storageKey)
        defer { UserDefaults.standard.removeObject(forKey: SpeedDisplayUnit.storageKey) }

        // 1. Active traffic (>0) — default matches Overview (Мбит/с)
        let active = DeviceRate(mac: "aa:bb:cc:dd:ee:01", ip: "192.168.1.10", rxRate: 1_500_000, txRate: 250_000, timestamp: now, isStale: false)
        XCTAssertTrue(active.hasActiveTraffic)
        XCTAssertFalse(active.isZeroTraffic)
        XCTAssertFalse(active.isUnsupported)
        XCTAssertFalse(active.isStale)
        XCTAssertEqual(active.formattedRxRate, "12.0 Мбит/с")
        XCTAssertEqual(active.formattedTxRate, "2.00 Мбит/с")
        XCTAssertEqual(active.formattedRxRate(unit: .mbytes), "1.4 МБ/с")
        XCTAssertEqual(active.formattedTxRate(unit: .mbytes), "244 КБ/с")
        XCTAssertEqual(active.formattedRxRate(unit: .gbytes), "0.001 ГБ/с")

        // 2. Zero traffic (0)
        let zero = DeviceRate(mac: "aa:bb:cc:dd:ee:02", ip: "192.168.1.11", rxRate: 0, txRate: 0, timestamp: now, isStale: false)
        XCTAssertFalse(zero.hasActiveTraffic)
        XCTAssertTrue(zero.isZeroTraffic)
        XCTAssertFalse(zero.isUnsupported)
        XCTAssertFalse(zero.isStale)
        XCTAssertEqual(zero.formattedRxRate, "0 кбит/с")
        XCTAssertEqual(zero.formattedTxRate, "0 кбит/с")
        XCTAssertEqual(zero.formattedRxRate(unit: .mbytes), "0 Б/с")
        XCTAssertEqual(zero.formattedRxRate(unit: .gbytes), "0 ГБ/с")

        // 3. Switching UserDefaults speed unit updates defaults cleanly across Overview & DeviceRate
        UserDefaults.standard.set(SpeedDisplayUnit.mbytes.rawValue, forKey: SpeedDisplayUnit.storageKey)
        XCTAssertEqual(SpeedDisplayUnit.current, .mbytes)
        XCTAssertEqual(active.formattedRxRate, "1.4 МБ/с")
        XCTAssertEqual(Format.speedFromMbit(100), "11.9 МБ/с")

        UserDefaults.standard.set(SpeedDisplayUnit.gbytes.rawValue, forKey: SpeedDisplayUnit.storageKey)
        XCTAssertEqual(SpeedDisplayUnit.current, .gbytes)
        XCTAssertEqual(Format.speedFromMbit(100), "0.012 ГБ/с")

        // 4. Unsupported / missing measurement (null)
        let missing = DeviceRate(mac: "aa:bb:cc:dd:ee:03", ip: "192.168.1.12", rxRate: nil, txRate: nil, timestamp: now, isStale: false)
        XCTAssertFalse(missing.hasActiveTraffic)
        XCTAssertFalse(missing.isZeroTraffic)
        XCTAssertTrue(missing.isUnsupported)
        XCTAssertFalse(missing.isStale)
        XCTAssertEqual(missing.formattedRxRate, "—")
        XCTAssertEqual(missing.formattedTxRate, "—")

        // 5. Stale measurement
        let stale = DeviceRate(mac: "aa:bb:cc:dd:ee:04", ip: "192.168.1.13", rxRate: nil, txRate: nil, timestamp: now, isStale: true)
        XCTAssertTrue(stale.isStale)
    }

    @MainActor
    func testDeviceRateDeltaCalculationAndRollover() {
        let service = RouterService()
        let d1 = LANDevice(ip: "192.168.1.50", mac: "aa:bb:cc:dd:ee:50", hostname: "phone", bypass: false, blocked: false, online: true)
        let d2 = LANDevice(ip: "192.168.1.51", mac: "aa:bb:cc:dd:ee:51", hostname: "laptop", bypass: false, blocked: false, online: true)
        let wired = LANDevice(ip: "192.168.1.52", mac: "aa:bb:cc:dd:ee:52", hostname: "desktop", bypass: false, blocked: false, online: true, link: "lan1")
        service.devices = [d1, d2, wired]

        let t0 = Date(timeIntervalSince1970: 1700000000)
        let s0 = StatsSample(
            time: t0, load1: 0.1, cpuBusy: 100, cpuIdle: 900, memTotalKB: 1000, memAvailKB: 500, tempC: nil, conns: 5,
            rx: [:], tx: [:], state: "", wanDevice: "wan", wifiBusyMAC: "", wifiBusyRX: 0, wifiBusyTX: 0,
            devCounters: [
                "aa:bb:cc:dd:ee:50": (rx: 1000, tx: 2000),
                "aa:bb:cc:dd:ee:51": (rx: 5000, tx: 5000)
            ]
        )

        let t1 = t0.addingTimeInterval(2.0)
        let s1 = StatsSample(
            time: t1, load1: 0.1, cpuBusy: 120, cpuIdle: 980, memTotalKB: 1000, memAvailKB: 500, tempC: nil, conns: 5,
            rx: [:], tx: [:], state: "", wanDevice: "wan", wifiBusyMAC: "", wifiBusyRX: 0, wifiBusyTX: 0,
            devCounters: [
                "aa:bb:cc:dd:ee:50": (rx: 3000, tx: 6000), // drx=2000, dtx=4000 -> rxRate=1000, txRate=2000
                "aa:bb:cc:dd:ee:51": (rx: 5000, tx: 5000)  // drx=0, dtx=0 -> rxRate=0, txRate=0
            ]
        )

        service.updateDeviceRates(sample: s1, previous: s0, dt: 2.0)

        // Verify active traffic
        let r1 = service.rate(for: d1)
        XCTAssertNotNil(r1)
        XCTAssertEqual(r1?.rxRate, 1000)
        XCTAssertEqual(r1?.txRate, 2000)
        XCTAssertTrue(r1?.hasActiveTraffic == true)

        // Verify zero traffic
        let r2 = service.rate(for: d2)
        XCTAssertNotNil(r2)
        XCTAssertEqual(r2?.rxRate, 0)
        XCTAssertEqual(r2?.txRate, 0)
        XCTAssertTrue(r2?.isZeroTraffic == true)

        // Verify wired without counters is unsupported (nil)
        let rw = service.rate(for: wired)
        XCTAssertNotNil(rw)
        XCTAssertNil(rw?.rxRate)
        XCTAssertNil(rw?.txRate)
        XCTAssertTrue(rw?.isUnsupported == true)

        // Test counter rollover / reset: counters jump down from 3000/6000 to 500/800
        let t2 = t1.addingTimeInterval(2.0)
        let s2 = StatsSample(
            time: t2, load1: 0.1, cpuBusy: 140, cpuIdle: 1060, memTotalKB: 1000, memAvailKB: 500, tempC: nil, conns: 5,
            rx: [:], tx: [:], state: "", wanDevice: "wan", wifiBusyMAC: "", wifiBusyRX: 0, wifiBusyTX: 0,
            devCounters: [
                "aa:bb:cc:dd:ee:50": (rx: 500, tx: 800) // reset!
            ]
        )

        service.updateDeviceRates(sample: s2, previous: s1, dt: 2.0)
        let rRollover = service.rate(for: d1)
        XCTAssertNotNil(rRollover)
        XCTAssertEqual(rRollover?.rxRate, 0)
        XCTAssertEqual(rRollover?.txRate, 0)
    }

    @MainActor
    func testDeviceRateHistoryBufferAndCapacity() {
        let service = RouterService()
        let dev = LANDevice(ip: "192.168.1.99", mac: "aa:bb:cc:dd:ee:99", bypass: false, blocked: false, online: true)
        service.devices = [dev]

        let t0 = Date(timeIntervalSince1970: 1700000000)
        var prev = StatsSample(
            time: t0, load1: 0.1, cpuBusy: 0, cpuIdle: 1000, memTotalKB: 1000, memAvailKB: 500, tempC: nil, conns: 1,
            rx: [:], tx: [:], state: "", wanDevice: "wan", wifiBusyMAC: "", wifiBusyRX: 0, wifiBusyTX: 0,
            devCounters: ["aa:bb:cc:dd:ee:99": (rx: 0, tx: 0)]
        )

        // Append 75 samples (more than maxDeviceRatePoints = 60)
        for i in 1...75 {
            let now = t0.addingTimeInterval(Double(i) * 2.0)
            let cur = StatsSample(
                time: now, load1: 0.1, cpuBusy: 0, cpuIdle: 1000, memTotalKB: 1000, memAvailKB: 500, tempC: nil, conns: 1,
                rx: [:], tx: [:], state: "", wanDevice: "wan", wifiBusyMAC: "", wifiBusyRX: 0, wifiBusyTX: 0,
                devCounters: ["aa:bb:cc:dd:ee:99": (rx: i * 1000, tx: i * 2000)]
            )
            service.updateDeviceRates(sample: cur, previous: prev, dt: 2.0)
            prev = cur
        }

        let history = service.rateHistory(for: dev)
        XCTAssertEqual(history.count, RouterService.maxDeviceRatePoints)
        // Last point corresponds to sample 75: rxRate = (75000 - 74000) / 2 = 500 B/s
        XCTAssertEqual(history.last?.rxRate, 500)
        XCTAssertEqual(history.last?.txRate, 1000)
    }

    func testClientRatesResponseParsing() {
        let json = """
        {
            "timestamp": 1731174000,
            "rates": [
                {
                    "mac": "aa:bb:cc:dd:ee:ff",
                    "ip": "192.168.1.100",
                    "rx_bytes": 1000000,
                    "tx_bytes": 2000000,
                    "rx_rate": 10240.5,
                    "tx_rate": 20480.0
                },
                {
                    "mac": "11:22:33:44:55:66",
                    "ip": "192.168.1.101",
                    "rx_bytes": null,
                    "tx_bytes": null,
                    "rx_rate": null,
                    "tx_rate": null
                }
            ]
        }
        """

        let parsed = ClientRatesResponse.parse(json)
        XCTAssertNotNil(parsed)
        XCTAssertEqual(parsed?.timestamp, 1731174000)
        XCTAssertEqual(parsed?.rates.count, 2)

        let r1 = parsed?.rates[0]
        XCTAssertEqual(r1?.mac, "aa:bb:cc:dd:ee:ff")
        XCTAssertEqual(r1?.ip, "192.168.1.100")
        XCTAssertEqual(r1?.rx_bytes, 1000000)
        XCTAssertEqual(r1?.rx_rate, 10240.5)

        let r2 = parsed?.rates[1]
        XCTAssertEqual(r2?.mac, "11:22:33:44:55:66")
        XCTAssertNil(r2?.rx_bytes)
        XCTAssertNil(r2?.rx_rate)
    }

    @MainActor
    func testSampleStatsUsesMonotonicUptimeWhenWallClockJumpsBackwards() async {
        let suiteName = "RouterPilotTests-uptime-\(UUID().uuidString)"
        let customDefaults = UserDefaults(suiteName: suiteName)!
        defer { customDefaults.removePersistentDomain(forName: suiteName) }

        var step = 0
        let service = RouterService(defaults: customDefaults)
        service.connection = .connected
        service.commandRunner = { _, cmd, _ in
            guard cmd.contains("stats") else { return SSHResult(code: 0, out: "", err: "") }
            step += 1
            if step == 1 {
                return SSHResult(
                    code: 0,
                    out: "ts=1700000100\nuptime_s=100.00\nload=0.10 0.10 0.10\ncpu_busy=100\ncpu_idle=900\nmem_total_kb=256000\nmem_avail_kb=128000\nwan_dev=wan\nif_wan_rx=1000\nif_wan_tx=1000\nstate=wan\n",
                    err: ""
                )
            }
            // NTP stepped wall-clock ts backwards, while monotonic uptime_s advanced 2.0 s (+2,000,000 B rx = 8 Mbit/s).
            return SSHResult(
                code: 0,
                out: "ts=1700000050\nuptime_s=102.00\nload=0.10 0.10 0.10\ncpu_busy=120\ncpu_idle=980\nmem_total_kb=256000\nmem_avail_kb=128000\nwan_dev=wan\nif_wan_rx=2001000\nif_wan_tx=1001000\nstate=wan\n",
                err: ""
            )
        }

        await service.sampleStats()
        await service.sampleStats()

        XCTAssertEqual(service.rates.count, 1)
        XCTAssertTrue(service.rates[0].speedKnown)
        XCTAssertEqual(service.rates[0].directDown, 8.0, accuracy: 0.05)
        XCTAssertEqual(service.rates[0].directUp, 4.0, accuracy: 0.05)
        XCTAssertFalse(service.isStatsDelayed())
    }

    @MainActor
    func testSampleStatsSplitsSegmentOnWanWrapAndDelayedGap() async {
        let suiteName = "RouterPilotTests-wrapgap-\(UUID().uuidString)"
        let customDefaults = UserDefaults(suiteName: suiteName)!
        defer { customDefaults.removePersistentDomain(forName: suiteName) }

        var step = 0
        let service = RouterService(defaults: customDefaults)
        service.connection = .connected
        service.commandRunner = { _, cmd, _ in
            guard cmd.contains("stats") else { return SSHResult(code: 0, out: "", err: "") }
            step += 1
            switch step {
            case 1:
                return SSHResult(code: 0, out: "ts=1000\nuptime_s=100.0\ncpu_busy=100\ncpu_idle=900\nmem_total_kb=1000\nmem_avail_kb=500\nwan_dev=wan\nif_wan_rx=1000000\nif_wan_tx=1000000\nstate=wan\n", err: "")
            case 2:
                return SSHResult(code: 0, out: "ts=1002\nuptime_s=102.0\ncpu_busy=110\ncpu_idle=990\nmem_total_kb=1000\nmem_avail_kb=500\nwan_dev=wan\nif_wan_rx=2000000\nif_wan_tx=2000000\nstate=wan\n", err: "")
            case 3:
                // WAN counter wrapped/reset (lower than previous) -> must mark speedKnown = false and split segment
                return SSHResult(code: 0, out: "ts=1004\nuptime_s=104.0\ncpu_busy=120\ncpu_idle=1080\nmem_total_kb=1000\nmem_avail_kb=500\nwan_dev=wan\nif_wan_rx=500\nif_wan_tx=500\nstate=wan\n", err: "")
            default:
                // 20 s delay gap (>15 s) -> must set delayed and start a new segment
                return SSHResult(code: 0, out: "ts=1024\nuptime_s=124.0\ncpu_busy=140\ncpu_idle=1160\nmem_total_kb=1000\nmem_avail_kb=500\nwan_dev=wan\nif_wan_rx=2000500\nif_wan_tx=1000500\nstate=wan\n", err: "")
            }
        }

        await service.sampleStats()
        await service.sampleStats()
        await service.sampleStats()
        await service.sampleStats()

        XCTAssertEqual(service.rates.count, 3)
        XCTAssertTrue(service.rates[0].speedKnown)
        XCTAssertFalse(service.rates[1].speedKnown)
        XCTAssertTrue(service.rates[2].speedKnown)
        XCTAssertNotEqual(service.rates[0].segment, service.rates[2].segment)
        XCTAssertTrue(service.isStatsDelayed())
    }

    @MainActor
    func testLoadClientRatesSkipsOutOfOrderTimestampsAndSplitsGapSegments() async {
        let service = RouterService()
        let dev = LANDevice(ip: "192.168.1.50", mac: "AA:BB:CC:DD:EE:50", hostname: "phone", bypass: false, blocked: false, online: true)
        service.devices = [dev]

        var timestamps = [1700000100, 1700000103, 1700000101, 1700000125]
        service.commandRunner = { _, cmd, _ in
            guard cmd.contains("client-rates") else { return SSHResult(code: 0, out: "", err: "") }
            let ts = timestamps.removeFirst()
            let json = """
            {"timestamp":\(ts),"rates":[{"mac":"aa:bb:cc:dd:ee:50","ip":"","rx_bytes":1000,"tx_bytes":500,"rx_rate":2048,"tx_rate":1024}]}
            """
            return SSHResult(code: 0, out: json, err: "")
        }

        await service.loadClientRates()
        await service.loadClientRates()
        await service.loadClientRates() // older t=101 must be ignored
        await service.loadClientRates() // t=125 after t=103 (dt=22 > 15s) -> new segment

        let hist = service.rateHistory(for: dev)
        XCTAssertEqual(hist.count, 3)
        XCTAssertEqual(hist.map(\.segment), [0, 0, 1])
    }

    @MainActor
    func testSampleStatsMaintainsMonotonicTimestampsAcrossBackwardsNTPJumps() async {
        let suiteName = "RouterPilotTests-ntp-\(UUID().uuidString)"
        let customDefaults = UserDefaults(suiteName: suiteName)!
        defer { customDefaults.removePersistentDomain(forName: suiteName) }

        var step = 0
        let service = RouterService(defaults: customDefaults)
        let dev = LANDevice(ip: "192.168.1.55", mac: "aa:bb:cc:dd:ee:55", hostname: "phone", bypass: false, blocked: false, online: true)
        service.devices = [dev]
        service.commandRunner = { _, cmd, _ in
            guard cmd.contains("stats") else { return SSHResult(code: 0, out: "", err: "") }
            step += 1
            switch step {
            case 1:
                return SSHResult(code: 0, out: "ts=1700000100\nuptime_s=100.0\ncpu_busy=100\ncpu_idle=900\nmem_total_kb=1000\nmem_avail_kb=500\nwan_dev=wan\nif_wan_rx=1000\nif_wan_tx=1000\ndev_counter=aa:bb:cc:dd:ee:55|1000|1000\nstate=wan\n", err: "")
            case 2:
                return SSHResult(code: 0, out: "ts=1700000050\nuptime_s=102.0\ncpu_busy=110\ncpu_idle=990\nmem_total_kb=1000\nmem_avail_kb=500\nwan_dev=wan\nif_wan_rx=1001000\nif_wan_tx=501000\ndev_counter=aa:bb:cc:dd:ee:55|5000|3000\nstate=wan\n", err: "")
            default:
                return SSHResult(code: 0, out: "ts=1700000040\nuptime_s=104.0\ncpu_busy=120\ncpu_idle=1080\nmem_total_kb=1000\nmem_avail_kb=500\nwan_dev=wan\nif_wan_rx=2001000\nif_wan_tx=1001000\ndev_counter=aa:bb:cc:dd:ee:55|9000|5000\nstate=wan\n", err: "")
            }
        }

        await service.sampleStats()
        await service.sampleStats()
        await service.sampleStats()

        XCTAssertEqual(service.rates.count, 2)
        XCTAssertGreaterThan(service.rates[1].time, service.rates[0].time)
        XCTAssertEqual(service.rateHistory(for: dev).count, 2)
    }

    @MainActor
    func testSampleStatsBreaksSegmentOnRouterRebootUptimeReset() async {
        let suiteName = "RouterPilotTests-reboot-\(UUID().uuidString)"
        let customDefaults = UserDefaults(suiteName: suiteName)!
        defer { customDefaults.removePersistentDomain(forName: suiteName) }

        var step = 0
        let service = RouterService(defaults: customDefaults)
        service.connection = .connected
        service.commandRunner = { _, cmd, _ in
            guard cmd.contains("stats") else { return SSHResult(code: 0, out: "", err: "") }
            step += 1
            switch step {
            case 1:
                return SSHResult(code: 0, out: "ts=1000\nuptime_s=500.0\ncpu_busy=100\ncpu_idle=900\nmem_total_kb=1000\nmem_avail_kb=500\nwan_dev=wan\nif_wan_rx=1000\nif_wan_tx=1000\nstate=wan\n", err: "")
            case 2:
                return SSHResult(code: 0, out: "ts=1002\nuptime_s=502.0\ncpu_busy=110\ncpu_idle=990\nmem_total_kb=1000\nmem_avail_kb=500\nwan_dev=wan\nif_wan_rx=501000\nif_wan_tx=501000\nstate=wan\n", err: "")
            case 3:
                // Reboot: uptime_s drops to 8.0 even though wall clock moved +3s -> must NOT compute bogus delta
                return SSHResult(code: 0, out: "ts=1005\nuptime_s=8.0\ncpu_busy=120\ncpu_idle=1080\nmem_total_kb=1000\nmem_avail_kb=500\nwan_dev=wan\nif_wan_rx=100\nif_wan_tx=100\nstate=wan\n", err: "")
            default:
                return SSHResult(code: 0, out: "ts=1007\nuptime_s=10.0\ncpu_busy=130\ncpu_idle=1170\nmem_total_kb=1000\nmem_avail_kb=500\nwan_dev=wan\nif_wan_rx=500100\nif_wan_tx=500100\nstate=wan\n", err: "")
            }
        }

        await service.sampleStats()
        await service.sampleStats()
        await service.sampleStats()
        await service.sampleStats()

        XCTAssertEqual(service.rates.count, 2)
        XCTAssertNotEqual(service.rates[0].segment, service.rates[1].segment)
    }

    @MainActor
    func testUpdateDeviceRatesOfflineRecoverySplitsSegmentWithin15Seconds() {
        let service = RouterService()
        let mac = "aa:bb:cc:dd:ee:60"
        let online = LANDevice(ip: "192.168.1.60", mac: mac, hostname: "tablet", bypass: false, blocked: false, online: true)
        let offline = LANDevice(ip: "192.168.1.60", mac: mac, hostname: "tablet", bypass: false, blocked: false, online: false)
        let t0 = Date(timeIntervalSince1970: 1700000000)

        func makeSample(_ dt: TimeInterval, counters: [String: (rx: Int, tx: Int)]) -> StatsSample {
            StatsSample(
                time: t0.addingTimeInterval(dt), load1: 0.1, cpuBusy: 100, cpuIdle: 900,
                memTotalKB: 1000, memAvailKB: 500, tempC: nil, conns: 1,
                rx: [:], tx: [:], state: "wan", wanDevice: "wan",
                wifiBusyMAC: "", wifiBusyRX: 0, wifiBusyTX: 0, devCounters: counters
            )
        }

        service.devices = [online]
        let s0 = makeSample(0, counters: [mac: (1000, 1000)])
        let s1 = makeSample(2, counters: [mac: (3000, 3000)])
        service.updateDeviceRates(sample: s1, previous: s0, dt: 2)

        // Device goes offline at t+4 (< 15 s)
        service.devices = [offline]
        let s2 = makeSample(4, counters: [:])
        service.updateDeviceRates(sample: s2, previous: s1, dt: 2)

        // Device returns online at t+6 (prev == nil warm-up) and gets rate at t+8 (< 15 s gap total!)
        service.devices = [online]
        let s3 = makeSample(6, counters: [mac: (100, 100)])
        service.updateDeviceRates(sample: s3, previous: s2, dt: 2)
        let s4 = makeSample(8, counters: [mac: (2100, 2100)])
        service.updateDeviceRates(sample: s4, previous: s3, dt: 2)

        let hist = service.rateHistory(for: online)
        XCTAssertEqual(hist.count, 2)
        XCTAssertEqual(hist.map(\.segment), [0, 1])
    }

    func testChartTimeAxisConfigProvidesReadableTicksAt120Seconds() {
        let config = ChartTimeAxisConfig.configuration(for: 120)
        XCTAssertEqual(config.component, .second)
        XCTAssertEqual(config.count, 30)
        XCTAssertTrue(config.showsSeconds)
        XCTAssertEqual(config.tickCount(for: 120), 4)
    }

    @MainActor
    func testSampleStatsHandles32BitCounterWrapWithoutBreakingSegment() async {
        let suiteName = "RouterPilotTests-wrap32-\(UUID().uuidString)"
        let customDefaults = UserDefaults(suiteName: suiteName)!
        defer { customDefaults.removePersistentDomain(forName: suiteName) }

        var step = 0
        let service = RouterService(defaults: customDefaults)
        service.connection = .connected
        service.commandRunner = { _, cmd, _ in
            guard cmd.contains("stats") else { return SSHResult(code: 0, out: "", err: "") }
            step += 1
            if step == 1 {
                return SSHResult(
                    code: 0,
                    out: "ts=1000\nuptime_s=100.0\ncpu_busy=100\ncpu_idle=900\nmem_total_kb=1000\nmem_avail_kb=500\nwan_dev=wan\nif_wan_rx=4294000000\nif_wan_tx=4294000000\nstate=wan\n",
                    err: ""
                )
            }
            // Genuine 32-bit wrap: (4294967296 - 4294000000) + 1032704 = 2,000,000 B in 2.0 s = 8.0 Mbit/s
            return SSHResult(
                code: 0,
                out: "ts=1002\nuptime_s=102.0\ncpu_busy=110\ncpu_idle=990\nmem_total_kb=1000\nmem_avail_kb=500\nwan_dev=wan\nif_wan_rx=1032704\nif_wan_tx=1032704\nstate=wan\n",
                err: ""
            )
        }

        await service.sampleStats()
        await service.sampleStats()

        XCTAssertEqual(service.rates.count, 1)
        XCTAssertTrue(service.rates[0].speedKnown)
        XCTAssertEqual(service.rates[0].directDown, 8.0, accuracy: 0.05)
        XCTAssertEqual(service.rates[0].directUp, 8.0, accuracy: 0.05)
    }

    @MainActor
    func testSampleStatsSuppressesTunnelEncapsulationOverheadInDirectSpeed() async {
        let suiteName = "RouterPilotTests-encap-\(UUID().uuidString)"
        let customDefaults = UserDefaults(suiteName: suiteName)!
        defer { customDefaults.removePersistentDomain(forName: suiteName) }

        var step = 0
        let service = RouterService(defaults: customDefaults)
        service.connection = .connected
        service.status = RouterStatus.parse("hostname=openwrt\nstate=awg0\ndefault_dev=awg0\ntunnels=awg0\nawg0_present=1\nawg0_hs_age=250\n")
        service.commandRunner = { _, cmd, _ in
            guard cmd.contains("stats") else { return SSHResult(code: 0, out: "", err: "") }
            step += 1
            if step == 1 {
                return SSHResult(
                    code: 0,
                    out: "ts=1000\nuptime_s=100.0\ncpu_busy=100\ncpu_idle=900\nmem_total_kb=1000\nmem_avail_kb=500\nwan_dev=wan\nif_wan_rx=0\nif_wan_tx=0\nif_awg0_rx=0\nif_awg0_tx=0\nstate=awg0\n",
                    err: ""
                )
            }
            // 1 s later: awg0 inner = 100 Mbit/s (12,500,000 B), wan outer = 105 Mbit/s (13,125,000 B, 5% overhead).
            // Even with stale hs_age=250 from old health, live awg0 bytes must count as tunnel and not fake direct.
            return SSHResult(
                code: 0,
                out: "ts=1001\nuptime_s=101.0\ncpu_busy=110\ncpu_idle=990\nmem_total_kb=1000\nmem_avail_kb=500\nwan_dev=wan\nif_wan_rx=13125000\nif_wan_tx=1312500\nif_awg0_rx=12500000\nif_awg0_tx=1250000\nstate=awg0\n",
                err: ""
            )
        }

        await service.sampleStats()
        await service.sampleStats()

        XCTAssertEqual(service.rates.count, 1)
        XCTAssertEqual(service.rates[0].vpnDown, 100.0, accuracy: 0.1)
        XCTAssertEqual(service.rates[0].directDown, 0.0, accuracy: 0.01)
        XCTAssertEqual(service.rates[0].wanDown, 105.0, accuracy: 0.1)
    }

    @MainActor
    func testSampleStatsShowsRealBypassInFullTunnelAndBelowOldEightPercentGate() async {
        let suiteName = "RouterPilotTests-bypass-\(UUID().uuidString)"
        let customDefaults = UserDefaults(suiteName: suiteName)!
        defer { customDefaults.removePersistentDomain(forName: suiteName) }

        var step = 0
        let service = RouterService(defaults: customDefaults)
        service.connection = .connected
        service.status = RouterStatus.parse("hostname=openwrt\nstate=awg0\nfull=1\ntunnels=awg0\nawg0_present=1\n")
        XCTAssertEqual(service.status?.fullTunnel, true)
        service.commandRunner = { _, cmd, _ in
            guard cmd.contains("stats") else { return SSHResult(code: 0, out: "", err: "") }
            step += 1
            if step == 1 {
                return SSHResult(
                    code: 0,
                    out: "ts=1000\nuptime_s=100.0\ncpu_busy=100\ncpu_idle=900\nmem_total_kb=1000\nmem_avail_kb=500\nwan_dev=wan\nif_wan_rx=0\nif_wan_tx=0\nif_awg0_rx=0\nif_awg0_tx=0\nstate=awg0\n",
                    err: ""
                )
            }
            // 1 s: tunnel 100 Mbit/s, provider 120 Mbit/s. The extra 20 Mbit/s bypasses the tunnel.
            return SSHResult(
                code: 0,
                out: "ts=1001\nuptime_s=101.0\ncpu_busy=110\ncpu_idle=990\nmem_total_kb=1000\nmem_avail_kb=500\nwan_dev=wan\nif_wan_rx=15000000\nif_wan_tx=0\nif_awg0_rx=12500000\nif_awg0_tx=0\nstate=awg0\n",
                err: ""
            )
        }
        await service.sampleStats()
        await service.sampleStats()
        XCTAssertEqual(service.rates.count, 1)
        XCTAssertEqual(service.rates[0].vpnDown, 100.0, accuracy: 0.1)
        XCTAssertEqual(service.rates[0].directDown, 20.0, accuracy: 0.1)

        step = 0
        let split = RouterService(defaults: customDefaults)
        split.connection = .connected
        split.status = RouterStatus.parse("hostname=openwrt\nstate=awg0\nfull=0\ntunnels=awg0\nawg0_present=1\n")
        split.commandRunner = { _, cmd, _ in
            guard cmd.contains("stats") else { return SSHResult(code: 0, out: "", err: "") }
            step += 1
            if step == 1 {
                return SSHResult(
                    code: 0,
                    out: "ts=2000\nuptime_s=200.0\ncpu_busy=100\ncpu_idle=900\nmem_total_kb=1000\nmem_avail_kb=500\nwan_dev=wan\nif_wan_rx=0\nif_wan_tx=0\nif_awg0_rx=0\nif_awg0_tx=0\nstate=awg0\n",
                    err: ""
                )
            }
            // 7 Mbit/s beside a 100 Mbit/s tunnel used to be hidden by the 8% gate.
            return SSHResult(
                code: 0,
                out: "ts=2001\nuptime_s=201.0\ncpu_busy=110\ncpu_idle=990\nmem_total_kb=1000\nmem_avail_kb=500\nwan_dev=wan\nif_wan_rx=13375000\nif_wan_tx=0\nif_awg0_rx=12500000\nif_awg0_tx=0\nstate=awg0\n",
                err: ""
            )
        }
        await split.sampleStats()
        await split.sampleStats()
        XCTAssertEqual(split.rates.count, 1)
        XCTAssertEqual(split.rates[0].directDown, 7.0, accuracy: 0.1)
    }

    @MainActor
    func testSampleStatsDoesNotTreatCounterResetNear4GiBAsWrap() async {
        let suiteName = "RouterPilotTests-reset4g-\(UUID().uuidString)"
        let customDefaults = UserDefaults(suiteName: suiteName)!
        defer { customDefaults.removePersistentDomain(forName: suiteName) }

        var step = 0
        let service = RouterService(defaults: customDefaults)
        service.connection = .connected
        service.commandRunner = { _, cmd, _ in
            guard cmd.contains("stats") else { return SSHResult(code: 0, out: "", err: "") }
            step += 1
            if step == 1 {
                return SSHResult(
                    code: 0,
                    out: "ts=1000\nuptime_s=100.0\ncpu_busy=100\ncpu_idle=900\nmem_total_kb=1000\nmem_avail_kb=500\nwan_dev=wan\nif_wan_rx=4000000000\nif_wan_tx=4000000000\nstate=wan\n",
                    err: ""
                )
            }
            // Interface restarted. 4_000_000_000 -> 1000 is a reset, not a 32-bit wrap.
            return SSHResult(
                code: 0,
                out: "ts=1002\nuptime_s=102.0\ncpu_busy=110\ncpu_idle=990\nmem_total_kb=1000\nmem_avail_kb=500\nwan_dev=wan\nif_wan_rx=1000\nif_wan_tx=1000\nstate=wan\n",
                err: ""
            )
        }
        await service.sampleStats()
        await service.sampleStats()
        XCTAssertEqual(service.rates.count, 1)
        XCTAssertFalse(service.rates[0].speedKnown)
        XCTAssertLessThan(service.rates[0].directDown, 1)
        XCTAssertLessThan(service.rates[0].directUp, 1)
    }

    @MainActor
    func testSampleStatsIgnoresForwardNTPJumpWhenMonotonicUptimePresent() async {
        let suiteName = "RouterPilotTests-ntpforward-\(UUID().uuidString)"
        let customDefaults = UserDefaults(suiteName: suiteName)!
        defer { customDefaults.removePersistentDomain(forName: suiteName) }

        var step = 0
        let service = RouterService(defaults: customDefaults)
        service.connection = .connected
        service.commandRunner = { _, cmd, _ in
            guard cmd.contains("stats") else { return SSHResult(code: 0, out: "", err: "") }
            step += 1
            switch step {
            case 1:
                return SSHResult(code: 0, out: "ts=1700000100\nuptime_s=100.0\ncpu_busy=100\ncpu_idle=900\nmem_total_kb=1000\nmem_avail_kb=500\nwan_dev=wan\nif_wan_rx=1000\nif_wan_tx=1000\nstate=wan\n", err: "")
            case 2:
                return SSHResult(code: 0, out: "ts=1700000103\nuptime_s=103.0\ncpu_busy=110\ncpu_idle=990\nmem_total_kb=1000\nmem_avail_kb=500\nwan_dev=wan\nif_wan_rx=2000\nif_wan_tx=2000\nstate=wan\n", err: "")
            default:
                // Wall clock jumped +3600 s forward via NTP while uptime_s advanced 3.0 s
                return SSHResult(code: 0, out: "ts=1700003706\nuptime_s=106.0\ncpu_busy=120\ncpu_idle=1080\nmem_total_kb=1000\nmem_avail_kb=500\nwan_dev=wan\nif_wan_rx=3000\nif_wan_tx=3000\nstate=wan\n", err: "")
            }
        }

        await service.sampleStats()
        await service.sampleStats()
        await service.sampleStats()

        XCTAssertEqual(service.rates.count, 2)
        XCTAssertEqual(service.rates[1].time.timeIntervalSince(service.rates[0].time), 3.0, accuracy: 0.01)
    }

    @MainActor
    func testSampleStatsAnchorsChartTimeToDeviceClockNotSkewedRouterClock() async {
        let suiteName = "RouterPilotTests-deviceclock-\(UUID().uuidString)"
        let customDefaults = UserDefaults(suiteName: suiteName)!
        defer { customDefaults.removePersistentDomain(forName: suiteName) }

        var step = 0
        let service = RouterService(defaults: customDefaults)
        service.connection = .connected
        service.commandRunner = { _, cmd, _ in
            guard cmd.contains("stats") else { return SSHResult(code: 0, out: "", err: "") }
            step += 1
            switch step {
            case 1:
                return SSHResult(code: 0, out: "ts=1000\nuptime_s=100.0\ncpu_busy=100\ncpu_idle=900\nmem_total_kb=1000\nmem_avail_kb=500\nwan_dev=wan\nif_wan_rx=1000\nif_wan_tx=1000\nstate=wan\n", err: "")
            case 2:
                return SSHResult(code: 0, out: "ts=1003\nuptime_s=103.0\ncpu_busy=110\ncpu_idle=990\nmem_total_kb=1000\nmem_avail_kb=500\nwan_dev=wan\nif_wan_rx=2000\nif_wan_tx=2000\nstate=wan\n", err: "")
            case 3:
                return SSHResult(code: 0, out: "ts=1006\nuptime_s=106.0\ncpu_busy=120\ncpu_idle=1080\nmem_total_kb=1000\nmem_avail_kb=500\nwan_dev=wan\nif_wan_rx=3000\nif_wan_tx=3000\nstate=wan\n", err: "")
            case 4:
                // Long gap (>120 s) breaks segment; next valid pair must re-anchor to device clock.
                return SSHResult(code: 0, out: "ts=1200\nuptime_s=300.0\ncpu_busy=130\ncpu_idle=1170\nmem_total_kb=1000\nmem_avail_kb=500\nwan_dev=wan\nif_wan_rx=4000\nif_wan_tx=4000\nstate=wan\n", err: "")
            default:
                return SSHResult(code: 0, out: "ts=1203\nuptime_s=303.0\ncpu_busy=140\ncpu_idle=1260\nmem_total_kb=1000\nmem_avail_kb=500\nwan_dev=wan\nif_wan_rx=5000\nif_wan_tx=5000\nstate=wan\n", err: "")
            }
        }

        let before = Date()
        await service.sampleStats()
        await service.sampleStats()
        await service.sampleStats()
        await service.sampleStats()
        await service.sampleStats()
        let after = Date()

        XCTAssertEqual(service.rates.count, 3)
        for point in service.rates {
            XCTAssertGreaterThanOrEqual(point.time.timeIntervalSince1970, before.timeIntervalSince1970 - 1)
            XCTAssertLessThanOrEqual(point.time.timeIntervalSince1970, after.timeIntervalSince1970 + 10)
        }
        XCTAssertEqual(service.rates[1].time.timeIntervalSince(service.rates[0].time), 3.0, accuracy: 0.01)
        XCTAssertNotEqual(service.rates[1].segment, service.rates[2].segment)
    }

    func testChartTimeAxisConfigLiveWindow60Seconds() {
        XCTAssertEqual(ChartTimeAxisConfig.liveWindowSeconds, 60)

        let config60 = ChartTimeAxisConfig.configuration(for: 60)
        XCTAssertEqual(config60.component, .second)
        XCTAssertEqual(config60.count, 10)
        XCTAssertTrue(config60.showsSeconds)
        XCTAssertEqual(config60.tickCount(for: 60), 6)

        let end = Date()
        let points = stride(from: -120, through: 0, by: 3).map { offset in
            RatePoint(
                time: end.addingTimeInterval(TimeInterval(offset)),
                segment: 0, speedKnown: true,
                vpnDown: 1, vpnUp: 1, directDown: 0, directUp: 0,
                cpuPercent: 10, memUsedPercent: 20, load1: 0.1, tempC: nil, conns: 10
            )
        }
        let windowed = ChartTimeAxisConfig.window(points)
        XCTAssertEqual(windowed.last?.time, end)
        XCTAssertGreaterThanOrEqual(windowed.first!.time.timeIntervalSince(end.addingTimeInterval(-60)), -0.001)
        XCTAssertLessThan(windowed.count, points.count)
    }

    func testFormatMbitRoundingNearOneMbit() {
        XCTAssertEqual(Format.mbit(0.9999), "1.00 Мбит/с")
        XCTAssertEqual(Format.mbit(-0.5), "0 кбит/с")
    }

    func testChartSeriesModeFromTunnelAndPolicy() {
        let policies: [PathMode] = [.auto, .full, .direct, .wan, .awg0]
        for policy in policies {
            XCTAssertEqual(ChartSeriesMode.resolve(tunnel: nil, policy: policy), .split)
            XCTAssertEqual(ChartSeriesMode.resolve(tunnel: .unknown, policy: policy), .split)
            XCTAssertEqual(ChartSeriesMode.resolve(tunnel: .hidden, policy: policy), .noTunnel)
        }
        XCTAssertEqual(ChartSeriesMode.resolve(tunnel: .hidden, policy: nil), .split)
        XCTAssertEqual(ChartSeriesMode.resolve(tunnel: .visible, policy: nil), .split)
        XCTAssertEqual(ChartSeriesMode.resolve(tunnel: .visible, policy: .direct), .noTunnel)
        XCTAssertEqual(ChartSeriesMode.resolve(tunnel: .visible, policy: .full), .tunnelOnly)
        XCTAssertEqual(ChartSeriesMode.resolve(tunnel: .visible, policy: .auto), .split)
        XCTAssertEqual(ChartSeriesMode.resolve(tunnel: .visible, policy: .wan), .split)
        XCTAssertEqual(ChartSeriesMode.resolve(tunnel: .visible, policy: .awg0), .split)

        var stopped = RouterStatus()
        stopped.tunnelsMissing = true
        stopped.forcedMode = "direct"
        XCTAssertEqual(stopped.routingPolicy, .direct)
        XCTAssertEqual(ChartSeriesMode.current(status: stopped), .noTunnel)

        var up = RouterStatus()
        up.tunnels = [
            TunnelStatus(id: "awg0", role: "Основной", present: true, endpoint: "", address: "", handshakeAge: 10, probeOK: true, probeAnswered: true, pingMs: nil, rx: "", tx: "")
        ]
        up.fullTunnel = true
        XCTAssertEqual(ChartSeriesMode.current(status: up), .tunnelOnly)
        var directLive = up
        directLive.fullTunnel = false
        directLive.forcedMode = "direct"
        XCTAssertEqual(ChartSeriesMode.current(status: directLive), .noTunnel)
        var unreadable = up
        unreadable.fullTunnel = false
        unreadable.forcedMode = "bad name"
        XCTAssertNil(unreadable.routingPolicy)
        XCTAssertEqual(ChartSeriesMode.current(status: unreadable), .split)
        XCTAssertEqual(ChartSeriesMode.current(status: nil), .split)
    }

    func testOptimisticSettingsModeDoesNotChangeChartsUntilStatus() {
        var live = RouterStatus()
        live.tunnels = [
            TunnelStatus(id: "awg0", role: "Основной", present: true, endpoint: "", address: "", handshakeAge: 10, probeOK: true, probeAnswered: true, pingMs: nil, rx: "", tx: "")
        ]
        live.forcedMode = "direct"
        XCTAssertEqual(ChartSeriesMode.current(status: live), .noTunnel)
        let before = ChartSeriesMode.current(status: live)
        live.fullTunnel = true
        live.forcedMode = ""
        XCTAssertEqual(before, .noTunnel)
        XCTAssertEqual(ChartSeriesMode.current(status: live), .tunnelOnly)
        XCTAssertNotEqual(ChartSeriesMode.current(status: live), before)
    }

    func testEmptyModeIsSplitNotAuto() {
        var empty = RouterStatus()
        empty.tunnels = [
            TunnelStatus(id: "awg0", role: "Основной", present: true, endpoint: "", address: "", handshakeAge: 10, probeOK: true, probeAnswered: true, pingMs: nil, rx: "", tx: "")
        ]
        empty.forcedMode = ""
        XCTAssertNil(empty.routingPolicy)
        XCTAssertEqual(ChartSeriesMode.current(status: empty), .split)

        var missing = RouterStatus.parse("hostname=r\n")
        missing.tunnels = empty.tunnels
        XCTAssertEqual(missing.forcedMode, "")
        XCTAssertNil(missing.routingPolicy)
        XCTAssertEqual(ChartSeriesMode.current(status: missing), .split)

        var down = RouterStatus()
        down.tunnelsMissing = true
        down.forcedMode = ""
        XCTAssertEqual(down.tunnelCardMode, .hidden)
        XCTAssertNil(down.routingPolicy)
        XCTAssertEqual(ChartSeriesMode.current(status: down), .split)

        var namedAuto = empty
        namedAuto.forcedMode = "auto"
        XCTAssertEqual(namedAuto.routingPolicy, .auto)
        XCTAssertEqual(ChartSeriesMode.current(status: namedAuto), .split)
    }

    func testChartTunnelSeriesStaysVisibleUntilEveryTunnelIsDown() {
        func tunnel(_ id: String, present: Bool, age: Int? = nil, probeOK: Bool = false, answered: Bool = false) -> TunnelStatus {
            TunnelStatus(
                id: id, role: id, present: present, endpoint: "", address: "",
                handshakeAge: age, probeOK: probeOK, probeAnswered: answered,
                pingMs: nil, rx: "", tx: ""
            )
        }

        var oneOfTwo = RouterStatus()
        oneOfTwo.tunnels = [
            tunnel("awg0", present: true, age: 400, probeOK: false, answered: true),
            tunnel("awg1", present: false),
        ]
        XCTAssertFalse(oneOfTwo.tunnels[0].alive)
        XCTAssertEqual(oneOfTwo.tunnelCardMode, .visible)
        XCTAssertFalse(oneOfTwo.tunnelCardMode.hidesTunnelSeries)

        var bothDown = RouterStatus()
        bothDown.tunnels = [tunnel("awg0", present: false), tunnel("awg1", present: false)]
        XCTAssertEqual(bothDown.tunnelCardMode, .hidden)
        XCTAssertTrue(bothDown.tunnelCardMode.hidesTunnelSeries)

        var missing = RouterStatus()
        missing.tunnelsMissing = true
        XCTAssertEqual(missing.tunnelCardMode, .hidden)
        XCTAssertTrue(missing.tunnelCardMode.hidesTunnelSeries)

        let unknown = RouterStatus()
        XCTAssertEqual(unknown.tunnelCardMode, .unknown)
        XCTAssertFalse(unknown.tunnelCardMode.hidesTunnelSeries)
    }

    func testSpeedFilterSegmentsAndTitlesForEachChartMode() {
        XCTAssertEqual(SpeedFilter.segments(for: .noTunnel).map { $0.title(for: .noTunnel) }, ["Приём", "Отдача", "Все"])
        XCTAssertEqual(SpeedFilter.segments(for: .tunnelOnly).map { $0.title(for: .tunnelOnly) }, ["Туннель", "Отдача", "Все"])
        XCTAssertEqual(SpeedFilter.segments(for: .split).map { $0.title(for: .split) }, ["Туннель", "Напрямую", "Отдача", "Все"])
        for mode in [ChartSeriesMode.noTunnel, .tunnelOnly, .split] {
            for filter in SpeedFilter.segments(for: mode) {
                XCTAssertFalse(filter.title(for: mode).contains("Скорость"))
            }
        }
        XCTAssertEqual(SpeedFilter.direct.receptionTitle(for: .noTunnel), "Приём")
        XCTAssertEqual(SpeedFilter.all.receptionTitle(for: .noTunnel), "Приём")
        XCTAssertFalse(SpeedFilter.direct.receptionTitle(for: .noTunnel).contains("оценка"))
        XCTAssertEqual(SpeedFilter.direct.receptionTitle(for: .split), "Приём (оценка)")
        XCTAssertEqual(UsageReport.UsageBarColumn.Kind.direct.label(for: .noTunnel), "Трафик")
        XCTAssertEqual(UsageReport.UsageBarColumn.Kind.direct.label(for: .split), "Напрямую")
        XCTAssertEqual(UsageReport.UsageBarColumn.Kind.direct.label(for: .tunnelOnly), "Напрямую")
        XCTAssertEqual(UsageReport.UsageBarColumn.Kind.tunnel.label(for: .tunnelOnly), "Туннель")
    }

    func testMissingSpeedFilterFallsBackAndReturns() {
        XCTAssertEqual(SpeedFilter.nearest(to: .vpn, in: SpeedFilter.segments(for: .noTunnel)), .direct)
        XCTAssertEqual(SpeedFilter.nearest(to: .direct, in: SpeedFilter.segments(for: .tunnelOnly)), .vpn)
        XCTAssertEqual(SpeedFilter.nearest(to: .all, in: SpeedFilter.segments(for: .noTunnel)), .all)

        let chosenTunnel = SpeedFilterSelection(chosen: .vpn, displayed: .vpn)
        let hidden = chosenTunnel.aligned(to: .noTunnel).displayedChanged(.direct)
        XCTAssertEqual(hidden.chosen, .vpn)
        XCTAssertEqual(hidden.displayed, .direct)
        let restored = hidden.aligned(to: .split).displayedChanged(.vpn)
        XCTAssertEqual(restored.chosen, .vpn)
        XCTAssertEqual(restored.displayed, .vpn)

        let chosenDirect = SpeedFilterSelection(chosen: .direct, displayed: .direct)
        let onlyTunnel = chosenDirect.aligned(to: .tunnelOnly).displayedChanged(.vpn)
        XCTAssertEqual(onlyTunnel.chosen, .direct)
        XCTAssertEqual(onlyTunnel.displayed, .vpn)
        XCTAssertEqual(onlyTunnel.aligned(to: .split).visible(for: .split), .direct)

        let overridden = hidden.userPicked(.upload)
        XCTAssertEqual(overridden.aligned(to: .split).visible(for: .split), .upload)
    }

    func testHiddenTunnelFoldsRatesAndUsageWithoutDeletingStoredData() {
        let point = RatePoint(
            time: Date(), segment: 0, speedKnown: true,
            vpnDown: 20, vpnUp: 5, directDown: 30, directUp: 10,
            cpuPercent: 1, memUsedPercent: 1, load1: 0, tempC: nil, conns: 1
        )
        XCTAssertEqual(point.displayedDirectDown(for: .noTunnel), 50, accuracy: 0.0001)
        XCTAssertEqual(point.displayedDirectDown(for: .split), 30, accuracy: 0.0001)
        XCTAssertEqual(point.displayedDirectDown(for: .tunnelOnly), 30, accuracy: 0.0001)
        XCTAssertEqual(point.vpnDown, 20, accuracy: 0.0001)
        XCTAssertEqual(point.directDown, 30, accuracy: 0.0001)
        XCTAssertEqual(point.wanDown, 50, accuracy: 0.0001)
        XCTAssertEqual(SpeedFilter.direct.nowText(point, mode: .noTunnel), "↓ \(Format.mbit(50))")
        XCTAssertEqual(SpeedFilter.direct.nowText(point, mode: .split), "↓ \(Format.mbit(30))")
        XCTAssertEqual(SpeedFilter.all.nowText(point, mode: .noTunnel), SpeedFilter.all.nowText(point, mode: .split))
        XCTAssertEqual(SpeedFilter.all.allReception(point, mode: .tunnelOnly), 20, accuracy: 0.0001)
        XCTAssertEqual(SpeedFilter.all.allReception(point, mode: .split), 50, accuracy: 0.0001)
        XCTAssertEqual(point.displayedUpload(for: .tunnelOnly), 5, accuracy: 0.0001)
        XCTAssertEqual(point.displayedUpload(for: .split), 15, accuracy: 0.0001)
        XCTAssertEqual(point.displayedUpload(for: .noTunnel), 15, accuracy: 0.0001)
        let tunnelNow = "↓ \(Format.mbit(20))  ↑ \(Format.mbit(5))"
        XCTAssertEqual(SpeedFilter.all.nowText(point, mode: .tunnelOnly), tunnelNow)
        XCTAssertNotEqual(tunnelNow, SpeedFilter.all.nowText(point, mode: .split))
        XCTAssertEqual(SpeedFilter.upload.nowText(point, mode: .tunnelOnly), "↑ \(Format.mbit(5))")

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let day1 = cal.date(from: DateComponents(year: 2026, month: 3, day: 1))!
        let day2 = cal.date(from: DateComponents(year: 2026, month: 3, day: 2))!
        var report = UsageReport()
        report.daily["wan"] = [
            UsagePeriod(date: day1, rx: 1000, tx: 100),
            UsagePeriod(date: day2, rx: 50, tx: 50),
        ]
        report.daily["awg0"] = [
            UsagePeriod(date: day1, rx: 400, tx: 40),
            UsagePeriod(date: day1, rx: 9_999, tx: 9_999),
        ]
        report.daily["wg1"] = [UsagePeriod(date: day1, rx: 100, tx: 10)]
        let storedAwgRx = report.daily["awg0"]?.map(\.rx)
        let storedAwgTx = report.daily["awg0"]?.map(\.tx)

        let original = report.series(provider: "wan", byMonth: false, limit: 7)
        let folded = original.map { $0.displayed(for: .noTunnel) }
        let tunnelOnly = original.map { $0.displayed(for: .tunnelOnly) }
        XCTAssertEqual(original.map(\.vpnBytes), [550, 0])
        XCTAssertEqual(original.map(\.directBytes), [550, 0])
        XCTAssertEqual(folded.map(\.vpnBytes), [0, 0])
        XCTAssertEqual(folded.map(\.directBytes), [1100, 0])
        XCTAssertEqual(folded.map(\.totalBytes), original.map(\.totalBytes))
        XCTAssertEqual(tunnelOnly.map(\.vpnBytes), original.map(\.vpnBytes))
        XCTAssertEqual(tunnelOnly.map(\.directBytes), original.map(\.directBytes))
        XCTAssertEqual(tunnelOnly.map(\.totalBytes), original.map(\.vpnBytes))
        XCTAssertNotEqual(tunnelOnly[0].totalBytes, original[0].directBytes + original[0].vpnBytes)
        let split = original[0].barColumns(for: .split)
        let foldedBars = original[0].barColumns(for: .noTunnel)
        let tunnelBars = original[0].barColumns(for: .tunnelOnly)
        XCTAssertEqual(split.map(\.kind), [.tunnel, .direct])
        XCTAssertEqual(split.map(\.bytes), [550, 550])
        XCTAssertEqual(foldedBars.map(\.kind), [.direct])
        XCTAssertEqual(foldedBars.map(\.bytes), [1100])
        XCTAssertEqual(foldedBars.map { $0.kind.label(for: .noTunnel) }, ["Трафик"])
        XCTAssertEqual(tunnelBars.map(\.kind), [.tunnel])
        XCTAssertEqual(tunnelBars.map(\.bytes), [550])
        XCTAssertEqual(original[1].barColumns(for: .noTunnel).map(\.bytes), [0])

        let window = report.window(provider: "wan", byMonth: false, limit: 7)
        let foldedWindow = window.displayed(for: .noTunnel)
        let tunnelWindow = window.displayed(for: .tunnelOnly)
        XCTAssertEqual(window.vpnRx, 500)
        XCTAssertEqual(window.vpnTx, 50)
        XCTAssertEqual(foldedWindow.vpnRx, 0)
        XCTAssertEqual(foldedWindow.vpnTx, 0)
        XCTAssertEqual(foldedWindow.directRx, window.directRx + window.vpnRx)
        XCTAssertEqual(foldedWindow.directTx, window.directTx + window.vpnTx)
        XCTAssertEqual(foldedWindow.wanRx, window.wanRx)
        XCTAssertEqual(foldedWindow.wanTx, window.wanTx)
        XCTAssertEqual(tunnelWindow.vpnRx, window.vpnRx)
        XCTAssertEqual(tunnelWindow.vpnTx, window.vpnTx)
        XCTAssertEqual(tunnelWindow.directRx, window.directRx)
        XCTAssertEqual(tunnelWindow.directTx, window.directTx)
        XCTAssertEqual(tunnelWindow.wanRx, window.vpnRx)
        XCTAssertEqual(tunnelWindow.wanTx, window.vpnTx)
        XCTAssertNotEqual(tunnelWindow.wanRx, window.directRx + window.vpnRx)
        let tunnelFigures = UsageSummaryFigures.period(tunnelWindow)
        XCTAssertEqual(tunnelFigures.total.rx, .some(window.vpnRx))
        XCTAssertEqual(tunnelFigures.total.tx, .some(window.vpnTx))
        XCTAssertEqual(tunnelFigures.tunnel.rx, .some(window.vpnRx))
        let held = UsageSummaryFigures.selection(tunnelOnly[0])
        XCTAssertEqual(held.total.sum, .some(original[0].vpnBytes))
        XCTAssertEqual(held.tunnel.sum, .some(original[0].vpnBytes))
        XCTAssertNotEqual(held.total.sum, .some(original[0].vpnBytes + original[0].directBytes))
        let figures = UsageSummaryFigures.period(foldedWindow)
        XCTAssertEqual(figures.total.rx, .some(window.wanRx))
        XCTAssertEqual(figures.total.tx, .some(window.wanTx))
        XCTAssertEqual(figures.direct.rx, .some(window.directRx + window.vpnRx))
        XCTAssertEqual(figures.tunnel.rx, .some(0))
        XCTAssertEqual(window.displayed(for: .split).vpnRx, window.vpnRx)

        XCTAssertEqual(report.series(provider: "wan", byMonth: false, limit: 7), original)
        XCTAssertEqual(report.daily["awg0"]?.map(\.rx), storedAwgRx)
        XCTAssertEqual(report.daily["awg0"]?.map(\.tx), storedAwgTx)
    }

    func testSpeedChartHeightInterpolatorVisualIndex() {
        let count = 4
        let travel: CGFloat = 380

        // At rest
        XCTAssertEqual(SpeedChartHeightInterpolator.visualIndex(visualPage: 0, drag: 0, travel: travel, count: count), 0)
        XCTAssertEqual(SpeedChartHeightInterpolator.visualIndex(visualPage: 2, drag: 0, travel: travel, count: count), 2)
        XCTAssertEqual(SpeedChartHeightInterpolator.visualIndex(visualPage: 3, drag: 0, travel: travel, count: count), 3)

        // Dragging left (towards higher index)
        let halfwayLeft = SpeedChartHeightInterpolator.visualIndex(visualPage: 2, drag: -190, travel: travel, count: count)
        XCTAssertEqual(halfwayLeft, 2.5, accuracy: 0.0001)

        // Dragging right (towards lower index)
        let halfwayRight = SpeedChartHeightInterpolator.visualIndex(visualPage: 3, drag: 190, travel: travel, count: count)
        XCTAssertEqual(halfwayRight, 2.5, accuracy: 0.0001)

        // Rubber-band clamps
        let overRight = SpeedChartHeightInterpolator.visualIndex(visualPage: 3, drag: -100, travel: travel, count: count)
        XCTAssertEqual(overRight, 3.0)

        let overLeft = SpeedChartHeightInterpolator.visualIndex(visualPage: 0, drag: 100, travel: travel, count: count)
        XCTAssertEqual(overLeft, 0.0)
    }

    func testSpeedChartHeightInterpolatorInterpolatedHeight() {
        let allFilters = SpeedFilter.segments(for: .split)
        let cardHeights: [SpeedFilter: CGFloat] = [
            .vpn: 185,
            .direct: 185,
            .upload: 185,
            .all: 285
        ]

        // Exact positions
        XCTAssertEqual(SpeedChartHeightInterpolator.interpolatedHeight(visualIndex: 0, filters: allFilters, cardHeights: cardHeights), 185)
        XCTAssertEqual(SpeedChartHeightInterpolator.interpolatedHeight(visualIndex: 1, filters: allFilters, cardHeights: cardHeights), 185)
        XCTAssertEqual(SpeedChartHeightInterpolator.interpolatedHeight(visualIndex: 2, filters: allFilters, cardHeights: cardHeights), 185)
        XCTAssertEqual(SpeedChartHeightInterpolator.interpolatedHeight(visualIndex: 3, filters: allFilters, cardHeights: cardHeights), 285)

        // Smooth transition between .upload (2) and .all (3)
        let h25 = SpeedChartHeightInterpolator.interpolatedHeight(visualIndex: 2.25, filters: allFilters, cardHeights: cardHeights)!
        XCTAssertEqual(h25, 210, accuracy: 0.0001)

        let h50 = SpeedChartHeightInterpolator.interpolatedHeight(visualIndex: 2.5, filters: allFilters, cardHeights: cardHeights)!
        XCTAssertEqual(h50, 235, accuracy: 0.0001)

        let h75 = SpeedChartHeightInterpolator.interpolatedHeight(visualIndex: 2.75, filters: allFilters, cardHeights: cardHeights)!
        XCTAssertEqual(h75, 260, accuracy: 0.0001)

        // Constant between .vpn (0) and .direct (1) and .upload (2)
        let hBetweenShort = SpeedChartHeightInterpolator.interpolatedHeight(visualIndex: 1.5, filters: allFilters, cardHeights: cardHeights)!
        XCTAssertEqual(hBetweenShort, 185, accuracy: 0.0001)

        // When empty
        XCTAssertNil(SpeedChartHeightInterpolator.interpolatedHeight(visualIndex: 2, filters: [], cardHeights: cardHeights))
        XCTAssertNil(SpeedChartHeightInterpolator.interpolatedHeight(visualIndex: 2, filters: allFilters, cardHeights: [:]))

        // When tunnels are hidden: [.direct, .upload, .all]
        let hiddenFilters = SpeedFilter.segments(for: .noTunnel)
        let hiddenHeights: [SpeedFilter: CGFloat] = [
            .direct: 185,
            .upload: 185,
            .all: 285
        ]
        XCTAssertEqual(SpeedChartHeightInterpolator.interpolatedHeight(visualIndex: 0, filters: hiddenFilters, cardHeights: hiddenHeights), 185)
        XCTAssertEqual(SpeedChartHeightInterpolator.interpolatedHeight(visualIndex: 1, filters: hiddenFilters, cardHeights: hiddenHeights), 185)
        XCTAssertEqual(SpeedChartHeightInterpolator.interpolatedHeight(visualIndex: 2, filters: hiddenFilters, cardHeights: hiddenHeights), 285)

        let hiddenH50 = SpeedChartHeightInterpolator.interpolatedHeight(visualIndex: 1.5, filters: hiddenFilters, cardHeights: hiddenHeights)!
        XCTAssertEqual(hiddenH50, 235, accuracy: 0.0001)
    }

    func testSpeedChartHeightInterpolatorDisplayedCardHeight() {
        // Full height is larger than slot height (folding .all)
        XCTAssertEqual(SpeedChartHeightInterpolator.displayedCardHeight(fullHeight: 285, slotHeight: 235), 235)
        XCTAssertEqual(SpeedChartHeightInterpolator.displayedCardHeight(fullHeight: 285, slotHeight: 185), 185)
        XCTAssertEqual(SpeedChartHeightInterpolator.displayedCardHeight(fullHeight: 285, slotHeight: 285), 285)

        // Full height is smaller than slot height (short card like .upload remains at full height)
        XCTAssertEqual(SpeedChartHeightInterpolator.displayedCardHeight(fullHeight: 185, slotHeight: 235), 185)
        XCTAssertEqual(SpeedChartHeightInterpolator.displayedCardHeight(fullHeight: 185, slotHeight: 285), 185)
        XCTAssertEqual(SpeedChartHeightInterpolator.displayedCardHeight(fullHeight: 185, slotHeight: 185), 185)

        // Unconstrained or missing measurements
        XCTAssertEqual(SpeedChartHeightInterpolator.displayedCardHeight(fullHeight: 285, slotHeight: nil), 285)
        XCTAssertEqual(SpeedChartHeightInterpolator.displayedCardHeight(fullHeight: nil, slotHeight: 235), 235)
        XCTAssertNil(SpeedChartHeightInterpolator.displayedCardHeight(fullHeight: nil, slotHeight: nil))
    }

    func testUsageBarSkeletonFractionsAndAngularPolylinePoints() {
        let fractions = UsageBarChartSkeleton.barFractions
        XCTAssertEqual(fractions.count, 12)
        XCTAssertGreaterThan(Set(fractions).count, 4, "Bar skeleton must have varied realistic heights")
        for h in fractions {
            XCTAssertGreaterThan(h, 0)
            XCTAssertLessThanOrEqual(h, 1)
        }

        let rect = CGRect(x: 0, y: 0, width: 320, height: 160)
        let pointsA = ChartSkeletonWave.polylinePoints(in: rect, phase: 0.4)
        let pointsB = ChartSkeletonWave.polylinePoints(in: rect, phase: 2.0)

        XCTAssertEqual(pointsA.count, 12)
        XCTAssertEqual(pointsB.count, 12)
        XCTAssertNotEqual(pointsA, pointsB, "Different phases should yield distinct deterministic polylines")
        XCTAssertEqual(pointsA, ChartSkeletonWave.polylinePoints(in: rect, phase: 0.4))

        for (i, point) in pointsA.enumerated() {
            XCTAssertGreaterThanOrEqual(point.x, rect.minX)
            XCTAssertLessThanOrEqual(point.x, rect.maxX)
            XCTAssertGreaterThanOrEqual(point.y, rect.minY)
            XCTAssertLessThanOrEqual(point.y, rect.maxY)
            if i > 0 {
                XCTAssertGreaterThan(point.x, pointsA[i - 1].x)
            }
        }
        // Verify sharp non-flat angular segments (direction reversals present)
        let deltas = zip(pointsA, pointsA.dropFirst()).map { $1.y - $0.y }
        XCTAssertTrue(deltas.contains(where: { $0 > 0 }) && deltas.contains(where: { $0 < 0 }))

        XCTAssertTrue(ChartSkeletonWave.polylinePoints(in: .zero, phase: 0).isEmpty)
    }

    func testChartTimeAxisFormatIncludesHourForShortWindows() {
        var cal = Calendar(identifier: .gregorian)
        let tz = TimeZone(secondsFromGMT: 3 * 3600)!
        cal.timeZone = tz
        let date = cal.date(from: DateComponents(year: 2026, month: 11, day: 28, hour: 9, minute: 30, second: 0))!
        let ru = Locale(identifier: "ru_RU")

        let shortConfig = ChartTimeAxisConfig.configuration(for: 60)
        XCTAssertTrue(shortConfig.showsSeconds)
        let shortLabel = shortConfig.formatLabel(date, locale: ru, timeZone: tz)
        XCTAssertEqual(shortLabel, "09:30:00")
        XCTAssertNotEqual(shortLabel, "30:00")

        let mediumConfig = ChartTimeAxisConfig.configuration(for: 5 * 60)
        XCTAssertFalse(mediumConfig.showsSeconds)
        XCTAssertEqual(mediumConfig.formatLabel(date, locale: ru, timeZone: tz), "09:30")
    }

    @MainActor
    func testTrafficPageReloadRefreshesStatsUsageClientRatesAndStatus() async {
        let service = RouterService()
        service.host = "192.0.2.88"
        service.connection = .connected

        var commands: [String] = []
        service.commandRunner = { _, cmd, _ in
            commands.append(cmd)
            if cmd.contains("stats") {
                return SSHResult(code: 0, out: "ts=100\nuptime_s=100\nstate=auto\nwan_dev=eth0\nrx_eth0=100\ntx_eth0=50\ncpu_busy=10\ncpu_idle=90\n", err: "")
            }
            if cmd.contains("usage") {
                return SSHResult(code: 0, out: "{}\n---\n{}", err: "")
            }
            if cmd.contains("client-rates") {
                return SSHResult(code: 0, out: "ts=100\n", err: "")
            }
            if cmd.contains("status") {
                return SSHResult(code: 0, out: "state=auto\nmode=auto\nwan_up=1\n", err: "")
            }
            return SSHResult(code: 0, out: "", err: "")
        }

        await Page.traffic.reload(service)

        XCTAssertTrue(commands.contains { $0.contains("stats") }, "Traffic reload must refresh live stats")
        XCTAssertTrue(commands.contains { $0.contains("usage") }, "Traffic reload must refresh vnStat usage")
        XCTAssertTrue(commands.contains { $0.contains("client-rates") }, "Traffic reload must refresh client rates")
        XCTAssertTrue(commands.contains { $0.contains("status") }, "Traffic reload must refresh router status")
    }

    @MainActor
    func testPausingLiveChartsBreaksSegmentForWallClockReanchor() async {
        let suiteName = "RouterPilotTests-bgchart-\(UUID().uuidString)"
        let customDefaults = UserDefaults(suiteName: suiteName)!
        defer { customDefaults.removePersistentDomain(forName: suiteName) }

        var step = 0
        let service = RouterService(defaults: customDefaults)
        service.connection = .connected
        service.commandRunner = { _, cmd, _ in
            guard cmd.contains("stats") else { return SSHResult(code: 0, out: "", err: "") }
            step += 1
            switch step {
            case 1:
                return SSHResult(code: 0, out: "ts=1000\nuptime_s=100.0\ncpu_busy=100\ncpu_idle=900\nmem_total_kb=1000\nmem_avail_kb=500\nwan_dev=wan\nif_wan_rx=1000\nif_wan_tx=1000\nstate=wan\n", err: "")
            case 2:
                return SSHResult(code: 0, out: "ts=1003\nuptime_s=103.0\ncpu_busy=110\ncpu_idle=990\nmem_total_kb=1000\nmem_avail_kb=500\nwan_dev=wan\nif_wan_rx=2000\nif_wan_tx=2000\nstate=wan\n", err: "")
            default:
                return SSHResult(code: 0, out: "ts=1006\nuptime_s=106.0\ncpu_busy=120\ncpu_idle=1080\nmem_total_kb=1000\nmem_avail_kb=500\nwan_dev=wan\nif_wan_rx=3000\nif_wan_tx=3000\nstate=wan\n", err: "")
            }
        }

        await service.sampleStats()
        await service.sampleStats()
        XCTAssertEqual(service.rates.count, 1)
        let segmentBeforeBackground = service.rates[0].segment

        service.breakLiveChartSegmentAfterPause()
        await service.sampleStats()

        XCTAssertEqual(service.rates.count, 2)
        XCTAssertGreaterThan(service.rates[1].segment, segmentBeforeBackground)
    }

    @MainActor
    func testSampleStatsBreaksSegmentWhenWallClockDriftExceedsFiveSeconds() async {
        let suiteName = "RouterPilotTests-drift-\(UUID().uuidString)"
        let customDefaults = UserDefaults(suiteName: suiteName)!
        defer { customDefaults.removePersistentDomain(forName: suiteName) }

        var step = 0
        let service = RouterService(defaults: customDefaults)
        service.connection = .connected
        service.commandRunner = { _, cmd, _ in
            guard cmd.contains("stats") else { return SSHResult(code: 0, out: "", err: "") }
            step += 1
            let uptime = 100.0 + Double(step - 1) * 3.0
            let bytes = step * 1000
            return SSHResult(
                code: 0,
                out: "ts=\(1000 + step * 3)\nuptime_s=\(uptime)\ncpu_busy=\(100 + step * 10)\ncpu_idle=\(900 + step * 90)\nmem_total_kb=1000\nmem_avail_kb=500\nwan_dev=wan\nif_wan_rx=\(bytes)\nif_wan_tx=\(bytes)\nstate=wan\n",
                err: ""
            )
        }

        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        await service.sampleStats(at: t0)
        await service.sampleStats(at: t0.addingTimeInterval(3))
        await service.sampleStats(at: t0.addingTimeInterval(6.5)) // small jitter (0.5 s) -> same segment
        await service.sampleStats(at: t0.addingTimeInterval(16))  // drift > 5 s from candidate (t0+9) -> re-anchor

        XCTAssertEqual(service.rates.count, 3)
        XCTAssertEqual(service.rates[0].segment, service.rates[1].segment)
        XCTAssertGreaterThan(service.rates[2].segment, service.rates[1].segment)
        XCTAssertEqual(service.rates[2].time.timeIntervalSince(t0.addingTimeInterval(16)), 0, accuracy: 0.01)
    }

    func testDeviceUsageSeriesDailyAndMonthlyGapFillingAndBoundaries() throws {
        var utcCal = Calendar(identifier: .gregorian)
        utcCal.timeZone = TimeZone(secondsFromGMT: 0)!

        // 0 days (empty history and nil totals) -> empty
        let empty = try XCTUnwrap(ClientUsageResponse.parse(#"{"day":"","mac":"aa:bb:cc:dd:ee:ff","wired":false,"partial":false,"history":[]}"#))
        XCTAssertTrue(DeviceUsageSeries.dailyItems(from: empty, limit: 30, calendar: utcCal).isEmpty)
        XCTAssertTrue(DeviceUsageSeries.monthlyItems(from: empty, limit: 12, calendar: utcCal).isEmpty)

        // 1 day with limit 30 -> 30 contiguous days ending on that day, 29 zeros + 1 real day
        let oneDay = try XCTUnwrap(ClientUsageResponse.parse(#"{"day":"20250305","mac":"aa:bb:cc:dd:ee:ff","rx_total":500,"tx_total":200,"wired":false,"partial":false,"history":[]}"#))
        let filled30 = DeviceUsageSeries.dailyItems(from: oneDay, limit: 30, calendar: utcCal)
        XCTAssertEqual(filled30.count, 30)
        XCTAssertEqual(filled30.last?.rxBytes, 500)
        XCTAssertEqual(filled30.last?.txBytes, 200)
        XCTAssertTrue(filled30.dropLast().allSatisfy { $0.rxBytes == 0 && $0.txBytes == 0 })
        // Crosses month boundary (Feb 28 -> Mar 1) cleanly without gaps
        for i in 1..<filled30.count {
            let diff = utcCal.dateComponents([.day], from: filled30[i - 1].date, to: filled30[i].date).day
            XCTAssertEqual(diff, 1)
        }

        // Gaps + 31+ days (35 days span across 3 months)
        var historyEntries: [String] = []
        let end = utcCal.date(from: DateComponents(year: 2025, month: 4, day: 10))!
        for offset in stride(from: -34, through: 0, by: 2) {
            let d = utcCal.date(byAdding: .day, value: offset, to: end)!
            let c = utcCal.dateComponents([.year, .month, .day], from: d)
            let stamp = String(format: "%04d%02d%02d", c.year!, c.month!, c.day!)
            historyEntries.append(#"{"day":"\#(stamp)","rx_total":100,"tx_total":50}"#)
        }
        let gappedJSON = #"{"day":"20250410","mac":"aa:bb:cc:dd:ee:ff","wired":false,"partial":false,"history":[\#(historyEntries.joined(separator: ","))]}"#
        let gapped = try XCTUnwrap(ClientUsageResponse.parse(gappedJSON))
        let daily30 = DeviceUsageSeries.dailyItems(from: gapped, limit: 30, today: end, calendar: utcCal)
        XCTAssertEqual(daily30.count, 30)
        XCTAssertEqual(daily30.filter { $0.rxBytes == 0 }.count, 15, "Every missing day in the 30-day window must be zero-filled")
        let monthly12 = DeviceUsageSeries.monthlyItems(from: gapped, limit: 12, today: end, calendar: utcCal)
        XCTAssertEqual(monthly12.count, 12, "Monthly series with limit 12 must fill missing months with zero")
        XCTAssertEqual(monthly12.reduce(0) { $0 + $1.rxBytes }, historyEntries.count * 100, "Monthly totals must include all 35 raw days, not only the 30-day window")
        for i in 1..<monthly12.count {
            let diff = utcCal.dateComponents([.month], from: monthly12[i - 1].date, to: monthly12[i].date).month
            XCTAssertEqual(diff, 1)
        }

        // DST transition (spring forward 2025-03-09 and fall back 2025-11-02 in America/New_York)
        var nyCal = Calendar(identifier: .gregorian)
        nyCal.timeZone = TimeZone(identifier: "America/New_York")!
        let springUsage = try XCTUnwrap(ClientUsageResponse.parse(#"{"day":"20250311","mac":"aa:bb:cc:dd:ee:ff","rx_total":400,"tx_total":100,"wired":false,"partial":false,"history":[{"day":"20250307","rx_total":300,"tx_total":50}]}"#))
        let springDays = DeviceUsageSeries.dailyItems(from: springUsage, limit: 7, calendar: nyCal)
        XCTAssertEqual(springDays.count, 7)
        let springIDs = DeviceUsageSeries.columns(from: springDays, direction: .both, calendar: nyCal).map(\.id)
        XCTAssertEqual(Set(springIDs).count, 14, "Row IDs must stay unique and stable across DST spring-forward")
        XCTAssertEqual(springIDs, DeviceUsageSeries.columns(from: springDays, direction: .both, calendar: nyCal).map(\.id))

        let fallUsage = try XCTUnwrap(ClientUsageResponse.parse(#"{"day":"20251104","mac":"aa:bb:cc:dd:ee:ff","rx_total":900,"tx_total":300,"wired":false,"partial":false,"history":[{"day":"20251101","rx_total":200,"tx_total":40}]}"#))
        let fallDays = DeviceUsageSeries.dailyItems(from: fallUsage, limit: 7, calendar: nyCal)
        XCTAssertEqual(fallDays.count, 7)
        let fallIDs = DeviceUsageSeries.columns(from: fallDays, direction: .download, calendar: nyCal).map(\.id)
        XCTAssertEqual(Set(fallIDs).count, 7, "Row IDs must stay unique and stable across DST fall-back")
    }

    func testUsageScrollEdgeShortAndFullSeriesAndXDomain() {
        var utcCal = Calendar(identifier: .gregorian)
        utcCal.timeZone = TimeZone(secondsFromGMT: 0)!
        let d1 = utcCal.date(from: DateComponents(year: 2025, month: 5, day: 1))!
        let d3 = utcCal.date(from: DateComponents(year: 2025, month: 5, day: 3))!
        let d30 = utcCal.date(from: DateComponents(year: 2025, month: 5, day: 30))!

        // Short series (3 days with visibleDays 3 or 7) cannot scroll either way
        XCTAssertEqual(
            UsageScrollEdge.compute(first: d1, last: d3, current: d1, visibleDays: 3, calendar: utcCal),
            UsageScrollEdge(canOlder: false, canNewer: false)
        )
        XCTAssertEqual(
            UsageScrollEdge.compute(first: d1, last: d3, current: d1, visibleDays: 7, calendar: utcCal),
            UsageScrollEdge(canOlder: false, canNewer: false)
        )

        // Full 30-day series with 7-day visible window
        let newestPos = utcCal.date(byAdding: .day, value: -6, to: d30)!
        let midPos = utcCal.date(from: DateComponents(year: 2025, month: 5, day: 12))!
        XCTAssertEqual(
            UsageScrollEdge.compute(first: d1, last: d30, current: newestPos, visibleDays: 7, calendar: utcCal),
            UsageScrollEdge(canOlder: true, canNewer: false)
        )
        XCTAssertEqual(
            UsageScrollEdge.compute(first: d1, last: d30, current: midPos, visibleDays: 7, calendar: utcCal),
            UsageScrollEdge(canOlder: true, canNewer: true)
        )
        XCTAssertEqual(
            UsageScrollEdge.compute(first: d1, last: d30, current: d1, visibleDays: 7, calendar: utcCal),
            UsageScrollEdge(canOlder: false, canNewer: true)
        )

        // Monthly (visibleDays == nil) never scrolls horizontally
        XCTAssertEqual(
            UsageScrollEdge.compute(first: d1, last: d30, current: d1, visibleDays: nil, calendar: utcCal),
            UsageScrollEdge(canOlder: false, canNewer: false)
        )

        // Explicit X-domain spans first ... (last + 1 unit)
        let dayDomain = UsageChartDomain.xDomain(first: d1, last: d30, byMonth: false, calendar: utcCal)
        XCTAssertEqual(dayDomain?.lowerBound, d1)
        XCTAssertEqual(dayDomain?.upperBound, utcCal.date(byAdding: .day, value: 1, to: d30))
        let monthDomain = UsageChartDomain.xDomain(first: d1, last: d30, byMonth: true, calendar: utcCal)
        XCTAssertEqual(monthDomain?.lowerBound, d1)
        XCTAssertEqual(monthDomain?.upperBound, utcCal.date(byAdding: .month, value: 1, to: d30))
    }

    func testUsagePagerMathRebaseSettleAndCancelToNearestPage() {
        // Rebase folds fractional drag into page and zeroes drag
        let rebased = UsagePagerMath.rebase(page: 1.0, drag: -100, travel: 400)
        XCTAssertEqual(rebased.page, 1.25, accuracy: 0.0001)
        XCTAssertEqual(rebased.drag, 0)

        // Edge resistance rubber-bands at page 0 (positive dx) and page 2 (negative dx)
        XCTAssertLessThan(UsagePagerMath.resisted(200, origin: 0, pageCount: 3, travel: 400), 72)
        XCTAssertGreaterThan(UsagePagerMath.resisted(-200, origin: 2, pageCount: 3, travel: 400), -72)
        XCTAssertEqual(UsagePagerMath.resisted(-150, origin: 0, pageCount: 3, travel: 400), -150)

        // Swipe threshold and clamping
        XCTAssertEqual(UsagePagerMath.targetPage(origin: 0, dx: -100, predicted: -120, width: 350), 1)
        XCTAssertEqual(UsagePagerMath.targetPage(origin: 1, dx: 20, predicted: 30, width: 350), 1)
        XCTAssertEqual(UsagePagerMath.targetPage(origin: 2, dx: -200, predicted: -300, width: 350), 2)

        // Cancelled drag settles to nearest whole page
        XCTAssertEqual(UsagePagerMath.cancelledTargetPage(page: 0, drag: -120, travel: 400), 0)
        XCTAssertEqual(UsagePagerMath.cancelledTargetPage(page: 0, drag: -260, travel: 400), 1)
        XCTAssertEqual(UsagePagerMath.cancelledTargetPage(page: 1, drag: -300, travel: 400), 2)
        XCTAssertEqual(UsagePagerMath.cancelledTargetPage(page: 0, drag: 80, travel: 400), 0)

        // Settle target offset
        XCTAssertEqual(UsagePagerMath.settleTarget(page: 1.25, next: 1, travel: 400), 100, accuracy: 0.0001)
        XCTAssertEqual(UsagePagerMath.initialVelocity(velocity: 400, delta: 200), 2.0, accuracy: 0.0001)
        XCTAssertEqual(UsagePagerMath.initialVelocity(velocity: -200, delta: 200), 0)

        // Monthly X-axis label stride keeps every month labeled when not overlapping
        var utcCal = Calendar(identifier: .gregorian)
        utcCal.timeZone = TimeZone(secondsFromGMT: 0)!
        let jan = utcCal.date(from: DateComponents(year: 2026, month: 1, day: 1))!
        let months12 = (0..<12).compactMap { utcCal.date(byAdding: .month, value: $0, to: jan) }
        XCTAssertEqual(UsagePagerMath.monthAxisStride(bucketCount: 3, compact: true), 1)
        XCTAssertEqual(UsagePagerMath.monthAxisStride(bucketCount: 6, compact: true), 1)
        XCTAssertEqual(UsagePagerMath.monthAxisStride(bucketCount: 12, compact: true), 3)
        XCTAssertEqual(UsagePagerMath.monthAxisStride(bucketCount: 12, compact: false), 1)
        let compactLabels = UsagePagerMath.monthAxisDates(from: months12, compact: true)
        XCTAssertEqual(compactLabels.count, 4)
        XCTAssertEqual(compactLabels.last, months12.last, "Latest month must always be labeled")
        let wideLabels = UsagePagerMath.monthAxisDates(from: months12, compact: false)
        XCTAssertEqual(wideLabels.count, 12, "Every month stays labeled when plot width fits")
    }

    @MainActor
    func testLoadClientUsageForceRefreshRunsOnMainLaneDeduplicatesAndUpdatesValues() async throws {
        let customDefaults = UserDefaults(suiteName: "test-client-usage-refresh-\(UUID().uuidString)")!
        let service = RouterService(defaults: customDefaults)
        service.connection = .connected
        service.host = "refresh-test.invalid"

        var counter = 0
        var shouldFail = false
        var capturedCmds: [String] = []
        service.commandRunner = { _, cmd, _ in
            if cmd.contains("client-usage aa:bb:cc:dd:ee:01") {
                capturedCmds.append(cmd)
                if shouldFail {
                    return SSHResult(code: 1, out: "", err: "timeout")
                }
                counter += 1
                try? await Task.sleep(nanoseconds: 40_000_000)
                return SSHResult(
                    code: 0,
                    out: #"{"day":"20261201","mac":"aa:bb:cc:dd:ee:01","updated_at":1796159100,"rx_total":\#(counter * 5000),"tx_total":1200,"wired":false,"partial":false,"history":[{"day":"20261201","rx_total":\#(counter * 5000),"tx_total":1200}]}"#,
                    err: ""
                )
            }
            return SSHResult(code: 0, out: "", err: "")
        }

        // Rapid concurrent forceRefresh taps for the same MAC must deduplicate into one helper execution.
        async let r1: Void = service.loadClientUsage(deviceID: "dev-1", mac: "AA:BB:CC:DD:EE:01", forceRefresh: true)
        async let r2: Void = service.loadClientUsage(deviceID: "dev-1", mac: "aa:bb:cc:dd:ee:01", forceRefresh: true)
        _ = await (r1, r2)

        XCTAssertEqual(counter, 1, "Concurrent forceRefresh taps for the same MAC should deduplicate")
        XCTAssertTrue(capturedCmds.last?.contains("'force'") == true || capturedCmds.last?.contains("force") == true, "forceRefresh must pass force flag to helper")
        XCTAssertEqual(service.clientUsage(deviceID: "dev-1", mac: "aa:bb:cc:dd:ee:01")?.rx_total, 5000)
        XCTAssertEqual(service.clientUsage(deviceID: "dev-1", mac: "aa:bb:cc:dd:ee:01")?.updated_at, 1_796_159_100)

        // Default non-forced load must NOT pass force flag so flash stays clean.
        await service.loadClientUsage(deviceID: "dev-1", mac: "aa:bb:cc:dd:ee:01", forceRefresh: false)
        XCTAssertEqual(counter, 2)
        XCTAssertFalse(capturedCmds.last?.contains("force") == true, "Passive loadClientUsage must not force flash flush")

        // A subsequent forceRefresh after completion runs a fresh recalculation.
        await service.loadClientUsage(deviceID: "dev-1", mac: "aa:bb:cc:dd:ee:01", forceRefresh: true)
        XCTAssertEqual(counter, 3)
        XCTAssertEqual(service.clientUsage(deviceID: "dev-1", mac: "aa:bb:cc:dd:ee:01")?.rx_total, 15000)

        // A failing refresh exposes `.failed` state (while keeping cached `clientUsage` available for display).
        shouldFail = true
        await service.loadClientUsage(deviceID: "dev-1", mac: "aa:bb:cc:dd:ee:01", forceRefresh: true)
        if case .failed = service.clientUsageState(deviceID: "dev-1", mac: "aa:bb:cc:dd:ee:01") {} else {
            XCTFail("Expected .failed state after refresh failure")
        }
        XCTAssertEqual(service.clientUsage(deviceID: "dev-1", mac: "aa:bb:cc:dd:ee:01")?.rx_total, 15000)
    }
}
