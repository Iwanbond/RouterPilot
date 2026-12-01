import Foundation

/// Coordinates telemetry rate calculations, rollover detection, smoothing, and device rate history.
final class TelemetryCoordinator {
    var rates: [RatePoint] = []
    var deviceRates: [String: DeviceRate] = [:]
    var deviceRateHistory: [String: [DeviceRatePoint]] = [:]
    var chartSegment: Int = 0
    var previousStats: StatsSample?
    var lastStatsSampleGap: TimeInterval = 0
    var pendingDeviceSegmentBreak: Set<String> = []

    let maxRatePoints: Int
    let maxDeviceRatePoints: Int

    init(maxRatePoints: Int = 120, maxDeviceRatePoints: Int = 60) {
        self.maxRatePoints = maxRatePoints
        self.maxDeviceRatePoints = maxDeviceRatePoints
    }

    func reset() {
        rates.removeAll()
        deviceRates.removeAll()
        deviceRateHistory.removeAll()
        chartSegment = 0
        previousStats = nil
        lastStatsSampleGap = 0
        pendingDeviceSegmentBreak.removeAll()
    }

    func resetRates() {
        rates.removeAll()
        previousStats = nil
    }

    func resetDeviceRates() {
        deviceRates.removeAll()
        deviceRateHistory.removeAll()
        pendingDeviceSegmentBreak.removeAll()
    }

    func breakSegment() {
        chartSegment += 1
    }

    /// Residual WAN traffic (WAN minus tunnel) that represents true direct traffic.
    static func visibleDirectMbps(residual: Double, tunnel: Double) -> Double {
        let bypass = max(0, residual)
        guard tunnel > 0.1 else { return bypass }
        if bypass <= tunnel * 0.055 { return 0 }
        return bypass
    }

    /// Safely handles 32-bit counter rollovers without creating hundreds of MB/s spikes.
    static func counterDelta(_ now: Int?, _ then: Int?) -> Int? {
        guard let now, let then else { return nil }
        if now >= then { return now - then }
        let wrap32 = 4_294_967_296
        let window = 8_000_000
        guard then >= wrap32 - window, then < wrap32, now < window else { return nil }
        let before = wrap32 - then
        if now < 65_536 && before > now + 65_536 { return nil }
        let wrapped = before + now
        guard wrapped <= window else { return nil }
        return wrapped
    }

    func appendDeviceRateHistory(id: String, rxRate: Double, txRate: Double, at timestamp: Date, forceNewSegment: Bool = false) {
        var hist = deviceRateHistory[id] ?? []
        if let last = hist.last, timestamp <= last.timestamp {
            return
        }
        let pendingBreak = pendingDeviceSegmentBreak.remove(id) != nil
        let segment: Int
        if let last = hist.last {
            let split = forceNewSegment || pendingBreak || timestamp.timeIntervalSince(last.timestamp) > 15
            segment = split ? last.segment + 1 : last.segment
        } else {
            segment = 0
        }
        hist.append(DeviceRatePoint(timestamp: timestamp, rxRate: rxRate, txRate: txRate, segment: segment))
        if hist.count > maxDeviceRatePoints {
            hist.removeFirst(hist.count - maxDeviceRatePoints)
        }
        deviceRateHistory[id] = hist
    }

