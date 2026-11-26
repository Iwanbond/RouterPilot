import SwiftUI

/// Tools that run on the router itself: which path a site takes, ping,
/// traceroute and a DNS lookup.
struct DiagnosticsView: View {
    @Environment(\.isCompactWidth) private var compact

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                PathCheckCard()
                NetToolsCard()
                DiagnosticReportCard()
            }
            .padding(compact ? 16 : 20)
        }
        .screenRefreshable()
    }
}

private struct PathCheckCard: View {
    @Environment(RouterService.self) private var service
    @State private var host = ""
    @State private var result: PathCheck?
    @State private var running = false

    var body: some View {
        Card(title: L("Как открывается сайт")) {
            Text(L("Покажет, пойдёт ли сайт через туннель или напрямую, и почему. Проверка делается правилами самого Wi‑Fi роутера."))
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                TextField(L("например, youtube.com"), text: $host)
                    .inputField(.domain)
                    .frame(maxWidth: 300)
                    .onSubmit { Task { await run() } }
                Button(L("Проверить")) { Task { await run() } }
                    .buttonStyle(.borderedProminent)
                    .disabled(cleanHost.isEmpty || running || service.connection != .connected)
                if running { ProgressView().controlSize(.small) }
            }
            if let r = result {
                Divider()
                if !r.resolved {
                    Label(L("Имя «\(r.host)» не нашлось в DNS. Проверьте написание."), systemImage: "questionmark.circle")
                        .foregroundStyle(.orange)
                } else {
                    let direct = r.hits.allSatisfy(\.direct)
                    let mixed = !direct && r.hits.contains(where: \.direct)
                    HStack(spacing: 10) {
                        Image(systemName: direct ? "arrow.up.right" : "lock.shield")
                            .font(.title2)
                            .foregroundStyle(direct ? .orange : .green)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(direct ? L("\(r.host) идёт напрямую через провайдера") : (mixed ? L("\(r.host): часть адресов напрямую, часть через туннель") : L("\(r.host) идёт через туннель")))
                                .fontWeight(.medium)
                            if !direct {
                                Text(tunnelNote(r.active)).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    ForEach(r.hits) { h in
                        HStack(alignment: .firstTextBaseline) {
                            Text(h.ip).font(.callout.monospaced()).frame(width: 130, alignment: .leading)
                            Text(h.title).font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    Text(L("Изменить путь сайта можно в разделе «\(rulesPlace)». Устройства с переключателем «Напрямую» идут мимо туннеля целиком, независимо от сайта."))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    #if os(iOS)
    private var rulesPlace: String { L("Туннели → Маршруты") }
    #else
    private var rulesPlace: String { L("Сайты и правила") }
    #endif

    private var cleanHost: String {
        var h = host.trimmingCharacters(in: .whitespaces).lowercased()
            .replacingOccurrences(of: "https://", with: "")
            .replacingOccurrences(of: "http://", with: "")
        h = h.split(separator: "/").first.map(String.init) ?? ""
        return h
    }

    private func tunnelNote(_ active: String) -> String {
        if let tunnel = service.status?.tunnels.first(where: { $0.id == active }) {
            return L("Сейчас работает \(tunnel.role.lowercased()) туннель (\(tunnel.id)).")
        }
        switch active {
        case "wan": return L("Сейчас туннели молчат: такой трафик идёт напрямую через zapret.")
        case "direct": return L("Сейчас включён режим «Без туннеля»: на деле трафик идёт напрямую.")
        case "": return L("Сейчас путь неизвестен.")
        default: return L("Сейчас работает туннель \(active).")
        }
    }

    private func run() async {
        let h = cleanHost
        guard !h.isEmpty else { return }
        running = true
        defer { running = false }
        result = await service.checkPath(h)
    }
}

private struct NetToolsCard: View {
    @Environment(RouterService.self) private var service
    @Environment(\.isCompactWidth) private var compact
    @State private var tool = "ping"
    @State private var host = ""
    @State private var via = ""
    @State private var output = ""
    @State private var running = false

    var body: some View {
        Card(title: L("Проверка связи с Wi‑Fi роутера")) {
            if compact {
                VStack(alignment: .leading, spacing: 8) {
                    toolPicker
                    if tool != "lookup" {
                        HStack {
                            Text(L("Через")).foregroundStyle(.secondary)
                            Spacer()
                            viaPicker.labelsHidden()
                        }
                        .font(.callout)
                    }
                }
            } else {
                HStack(spacing: 10) {
                    toolPicker.frame(width: 300)
                    if tool != "lookup" {
                        viaPicker.frame(maxWidth: 240)
                    }
                    Spacer()
                }
            }
            HStack {
                TextField(tool == "lookup" ? L("например, google.com") : L("например, 1.1.1.1"), text: $host)
                    .inputField(.domain)
                    .frame(maxWidth: 300)
                    .onSubmit { Task { await run() } }
                Button(L("Запустить")) { Task { await run() } }
                    .buttonStyle(.borderedProminent)
                    .disabled(host.trimmingCharacters(in: .whitespaces).isEmpty || running || service.connection != .connected)
                if running, !compact {
                    ProgressView().controlSize(.small)
                    runningNote
                }
            }
            if running, compact {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    runningNote
                }
            }
            Text(hint).font(.caption).foregroundStyle(.secondary)
            if !output.isEmpty {
                Group {
                    if compact {
                        Text(output)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        ScrollView(.horizontal) {
                            Text(output)
                                .font(.system(.callout, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .padding(10)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }

    private var toolPicker: some View {
        Picker("", selection: $tool) {
            Text("Ping").tag("ping")
            Text(L("Трассировка")).tag("trace")
            Text(L("DNS-запрос")).tag("lookup")
        }
        .pickerStyle(.segmented).labelsHidden()
    }

    private var viaPicker: some View {
        Picker(L("Через"), selection: $via) {
            Text(L("Как обычно")).tag("")
            let tunnels = service.status?.tunnels ?? []
            if tunnels.isEmpty {
                Text(service.status?.tunnelsMissingTitle ?? L("туннели не найдены")).tag("")
            } else {
                ForEach(tunnels) { tunnel in
                    Text("\(tunnel.role) (\(tunnel.id))").tag(tunnel.id)
                }
            }
            Text(L("Напрямую")).tag("wan")
        }
    }

    private var runningNote: some View {
        Text(tool == "trace" ? L("трассировка может идти до 40 с…") : L("жду ответа…"))
            .font(.caption).foregroundStyle(.secondary)
    }

    private var hint: String {
        switch tool {
        case "ping": return L("Есть ли связь и какая задержка. «Через основной туннель» быстро покажет, отвечает ли туннель, независимо от текущего режима.")
        case "trace": return L("Через какие узлы идут пакеты. Помогает понять, где именно обрывается связь.")
        default: return L("Какие адреса Wi‑Fi роутер отдаёт устройствам для этого имени (с учётом блокировки рекламы).")
        }
    }

    private func run() async {
        running = true
        defer { running = false }
        output = ""
        output = await service.diagnose(tool, host: host, via: tool == "lookup" ? "" : via) ?? ""
    }
}

private struct DiagnosticReportCard: View {
    @Environment(RouterService.self) private var service
    @State private var activeReport: DiagnosticReport?
    @State private var showReportSheet = false

    var body: some View {
        Card(title: L("Диагностический отчёт")) {
            Text(L("Сформировать подробный отчёт о состоянии Wi‑Fi роутера, сети и последних ошибках для отправки разработчикам или поддержки. Все пароли и ключи маскируются автоматически."))
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Button {
                    activeReport = service.generateDiagnosticReport()
                    showReportSheet = true
                } label: {
                    Label(L("Создать отчёт"), systemImage: "doc.text.magnifyingglass")
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .sheet(isPresented: $showReportSheet) {
            if let report = activeReport {
                DiagnosticReportSheet(report: report)
            }
        }
    }
}
