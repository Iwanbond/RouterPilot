import Foundation

/// The air around the router, from the helper's `wifi-air`: per radio the
/// working channel, how busy it is, the channels the driver allows in the
/// current country and the neighbouring networks the radio hears. Reading it
/// never takes the radio off its channel, so without a scan (`wifi-scan`)
/// only the working channel's neighbours and air time are known.
struct WiFiAir {
    var radios: [Radio] = []
    var loadedAt = Date()

    struct Radio: Identifiable {
        let id: Int
        var iface = ""
        /// 2g | 5g | 6g
        var band = ""
        var freq = 0
        var channel = 0
        /// MHz
        var width = 20
        var centerFreq = 0
        /// Regulatory country the driver works with ("US", "00" = world).
        var country = ""
        var noise: Int?
        /// Air time on the working channel over the last couple of seconds.
        var load: Load?
        var channels: [Channel] = []
        var neighbours: [Neighbour] = []
        var survey: [Survey] = []
    }

    /// Percent of air time in the sample window. `busy` covers everything the
    /// radio heard or sent; `tx` is the router itself.
    struct Load: Equatable {
        let busy: Int
        let rx: Int
        let tx: Int
        let windowMs: Int
        var others: Int { max(0, busy - tx) }
    }

    struct Channel: Identifiable, Equatable {
        var id: Int { number }
        let number: Int
        let freq: Int
        let maxPower: Double?
        let disabled: Bool
        let noIR: Bool
        /// Radar detection: the radio listens for 60 s before using it and
        /// must leave if a radar shows up.
        let dfs: Bool
        /// usable | available | unavailable (DFS only)
        let dfsState: String
        /// 20, 40, 80, 160: block widths the driver allows with this channel as primary.
        let widths: [Int]
        var usable: Bool { !disabled && !noIR && dfsState != "unavailable" }
    }

    struct Neighbour: Identifiable, Equatable {
        var id: String { bssid }
        let bssid: String
        let ssid: String
        let freq: Int
        let signal: Int
        let primary: Int
        let width: Int
        /// Channel number in the middle of its 40/80/160 MHz block.
        let center: Int?
        let seenMs: Int?
        var hidden: Bool { ssid.isEmpty }
    }

    struct Survey: Equatable {
        let freq: Int
        let inUse: Bool
        let noise: Int?
        let activeMs: Int
        let busyMs: Int
        let rxMs: Int
        let txMs: Int
        var busyPercent: Int? { activeMs > 500 ? busyMs * 100 / activeMs : nil }
        var othersPercent: Int? { activeMs > 500 ? max(0, busyMs - txMs) * 100 / activeMs : nil }
    }

    static func parse(_ text: String, at time: Date = Date()) -> WiFiAir {
        var byID: [Int: Radio] = [:]
        func radio(_ s: Substring) -> Int? { Int(s) }
        for line in text.split(whereSeparator: \.isNewline) {
            guard let eq = line.firstIndex(of: "=") else { continue }
            let kind = line[..<eq]
            let f = line[line.index(after: eq)...].split(separator: "|", omittingEmptySubsequences: false)
            guard let first = f.first, let r = radio(first) else { continue }
            var rd = byID[r] ?? Radio(id: r)
            func i(_ n: Int) -> Int? { n < f.count ? Int(f[n]) : nil }
            func s(_ n: Int) -> String { n < f.count ? String(f[n]) : "" }
            switch kind {
            case "radio" where f.count >= 9:
                rd.iface = s(1); rd.band = s(2)
                rd.freq = i(3) ?? 0; rd.channel = i(4) ?? 0
                rd.width = i(5) ?? 20; rd.centerFreq = i(6) ?? rd.freq
                rd.country = s(7); rd.noise = i(8)
            case "chan" where f.count >= 6:
                guard let n = i(1), let fr = i(2) else { continue }
                let flags = Set(s(4).split(separator: ",").map(String.init))
                let w = s(5)
                var widths: [Int] = []
                if w.contains("20MHz") { widths.append(20) }
                if w.contains("HT40") { widths.append(40) }
                if w.contains("VHT80") || w.contains("HE80") { widths.append(80) }
                if w.contains("VHT160") || w.contains("HE160") { widths.append(160) }
                let state = ["usable", "available", "unavailable"].first { flags.contains($0) } ?? ""
                rd.channels.append(Channel(number: n, freq: fr, maxPower: Double(s(3)),
                                           disabled: flags.contains("off"), noIR: flags.contains("noir"),
                                           dfs: flags.contains("dfs"), dfsState: state, widths: widths))
            case "load" where f.count >= 6:
                rd.load = Load(busy: i(2) ?? 0, rx: i(3) ?? 0, tx: i(4) ?? 0, windowMs: i(5) ?? 0)
            case "survey" where f.count >= 8:
                guard let fr = i(1), let a = i(4) else { continue }
                rd.survey.append(Survey(freq: fr, inUse: s(2) == "1", noise: i(3), activeMs: a,
                                        busyMs: i(5) ?? 0, rxMs: i(6) ?? 0, txMs: i(7) ?? 0))
            case "bss" where f.count >= 9:
                guard let fr = i(2) else { continue }
                let ssid = f[8...].joined(separator: "|")
                rd.neighbours.append(Neighbour(bssid: s(1), ssid: decodeSSID(ssid), freq: fr, signal: i(3) ?? -100,
                                               primary: i(4) ?? channelNumber(fr), width: i(5) ?? 20,
                                               center: i(6), seenMs: i(7)))
            default:
                continue
            }
            byID[r] = rd
        }
        var air = WiFiAir(radios: byID.values.sorted { $0.id < $1.id }, loadedAt: time)
        for k in air.radios.indices { air.radios[k].neighbours.sort { $0.signal > $1.signal } }
        return air
    }