    func updateDeviceRates(sample s: StatsSample, previous p: StatsSample, dt: TimeInterval, devices: [LANDevice], timestamp: Date? = nil) {
        guard dt >= 0.5, dt <= 120 else { return }
        let now = timestamp ?? s.time
        let onlineDevices = devices.filter(\.online)
        let onlineMACs = Set(onlineDevices.map { $0.mac.lowercased() }.filter { !$0.isEmpty })

        for d in devices {
            let mac = d.mac.lowercased()
            let id = d.id
            let curSrc = s.devCounterSources[mac]
            let curScope = s.devCounterScopes[mac]
            let isPartial = s.devCounterPartial[mac] ?? false
            let rsn = s.devCounterReasons[mac]
            if !d.online {
                pendingDeviceSegmentBreak.insert(id)
                if let existing = deviceRates[id], !existing.isStale {
                    deviceRates[id] = DeviceRate(
                        mac: d.mac, ip: d.ip, rxRate: nil, txRate: nil, timestamp: now, isStale: true,
                        source: existing.source, scope: existing.scope, isPartial: existing.isPartial, accuracyReason: existing.accuracyReason
                    )
                }
                continue
            }
            guard !mac.isEmpty, let cur = s.devCounters[mac] else {
                pendingDeviceSegmentBreak.insert(id)
                let rate = DeviceRate(
                    mac: d.mac, ip: d.ip, rxRate: nil, txRate: nil, timestamp: now, isStale: false,
                    source: curSrc, scope: curScope, isPartial: isPartial, accuracyReason: rsn
                )
                deviceRates[id] = rate
                continue
            }
            guard let prev = p.devCounters[mac] else {
                pendingDeviceSegmentBreak.insert(id)
                let rate = DeviceRate(
                    mac: d.mac, ip: d.ip, rxRate: 0, txRate: 0, timestamp: now, isStale: false,
                    source: curSrc, scope: curScope, isPartial: isPartial, accuracyReason: rsn
                )
                deviceRates[id] = rate
                continue
            }
            let prevSrc = p.devCounterSources[mac] ?? ""
            if let curSrc, !curSrc.isEmpty, !prevSrc.isEmpty, curSrc != prevSrc {
                let rate = DeviceRate(
                    mac: d.mac, ip: d.ip, rxRate: 0, txRate: 0, timestamp: now, isStale: false,
                    source: curSrc, scope: curScope, isPartial: isPartial, accuracyReason: rsn
                )
                deviceRates[id] = rate
                appendDeviceRateHistory(id: id, rxRate: 0, txRate: 0, at: now, forceNewSegment: true)
                continue
            }
            let rxDelta = Self.counterDelta(cur.rx, prev.rx)
            let txDelta = Self.counterDelta(cur.tx, prev.tx)
            let rxRate = Double(rxDelta ?? 0) / dt
            let txRate = Double(txDelta ?? 0) / dt
            let rate = DeviceRate(
                mac: d.mac, ip: d.ip, rxRate: rxRate, txRate: txRate, timestamp: now, isStale: false,
                source: curSrc, scope: curScope, isPartial: isPartial, accuracyReason: rsn
            )
            deviceRates[id] = rate
            let wrapped = rxDelta == nil || txDelta == nil
            appendDeviceRateHistory(id: id, rxRate: rxRate, txRate: txRate, at: now, forceNewSegment: wrapped)
        }

        for (mac, cur) in s.devCounters where !onlineMACs.contains(mac) {
            let id = "mac:\(mac)"
            let curSrc = s.devCounterSources[mac]
            let curScope = s.devCounterScopes[mac]
            let isPartial = s.devCounterPartial[mac] ?? false
            let rsn = s.devCounterReasons[mac]
            if let prev = p.devCounters[mac] {
                let prevSrc = p.devCounterSources[mac] ?? ""
                if let curSrc, !curSrc.isEmpty, !prevSrc.isEmpty, curSrc != prevSrc {
                    deviceRates[id] = DeviceRate(
                        mac: mac, ip: "", rxRate: 0, txRate: 0, timestamp: now, isStale: false,
                        source: curSrc, scope: curScope, isPartial: isPartial, accuracyReason: rsn
                    )
                    appendDeviceRateHistory(id: id, rxRate: 0, txRate: 0, at: now, forceNewSegment: true)
                    continue
                }
                let rxDelta = Self.counterDelta(cur.rx, prev.rx)
                let txDelta = Self.counterDelta(cur.tx, prev.tx)
                let wrapped = rxDelta == nil || txDelta == nil
                let rxRate = Double(rxDelta ?? 0) / dt
                let txRate = Double(txDelta ?? 0) / dt
                let rate = DeviceRate(
                    mac: mac, ip: "", rxRate: rxRate, txRate: txRate, timestamp: now, isStale: false,
                    source: curSrc, scope: curScope, isPartial: isPartial, accuracyReason: rsn
                )
                deviceRates[id] = rate
                appendDeviceRateHistory(id: id, rxRate: rxRate, txRate: txRate, at: now, forceNewSegment: wrapped)
            } else {
                pendingDeviceSegmentBreak.insert(id)
                deviceRates[id] = DeviceRate(
                    mac: mac, ip: "", rxRate: 0, txRate: 0, timestamp: now, isStale: false,
                    source: curSrc, scope: curScope, isPartial: isPartial, accuracyReason: rsn
                )
            }
        }
    }
}
