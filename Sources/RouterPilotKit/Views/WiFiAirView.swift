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
        Card(title: "Загрузка каналов", trailing: trailing) {
            if let r = radio, r.channel > 0 {
                content(r)
            } else if service.air == nil || measuring {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Слушаю эфир пару секунд…").foregroundStyle(.secondary)
                }
                .font(.callout)
            } else {
                Text("Сеть выключена: эфир на этом диапазоне не слушается.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .loadWhenConnected {
            if service.air.map({ Date().timeIntervalSince($0.loadedAt) > 60 }) ?? true { await measure() }
        }
    }

    private var trailing: String? {
        if measuring { return "замер…" }
        return service.air.map { "в \($0.loadedAt.formatted(.dateTime.hour().minute()))" }
    }

    @ViewBuilder
    private func content(_ r: WiFiAir.Radio) -> some View {
        let rec = r.recommendation()
        let bars = r.chart()
        let best = rec?.isCurrent == true

        chart(bars, best: best)
        if let s = selected, let bar = bars.first(where: { String($0.channel) == s }) {
            Text(Self.describe(bar)).font(.caption).foregroundStyle(.secondary)
        } else {
            legend(r, bars: bars, rec: rec, best: best)
        }

        if let rec {
            Label {
                Text(rec.reason).fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: rec.isCurrent ? "checkmark.circle.fill" : "arrow.right.circle.fill")
                    .foregroundStyle(.green)
            }
            .font(.callout)
        }

        ViewThatFits(in: .horizontal) {
            HStack { actions(r, rec: rec) }
            VStack(alignment: .leading, spacing: 8) { actions(r, rec: rec) }
        }
        .disabled(service.isBusy || measuring)
        .confirmationDialog("Перейти на канал \(rec?.channel ?? 0)?", isPresented: $askMove, titleVisibility: .visible) {
            if let rec {
                Button("Перейти на канал \(rec.channel)") {
                    Task { await service.applyRecommendation(rec, radio: id) }
                }
                .accessibilityIdentifier("wifi.air.move.confirm")
            }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text(moveNote(r, rec: rec))
        }
        .confirmationDialog("Просканировать все каналы \(r.bandTitle)?", isPresented: $askScan, titleVisibility: .visible) {
            Button("Сканировать") { Task { await service.scanAir(radio: id) } }
                .accessibilityIdentifier("wifi.air.scan.confirm")
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Роутер на несколько секунд обойдёт все каналы. Видеозвонки и игры на этом диапазоне могут на миг подвиснуть. Настройки не меняются.")
        }

        if !r.neighbours.isEmpty {
            Divider()
            neighbours(r)
        }
    }

    // MARK: Chart

    private func chart(_ bars: [WiFiAir.Radio.ChannelLoad], best: Bool) -> some View {
        let labelled = Set(bars.indices.filter { bars.count <= 14 || $0 % 4 == 0 }.map { String(bars[$0].channel) })
        return Chart(bars) { bar in
            // A free channel has no bar to colour, so its whole column is tinted.
            if bar.isRecommended || (best && bar.isCurrent) {
                RectangleMark(x: .value("Канал", String(bar.channel)), yStart: .value("", 0), yEnd: .value("", 100))
                    .foregroundStyle(Color.green.opacity(0.15))
                    .cornerRadius(3)
                    .accessibilityHidden(true)
            }
            BarMark(x: .value("Канал", String(bar.channel)), y: .value("Загрузка", max(bar.score, 3)))
                .foregroundStyle(color(bar, best: best))
                .cornerRadius(3)
                .opacity(selected == nil || selected == String(bar.channel) ? 1 : 0.45)
                .accessibilityLabel("Канал \(bar.channel)")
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

    private func color(_ bar: WiFiAir.Radio.ChannelLoad, best: Bool) -> Color {
        if !bar.allowed { return Color.secondary.opacity(0.15) }
        if bar.isRecommended || (best && bar.isCurrent) { return .green }
        if bar.isCurrent { return .accentColor }
        if bar.score >= 60 { return .orange }
        if bar.score >= 30 { return .yellow }
        return Color.secondary.opacity(0.4)
    }

    private func legend(_ r: WiFiAir.Radio, bars: [WiFiAir.Radio.ChannelLoad], rec: WiFiAir.Radio.Recommendation?, best: Bool) -> some View {
        FlowRow(spacing: 12) {
            if best {
                dot(.green, "Сейчас \(r.channel), \(rec?.measured == true ? "лучший" : "менять незачем")")
            } else {
                dot(.accentColor, "Сейчас \(r.channel)")
                if let rec { dot(.green, "Свободнее \(rec.channel)") }
            }
            if bars.contains(where: { !$0.isCurrent && !$0.isRecommended && $0.allowed && $0.score >= 30 }) {
                dot(.orange, "Заняты соседями")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private func dot(_ c: Color, _ text: String) -> some View {
        HStack(spacing: 4) {
            Circle().fill(c).frame(width: 8, height: 8)
            Text(text)
        }
    }

    @ViewBuilder
    private func actions(_ r: WiFiAir.Radio, rec: WiFiAir.Radio.Recommendation?) -> some View {
        if let rec, !rec.isCurrent {
            Button("Перейти на канал \(rec.channel)…") { askMove = true }
                .buttonStyle(.borderedProminent)
                .tint(.green)
                .accessibilityIdentifier("wifi.air.move")
        }
        if !r.scanned {
            Button("Сканировать все каналы…") { askScan = true }
                .accessibilityIdentifier("wifi.air.scan")
        }
        Button("Обновить") { Task { await measure() } }
            .accessibilityIdentifier("wifi.air.refresh")
    }

    private func moveNote(_ r: WiFiAir.Radio, rec: WiFiAir.Radio.Recommendation?) -> String {
        var s = "Wi‑Fi \(r.bandTitle) перейдёт на канал \(rec?.channel ?? 0)"
        if let rec, rec.width != r.width { s += " и ширину \(rec.width) МГц" }
        s += ". Устройства на этом диапазоне на несколько секунд отключатся и переподключатся сами. Если приложение потеряет роутер, старый канал вернётся сам."
        if rec?.dfs == true { s += " Канал с радаром (DFS): Wi‑Fi пропадёт примерно на минуту." }
        return s
    }

    private func measure() async {
        measuring = true
        await service.loadAir()
        measuring = false
    }

    static func describe(_ bar: WiFiAir.Radio.ChannelLoad) -> String {
        var parts = ["Канал \(bar.channel)"]
        if !bar.allowed { parts.append("недоступен в этой стране") }
        parts.append(bar.networks == 0 ? "соседей не слышно" : "сетей: \(bar.networks)" + (bar.strongest.map { ", сильнейшая \(WiFiAir.Radio.dbm($0))" } ?? ""))
        if let busy = bar.airBusy { parts.append("эфир занят другими на \(busy)%") }
        if bar.dfs { parts.append("радар (DFS)") }
        return parts.joined(separator: " · ")
    }

    // MARK: Neighbours

    @ViewBuilder
    private func neighbours(_ r: WiFiAir.Radio) -> some View {
        let all = r.neighbours
        let shown = showAllNeighbours ? all : Array(all.prefix(5))
        Text("Соседние сети · \(all.count)").font(.subheadline.weight(.semibold))
        ForEach(shown) { nb in
            HStack(spacing: 10) {
                Image(systemName: "wifi", variableValue: Double(min(max(nb.signal + 90, 0), 40)) / 40)
                    .foregroundStyle(.secondary)
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 1) {
                    Text(nb.hidden ? "Скрытая сеть" : nb.ssid)
                        .foregroundStyle(nb.hidden ? .secondary : .primary)
                        .lineLimit(1)
                    Text("канал \(nb.primary) · \(nb.width) МГц")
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
            Button(showAllNeighbours ? "Свернуть" : "Показать все \(all.count)") {
                withAnimation { showAllNeighbours.toggle() }
            }
            .font(.callout)
            .accessibilityIdentifier("wifi.air.neighbours.more")
        }
        if !r.scanned {
            Text("Видны только сети, которые роутер слышит на своём канале. Остальные появятся после сканирования.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