    /// iw prints bytes outside printable ASCII as \xNN; Cyrillic names are UTF-8 underneath.
    static func decodeSSID(_ s: String) -> String {
        guard s.contains("\\x") else { return s }
        var bytes: [UInt8] = []
        var chars = Array(s.utf8)[...]
        while let c = chars.first {
            if c == UInt8(ascii: "\\"), chars.count >= 4, chars[chars.startIndex + 1] == UInt8(ascii: "x"),
               let b = UInt8(String(decoding: chars[(chars.startIndex + 2)..<(chars.startIndex + 4)], as: UTF8.self), radix: 16) {
                bytes.append(b)
                chars = chars.dropFirst(4)
            } else {
                bytes.append(c)
                chars = chars.dropFirst()
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    static func channelNumber(_ freq: Int) -> Int {
        switch freq {
        case 2484: return 14
        case 2400..<2500: return (freq - 2407) / 5
        case 5950...7125: return (freq - 5950) / 5
        default: return (freq - 5000) / 5
        }
    }

    static func frequency(_ channel: Int, band: String) -> Int {
        switch band {
        case "2g": return channel == 14 ? 2484 : 2407 + 5 * channel
        case "6g": return 5950 + 5 * channel
        default: return 5000 + 5 * channel
        }
    }
}

// MARK: Channel chart and recommendation

extension WiFiAir.Radio {
    /// One bar of the channel chart: a 20 MHz channel.
    struct ChannelLoad: Identifiable, Equatable {
        var id: Int { channel }
        let channel: Int
        let freq: Int
        /// Neighbouring networks whose signal overlaps this channel.
        let networks: Int
        /// dBm of the strongest of them.
        let strongest: Int?
        /// 0...100: how much the neighbours' signal weighs on this channel.
        let pressure: Int
        /// % of air time used by others, when measured (working channel, or after a scan).
        let airBusy: Int?
        /// Inside the block our radio works in now.
        let isCurrent: Bool
        /// Primary channel of `recommendation` or inside its block.
        let isRecommended: Bool
        /// The driver allows it in the current country.
        let allowed: Bool
        let dfs: Bool
        /// 0...100 for the bar height and colour.
        var score: Int { max(pressure, airBusy ?? 0) }
    }

    struct Recommendation: Equatable {
        /// Primary channel to set.
        let channel: Int
        /// MHz; differs from the radio's width only on 2.4 GHz (20 MHz advised).
        let width: Int
        /// The radio already sits on the best block.
        let isCurrent: Bool
        /// False when only the working channel was ever measured: the other
        /// channels look free because nobody looked at them.
        let measured: Bool
        let dfs: Bool
        /// Channels of the whole block, for highlighting.
        let block: [Int]
        let reason: String
    }

    var bandTitle: String {
        switch band {
        case "2g": return "2,4 ГГц"
        case "5g": return "5 ГГц"
        case "6g": return "6 ГГц"
        default: return band
        }
    }

    /// The other channels were measured too (a scan filled the survey or the
    /// scan cache has networks outside our block).
    var scanned: Bool {
        let measuredFreqs = survey.filter { $0.activeMs > 500 }.count
        let block = Set(currentBlock)
        return measuredFreqs > 1 || neighbours.contains { !block.contains($0.primary) }
    }

    var currentBlock: [Int] {
        guard band != "2g" else {
            guard width >= 40 else { return [channel] }
            let c = WiFiAir.channelNumber(centerFreq)
            return c > channel ? [channel, channel + 4] : [channel - 4, channel]
        }
        return Self.block(of: channel, width: width) ?? [channel]
    }

    /// Bars for every 20 MHz channel of the band.
    func chart(includeDFS: Bool = false) -> [ChannelLoad] {
        let rec = recommendation(includeDFS: includeDFS)
        let current = Set(currentBlock)
        let recommended = Set(rec.map { $0.isCurrent ? [] : $0.block } ?? [])
        var list = channels
        if band == "2g", list.isEmpty { list = (1...13).map { stub($0) } }
        return list.filter { band == "2g" ? $0.number <= 13 : !$0.disabled }.map { ch in
            let (n, top, p) = pressure(on: ch.freq)
            return ChannelLoad(channel: ch.number, freq: ch.freq, networks: n, strongest: top, pressure: p,
                               airBusy: airBusy(on: ch.freq), isCurrent: current.contains(ch.number),
                               isRecommended: recommended.contains(ch.number), allowed: ch.usable,
                               dfs: ch.dfs)
        }
    }

    /// The freest block of the radio's width. Keeps the current channel
    /// unless another one is clearly better. DFS channels are skipped unless
    /// asked for: switching to one takes Wi‑Fi down for a minute while the
    /// radio listens for radars, and a radar later moves it again. UNII-4
    /// (169–177) is skipped as well: many phones do not see it.
    func recommendation(includeDFS: Bool = false) -> Recommendation? {
        guard channel > 0 else { return nil }
        let w = band == "2g" ? 20 : width
        let known = Dictionary(channels.map { ($0.number, $0) }, uniquingKeysWith: { a, _ in a })
        var candidates: [[Int]]
        if band == "2g" {
            candidates = [1, 6, 11].map { [$0] }
        } else {
            let all = channels.map(\.number).sorted()
            candidates = Self.blocks(width: w, in: all)
        }
        let current = band == "2g" ? [channel] : currentBlock
        candidates = candidates.filter { block in
            if block == current { return true }
            guard block.allSatisfy({ known[$0]?.usable ?? (band == "2g") }) else { return false }
            if !includeDFS, block.contains(where: { known[$0]?.dfs == true }) { return false }
            if band == "5g", block.contains(where: { $0 >= 169 }) { return false }
            if w > 20, let first = known[block[0]], !first.widths.contains(w) { return false }
            return true
        }
        if !candidates.contains(current) { candidates.append(current) }
        func cost(_ ch: Int) -> Int {
            let f = WiFiAir.frequency(ch, band: band)
            return max(pressure(on: f).2, airBusy(on: f) ?? 0)
        }
        // A busy secondary channel costs bandwidth, a busy primary costs everything.
        func blockCost(_ block: [Int]) -> (cost: Int, primary: Int) {
            let costs = block.map { ($0, cost($0)) }
            let best = costs.min { a, b in a.1 != b.1 ? a.1 < b.1 : (a.0 == channel) && (b.0 != channel) }!
            let worst = costs.map(\.1).max() ?? 0
            return (best.1 * 6 / 10 + worst * 4 / 10, best.0)
        }
        let here = blockCost(current)
        let scored = candidates.map { ($0, blockCost($0)) }
        guard let best = scored.min(by: { $0.1.cost < $1.1.cost }) else { return nil }
        let measured = scanned
        // Unscanned channels only look empty, so leave a fine channel alone.
        let move = best.0 != current && best.1.cost + 15 <= here.cost && (measured || here.cost >= 50)
        let block = move ? best.0 : current
        let primary = move ? best.1.primary : channel
        let dfs = block.contains { known[$0]?.dfs == true }
        var reason: String
        let (n, top, _) = pressure(on: WiFiAir.frequency(channel, band: band))
        var facts: [String] = []
        if n > 0 { facts.append(Self.networks(n) + (top.map { ", сильнейшая \(Self.dbm($0))" } ?? "")) }
        if let busy = load?.others { facts.append("эфир занят другими на \(busy)%") }
        let now = "на канале \(channel)" + (facts.isEmpty ? " соседей не слышно" : ": " + facts.joined(separator: "; "))
        if move {
            reason = "Сейчас \(now). Канал \(primary) свободнее"
            if w > 20 { reason += " (блок \(block.first!)–\(block.last!), \(w) МГц)" }
            reason += "."
            if w != width { reason += " На 2,4 ГГц лучше 20 МГц: широкий канал задевает соседей и сам страдает от них." }
            if dfs { reason += " Канал с радаром (DFS): после переключения Wi‑Fi пропадёт примерно на минуту." }
        } else {
            reason = measured ? "Текущий канал \(channel) — лучший из доступных, \(now)." : "Менять канал незачем, \(now)."
            if w != width { reason += " Ширину стоит уменьшить до 20 МГц." }
        }
        if !measured {
            reason += " Другие каналы не сканировались: оценка только по соседям рабочего канала."
        }
        return Recommendation(channel: primary, width: w, isCurrent: !move && w == width, measured: measured,
                              dfs: dfs, block: block, reason: reason)
    }

    // MARK: Internals

    private func stub(_ n: Int) -> WiFiAir.Channel {
        WiFiAir.Channel(number: n, freq: WiFiAir.frequency(n, band: band), maxPower: nil, disabled: n > 11,
                        noIR: false, dfs: false, dfsState: "", widths: [20])
    }

    /// Neighbour count, strongest signal and a 0...100 weight on the 20 MHz
    /// channel at `freq`. A network counts in proportion to how much of its
    /// spectrum overlaps the channel; −90 dBm weighs nothing, −50 dBm a full 100.
    private func pressure(on freq: Int) -> (Int, Int?, Int) {
        var n = 0
        var top: Int?
        var sum = 0.0
        for nb in neighbours {
            let span = Self.span(of: nb, band: band)
            let overlap = min(span.upperBound, freq + 10) - max(span.lowerBound, freq - 10)
            guard overlap > 0 else { continue }
            n += 1
            top = max(top ?? nb.signal, nb.signal)
            let weight = min(100, max(0, Double(nb.signal + 90) * 2.5))
            sum += weight * Double(overlap) / 20
        }
        return (n, top, Int(min(100, sum)))
    }

    private func airBusy(on freq: Int) -> Int? {
        if freq == self.freq, let load { return load.others }
        return survey.first { $0.freq == freq }?.othersPercent
    }

    static func span(of nb: WiFiAir.Neighbour, band: String) -> ClosedRange<Int> {
        guard nb.width > 20, let c = nb.center, c > 0 else { return (nb.freq - 10)...(nb.freq + 10) }
        let mid = WiFiAir.frequency(c, band: band)
        return (mid - nb.width / 2)...(mid + nb.width / 2)
    }

    private static let centers: [Int: [Int]] = [
        40: [38, 46, 54, 62, 102, 110, 118, 126, 134, 142, 151, 159, 167, 175],
        80: [42, 58, 106, 122, 138, 155, 171],
        160: [50, 114, 163],
    ]

    /// 5 GHz channels of the block of `width` MHz that contains `channel`.
    static func block(of channel: Int, width: Int) -> [Int]? {
        guard width > 20 else { return [channel] }
        let half = width / 10 - 2
        guard let c = centers[width]?.first(where: { abs($0 - channel) <= half }) else { return nil }
        return Array(stride(from: c - half, through: c + half, by: 4))
    }

    private static func blocks(width: Int, in all: [Int]) -> [[Int]] {
        guard width > 20 else { return all.map { [$0] } }
        let have = Set(all)
        return (centers[width] ?? []).compactMap { c in
            let half = width / 10 - 2
            let b = Array(stride(from: c - half, through: c + half, by: 4))
            return b.allSatisfy(have.contains) ? b : nil
        }
    }

    static func dbm(_ v: Int) -> String {
        v < 0 ? "−\(-v) дБм" : "\(v) дБм"
    }

    private static func networks(_ n: Int) -> String {
        let m10 = n % 10, m100 = n % 100
        let word = m10 == 1 && m100 != 11 ? "сеть" : ((2...4).contains(m10) && !(12...14).contains(m100) ? "сети" : "сетей")
        return "\(n) \(word)"
    }
}
