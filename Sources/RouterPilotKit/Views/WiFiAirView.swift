import SwiftUI
import Charts

/// How crowded each channel of one Wi‑Fi band is, which one is freer, and
/// the neighbouring networks the radio hears.
struct ChannelLoadCard: View {
    @Environment(RouterService.self) private var service
    let id: Int
    @State private var measuring = false
    @State private var selected: String?
    @State private var askMove = false
    @State private var askScan = false
    @State private var showAllNeighbours = false

    private var radio: WiFiAir.Radio? { service.air?.radios.first { $0.id == id } }

    var body: some View {
        Card(title: L("ЗАГРУЗКА КАНАЛОВ"), trailing: trailing) {
            if let r = radio, r.channel > 0 {
                content(r)
            } else if service.air == nil || measuring {
                HStack(spacing: 10) {
                    ProgressView()
                    Text(L("Слушаю эфир пару секунд…")).foregroundStyle(.secondary)
                }
                .font(.callout)
            } else {
                Text(L("Сеть выключена: эфир на этом диапазоне не слушается."))
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .loadWhenConnected {
            if service.air.map({ Date().timeIntervalSince($0.loadedAt) > 60 }) ?? true { await measure() }
        }
    }

    private var trailing: String? {
        if measuring { return L("замер…") }
        return service.air.map { L("в \($0.loadedAt.formatted(.dateTime.hour().minute()))") }
    }

    @ViewBuilder
    private func content(_ r: WiFiAir.Radio) -> some View {
        let rec = r.recommendation()
        let bars = r.chart()

        chart(bars)
        if let s = selected, let bar = bars.first(where: { String($0.channel) == s }) {
            Text(Self.describe(bar)).font(.caption).foregroundStyle(.secondary)
        } else {
            legend(r, bars: bars, rec: rec)
        }

        if let rec, rec.isCurrent {
            Label {
                Text(rec.reason).fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            }
            .font(.callout)
        }

        VStack(spacing: 10) {
            if let rec, !rec.isCurrent {
                Button {
                    askMove = true
                } label: {
                    Text(L("Перейти на канал \(rec.channel)"))
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .buttonBorderShape(.roundedRectangle(radius: 14))
                .accessibilityIdentifier("wifi.air.move")
            }

            HStack {
                if !r.scanned {
                    Button(L("Сканировать все каналы…")) { askScan = true }
                        .accessibilityIdentifier("wifi.air.scan")
                }
                Spacer()
                Button(L("Обновить")) { Task { await measure() } }
                    .accessibilityIdentifier("wifi.air.refresh")
            }
            .font(.callout)
        }
        .disabled(service.isBusy || measuring)
        .confirmationDialog(L("Перейти на канал \(rec?.channel ?? 0)?"), isPresented: $askMove, titleVisibility: .visible) {
            if let rec {
                Button(L("Перейти на канал \(rec.channel)")) {
                    Task { await service.applyRecommendation(rec, radio: id) }
                }
                .accessibilityIdentifier("wifi.air.move.confirm")
            }
            Button(L("Отмена"), role: .cancel) {}
        } message: {
            Text(moveNote(r, rec: rec))
        }
        .confirmationDialog(L("Просканировать все каналы \(r.bandTitle)?"), isPresented: $askScan, titleVisibility: .visible) {
            Button(L("Сканировать")) { Task { await service.scanAir(radio: id) } }
                .accessibilityIdentifier("wifi.air.scan.confirm")
            Button(L("Отмена"), role: .cancel) {}
        } message: {
            Text(L("Wi‑Fi Роутер на несколько секунд обойдёт все каналы. Видеозвонки и игры на этом диапазоне могут на миг подвиснуть. Настройки не меняются."))
        }

        if !r.neighbours.isEmpty {
            Divider()
            neighbours(r)
        }
    }

    // MARK: Chart

    private func chart(_ bars: [WiFiAir.Radio.ChannelLoad]) -> some View {
        let labelled = Set(bars.indices.filter { bars.count <= 14 || $0 % 4 == 0 }.map { String(bars[$0].channel) })
        return Chart(bars) { bar in
            BarMark(x: .value(L("Канал"), String(bar.channel)), y: .value(L("Загрузка"), max(bar.score, 6)))
                .foregroundStyle(color(bar))
                .clipShape(.rect(cornerRadius: 4))
                .opacity(selected == nil || selected == String(bar.channel) ? 1 : 0.45)
                .accessibilityLabel(L("Канал \(bar.channel)"))
                .accessibilityValue(Self.describe(bar))
        }
        .chartYScale(domain: 0...100)
        .chartYAxis {
            AxisMarks(position: .leading, values: [0, 50, 100]) { v in
                AxisGridLine().foregroundStyle(Color.primary.opacity(0.08))
                AxisValueLabel {
                    if let n = v.as(Int.self) { Text("\(n)%").font(.caption2) }
                }
            }
        }
        .chartXAxis {
            AxisMarks { v in
                AxisValueLabel(collisionResolution: .disabled) {
                    if let s = v.as(String.self), labelled.contains(s) { Text(s).font(.caption2) }
                }
            }
        }
        .chartXSelection(value: $selected)
        .chartPlotStyle { $0.background(.clear) }
        .frame(height: 150)
        .accessibilityIdentifier("wifi.air.chart")
    }

    private func color(_ bar: WiFiAir.Radio.ChannelLoad) -> Color {
        if !bar.allowed { return Color.secondary.opacity(0.15) }
        if bar.isCurrent { return .accentColor }
        if bar.isRecommended { return .green }
        if bar.score > 0 || bar.networks > 0 { return .orange }
        return Color.secondary.opacity(0.3)
    }

    private func legend(_ r: WiFiAir.Radio, bars: [WiFiAir.Radio.ChannelLoad], rec: WiFiAir.Radio.Recommendation?) -> some View {
        FlowRow(spacing: 12) {
            dot(.accentColor, L("Сейчас \(r.channel)"))
            if let rec, !rec.isCurrent {
                dot(.green, L("Свободнее \(rec.channel)"))
            }
            if bars.contains(where: { !$0.isCurrent && !$0.isRecommended && $0.allowed && ($0.score > 0 || $0.networks > 0) }) {
                dot(.orange, L("Заняты соседями"))
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private func dot(_ c: Color, _ text: String) -> some View {
        HStack(spacing: 5) {
            Circle().fill(c).frame(width: 8, height: 8)
            Text(text)
        }
    }


    private func moveNote(_ r: WiFiAir.Radio, rec: WiFiAir.Radio.Recommendation?) -> String {
        let ch = rec?.channel ?? 0
        var s = if let rec, rec.width != r.width {
            L("Wi‑Fi \(r.bandTitle) перейдёт на канал \(ch) и ширину \(rec.width) МГц.")
        } else {
            L("Wi‑Fi \(r.bandTitle) перейдёт на канал \(ch).")
        }
        s += " " + L("Устройства на этом диапазоне на несколько секунд отключатся и переподключатся сами. Если приложение потеряет Wi‑Fi роутер, старый канал вернётся сам.")
        if rec?.dfs == true { s += " " + L("Канал с радаром (DFS): Wi‑Fi пропадёт примерно на минуту.") }
        return s
    }

    private func measure() async {
        measuring = true
        await service.loadAir()
        measuring = false
    }

    static func describe(_ bar: WiFiAir.Radio.ChannelLoad) -> String {
        var parts = [L("Канал \(bar.channel)")]
        if !bar.allowed { parts.append(L("недоступен в этой стране")) }
        let netInfo = if bar.networks == 0 {
            L("соседей не слышно")
        } else if let strongest = bar.strongest {
            L("сетей: \(bar.networks), сильнейшая \(WiFiAir.Radio.dbm(strongest))")
        } else {
            L("сетей: \(bar.networks)")
        }
        parts.append(netInfo)
        if let busy = bar.airBusy { parts.append(L("эфир занят другими на \(busy)%")) }
        if bar.dfs { parts.append(L("радар (DFS)")) }
        return parts.joined(separator: " · ")
    }

    // MARK: Neighbours

    @ViewBuilder
    private func neighbours(_ r: WiFiAir.Radio) -> some View {
        let all = r.neighbours
        let shown = showAllNeighbours ? all : Array(all.prefix(5))
        Text(L("Соседние сети · \(all.count)")).font(.subheadline.weight(.semibold))
        ForEach(shown) { nb in
            HStack(spacing: 10) {
                Image(systemName: "wifi", variableValue: Double(min(max(nb.signal + 90, 0), 40)) / 40)
                    .foregroundStyle(.secondary)
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 1) {
                    Text(nb.hidden ? L("Скрытая сеть") : nb.ssid)
                        .foregroundStyle(nb.hidden ? .secondary : .primary)
                        .lineLimit(1)
                    Text(L("канал \(nb.primary) · \(nb.width) МГц"))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text(WiFiAir.Radio.dbm(nb.signal))
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    .fixedSize()
            }
            .font(.callout)
            .accessibilityElement(children: .combine)
        }
        if all.count > 5 {
            Button(showAllNeighbours ? L("Свернуть") : L("Показать все \(all.count)")) {
                withAnimation { showAllNeighbours.toggle() }
            }
            .font(.callout)
            .accessibilityIdentifier("wifi.air.neighbours.more")
        }
        if !r.scanned {
            Text(L("Видны только сети, которые Wi‑Fi роутер слышит на своём канале. Остальные появятся после сканирования."))
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
