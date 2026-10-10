import SwiftUI
import UniformTypeIdentifiers

struct KeysView: View {
    @Environment(RouterService.self) private var service
    @State private var importing = false
    @State private var targetIface = "awg1"
    @State private var pending: (config: AWGConfig, name: String)?
    @State private var readError: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Выберите файл .conf от провайдера VPN. Ключ уедет на роутер и сохранится там, в приложении он не остаётся.")
                    .foregroundStyle(.secondary)

                HStack(alignment: .top, spacing: 16) {
                    ForEach(service.status?.tunnels ?? placeholderTunnels) { t in
                        Card(title: "\(t.role) · \(t.id)") {
                            if t.present {
                                HStack(spacing: 8) {
                                    StatusDot(ok: t.alive)
                                    Text(t.alive ? "Живой" : "Не отвечает")
                                    Spacer()
                                }
                                Text(t.endpoint).font(.callout.monospaced())
                                Text(t.handshakeText).font(.callout).foregroundStyle(.secondary)
                            } else {
                                Text("Не настроен").foregroundStyle(.secondary)
                            }
                            Button {
                                targetIface = t.id
                                importing = true
                            } label: {
                                Label("Заменить ключ…", systemImage: "key.horizontal")
                            }
                            .disabled(service.connection != .connected || service.isBusy)
                            .padding(.top, 4)
                        }
                    }
                }

                if let r = service.keyResult {
                    Card(title: "Результат") {
                        HStack(spacing: 8) {
                            StatusDot(ok: r.ok)
                            Text(r.ok ? "Туннель \(r.iface) поднялся" : "Туннель \(r.iface) не получил рукопожатие")
                                .fontWeight(.medium)
                        }
                        Text("Сервер \(r.endpoint), адрес \(r.address).").font(.callout)
                        if !r.ok {
                            Text("Ключ записан, но сервер не отвечает. Сторож на этот туннель не переключится, пока нет рукопожатия.")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                    }
                }

                Card(title: "Что произойдёт") {
                    Text("Туннель перезапустится с новым ключом. Если меняется основной, интернет пропадёт секунд на десять. Старый конфиг роутера сохраняется в /root/pilot-backups.")
                        .font(.callout).foregroundStyle(.secondary)
                }

                if let readError {
                    Label(readError, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
            }
            .padding(20)
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item]) { result in
            switch result {
            case .success(let url):
                readConfig(url)
            case .failure(let e):
                readError = e.localizedDescription
            }
        }
        .sheet(isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } })) {
            if let p = pending {
                ConfirmKeySheet(config: p.config, fileName: p.name, iface: targetIface) {
                    let cfg = p.config
                    let name = p.name
                    pending = nil
                    Task { await service.applyKey(cfg, to: targetIface, originalName: name) }
                } cancel: {
                    pending = nil
                }
            }
        }
    }

    private func readConfig(_ url: URL) {
        readError = nil
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .utf8) else {
            readError = "Не удалось прочитать файл."
            return
        }
        let cfg = AWGConfig.parse(text)
        guard cfg.isComplete else {
            readError = "Это не похоже на конфиг AmneziaWG: " + cfg.problems.joined(separator: ", ") + "."
            return
        }
        pending = (cfg, url.lastPathComponent)
    }

    private var placeholderTunnels: [TunnelStatus] {
        [("awg0", "Основной"), ("awg1", "Запасной")].map {
            TunnelStatus(id: $0.0, role: $0.1, present: false, endpoint: "", address: "", handshakeAge: nil, probeOK: false, rx: "", tx: "")
        }
    }
}

struct ConfirmKeySheet: View {
    let config: AWGConfig
    let fileName: String
    let iface: String
    let confirm: () -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Поставить этот ключ на \(iface == "awg0" ? "основной" : "запасной") туннель?")
                .font(.title3.weight(.semibold))
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                GridRow { Text("Файл").foregroundStyle(.secondary); Text(fileName) }
                GridRow { Text("Сервер").foregroundStyle(.secondary); Text(config.endpoint).monospaced() }
                GridRow { Text("Адрес в туннеле").foregroundStyle(.secondary); Text(config.address).monospaced() }
                GridRow { Text("Параметры AWG").foregroundStyle(.secondary); Text("Jc \(config.jc)" + (config.hasHeaderKey ? ", защита заголовка" : "")) }
                GridRow { Text("Ключи").foregroundStyle(.secondary); Text(config.hasPresharedKey ? "приватный, пира, preshared" : "приватный, пира") }
            }
            if iface == "awg0" {
                Label("Основной туннель перезапустится, интернет пропадёт на несколько секунд.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            HStack {
                Spacer()
                Button("Отмена", action: cancel).keyboardShortcut(.cancelAction)
                Button("Поставить", action: confirm).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 460)
    }
}
