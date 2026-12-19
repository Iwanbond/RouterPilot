import SwiftUI

/// Tools that run on the router itself: which path a site takes, ping,
/// traceroute and a DNS lookup.
struct DiagnosticsView: View {
    @Environment(\.isCompactWidth) private var compact

    var body: some View {
        ScrollView {
            ThemedGlassContainer(spacing: 16) {
                VStack(alignment: .leading, spacing: 16) {
                    PathCheckCard()
                    NetToolsCard()
                    DiagnosticReportCard()
                }
                .padding(compact ? 16 : 20)
            }
        }
        .screenRefreshable()
    }
}

private struct PathCheckCard: View {
    @Environment(RouterService.self) private var service
    @State private var host = ""
    @State private var result: PathCheck?
    @State private var running = false

    private var hasAnyVPN: Bool {
        !(service.status?.vpns ?? []).isEmpty
    }

    var body: some View {
        Card(title: L("Как открывается сайт")) {
            Text(hasAnyVPN
                ? L("Покажет, пойдёт ли сайт через VPN или напрямую, и почему. Проверка делается правилами самого Wi‑Fi роутера.")
                : L("Покажет, по какому пути и на какие IP-адреса открывается сайт на Wi‑Fi роутере."))
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                TextField("", text: $host)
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
                    Label(
                        r.noResolveMessage(hasVPN: hasAnyVPN),
                        systemImage: r.resolveFailure == .nxdomain ? "questionmark.circle" : "exclamationmark.triangle"
                    )
                    .foregroundStyle(.orange)
                } else {
                    let vpns = service.status?.vpns ?? []
                    let pres = r.presentation(vpns: vpns)
                    HStack(spacing: 10) {
                        Image(systemName: pres.iconName)
                            .font(.title2)
                            .foregroundStyle(pres.isDirect ? .orange : .green)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(pres.title)
                                .fontWeight(.medium)
                            if let subtitle = pres.subtitle {
                                Text(subtitle).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    if hasAnyVPN {
                        let reasons = r.hits.map { h in
                            h.reason(listName: r.matchedListName(
                                for: h.verdict,
                                builtinDomains: service.builtinDomains
                            ))
                        }
                        if let commonReason = reasons.first, Set(reasons).count == 1 {
                            Text(commonReason)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                ForEach(r.hits) { h in
                                    Text(h.ip)
                                        .font(.callout.monospaced())
                                        .sensitiveAddress(h.ip)
                                }
                            }
                        } else {
                            ForEach(Array(zip(r.hits, reasons)), id: \.0.id) { h, reason in
                                HStack(alignment: .firstTextBaseline) {
                                    Text(h.ip)
                                        .font(.callout.monospaced())
                                        .sensitiveAddress(h.ip)
                                        .frame(minWidth: 130, alignment: .leading)
                                    Text(reason).font(.callout).foregroundStyle(.secondary)
                                }
                            }
                        }
                        Text(L("Изменить путь сайта можно в разделе «\(rulesPlace)». Устройства с переключателем «Напрямую» идут мимо VPN целиком, независимо от сайта."))
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(r.hits) { h in
                                Text(h.ip)
                                    .font(.callout.monospaced())
                                    .sensitiveAddress(h.ip)
                            }
                        }
                        Text(L("Изменить путь сайта можно в разделе «\(rulesPlace)»."))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    #if os(iOS)
    private var rulesPlace: String { L("VPN → Маршруты") }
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
                TextField("", text: $host)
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

    private var raisedVPNs: [VPNStatus] {
        guard RouterStatus.vpnPresenceState(for: service.status, fromCache: service.statusFromCache) == .raised else {
            return []
        }
        return (service.status?.vpns ?? []).filter(\.present)
    }

    private var viaPicker: some View {
        Picker(L("Через"), selection: $via) {
            Text(L("Автоматически")).tag("")
            ForEach(raisedVPNs) { vpn in
                Text("\(vpn.role) VPN (\(vpn.id))").tag(vpn.id)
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
        case "ping":
            if let primary = raisedVPNs.first {
                return L("Есть ли связь и какая задержка. Выбор «\(primary.role) VPN (\(primary.id))» быстро покажет, отвечает ли VPN, независимо от текущего режима.")
            }
            return L("Есть ли связь и какая задержка.")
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
