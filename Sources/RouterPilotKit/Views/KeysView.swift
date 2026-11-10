import SwiftUI
import UniformTypeIdentifiers

/// VPN page: both tunnels, the configs stored on the router, and switching
/// between them. A config file is read once, sent to the router and stays
/// there; the app itself keeps nothing.
struct KeysView: View {
    @Environment(RouterService.self) private var service
    @Environment(\.isCompactWidth) private var compact
    @State private var importing = false
    @State private var importMode: ImportMode = .store
    @State private var pending: (config: AWGConfig, name: String)?
    @State private var readError: String?
    @State private var confirmUse: (key: SavedKey, iface: String)?
    @State private var confirmDelete: SavedKey?
    @State private var loaded = false

    enum ImportMode {
        case apply(String)   // put on this tunnel right away
        case store           // just save on the router
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                AdaptiveStack {
                    let tunnels = service.status?.tunnels ?? []
                    if tunnels.isEmpty {
                        Card(title: "Туннели") {
                            Text(service.status?.tunnelsMissingTitle ?? "Туннели не настроены")
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        ForEach(tunnels) { t in
                            tunnelCard(t)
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
                            Text("Конфигурация записана, но сервер не отвечает. Программа-сторож не станет использовать этот туннель, пока нет рукопожатия.")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                    }
                }

                savedCard

                if let readError {
                    Label(readError, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
            }
            .pagePadding()
        }
        .task {
            if service.connection == .connected, !loaded { await service.loadKeys(); loaded = true }
        }
        .onChange(of: service.connection) { _, new in
            if new == .connected, !loaded { Task { await service.loadKeys(); loaded = true } }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item]) { result in
            switch result {
            case .success(let url): readConfig(url)
            case .failure(let e): readError = e.localizedDescription
            }
        }
        .sheet(isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } })) {
            if let p = pending {
                switch importMode {
                case .apply(let iface):
                    ConfirmKeySheet(title: "Поставить эту конфигурацию на \(ifaceName(iface)) туннель?",
                                    rows: rows(for: p.config, file: p.name), isPrimary: isPrimary(iface), action: "Поставить") {
                        let cfg = p.config, name = p.name
                        pending = nil
                        Task { await service.applyKey(cfg, to: iface, originalName: name) }
                    } cancel: { pending = nil }
                case .store:
                    ConfirmKeySheet(title: "Сохранить конфигурацию на роутере?",
                                    rows: rows(for: p.config, file: p.name), isPrimary: false, action: "Сохранить") {
                        let cfg = p.config, name = p.name
                        pending = nil
                        Task { await service.saveKeyOnly(cfg, originalName: name) }
                    } cancel: { pending = nil }
                }
            }
        }
        .sheet(isPresented: Binding(get: { confirmUse != nil }, set: { if !$0 { confirmUse = nil } })) {
            if let c = confirmUse {
                ConfirmKeySheet(title: "Переключить \(ifaceName(c.iface)) туннель на «\(c.key.title)»?",
                                rows: [("Сервер", c.key.endpoint), ("Адрес в туннеле", c.key.address)],
                                isPrimary: isPrimary(c.iface), action: "Переключить") {
                    let k = c.key, i = c.iface
                    confirmUse = nil
                    Task { await service.useKey(k, on: i) }
                } cancel: { confirmUse = nil }
            }
        }
        .confirmationDialog(
            confirmDelete.map { "Удалить «\($0.title)» с роутера?" } ?? "",
            isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } }),
            titleVisibility: .visible
        ) {
            Button("Удалить", role: .destructive) {
                if let k = confirmDelete { Task { await service.deleteKey(k) } }
                confirmDelete = nil
            }
            Button("Отмена", role: .cancel) { confirmDelete = nil }
        } message: {
            Text("Файл конфигурации будет удалён. Если понадобится снова — придётся добавить его заново.")
        }
    }

    // MARK: Cards

    private func tunnelCard(_ t: TunnelStatus) -> some View {
        let current = service.savedKeys.first { $0.activeOn.contains(t.id) }
        let alive = service.status?.tunnelAlive(t.id) ?? t.alive
        let pending = service.status?.tunnelProbePending(t.id) == true
        return Card(title: "\(t.role) туннель", trailing: t.id) {
            if t.present {
                HStack(spacing: 8) {
                    StatusDot(ok: alive, neutral: pending)
                    Text(alive ? "Живой" : (pending ? "Проверяется" : "Не отвечает")).fontWeight(.medium)
                    Spacer()
                }
                row("Конфигурация", current?.title ?? "не из сохранённых")
                row("Сервер", t.endpoint)
                row("Адрес", t.address)
                row("Рукопожатие", t.handshakeAge.map { "\(Format.age($0)) назад" } ?? "не было")
            } else {
                Text("Не настроен").foregroundStyle(.secondary)
            }
            HStack {
                Button {
                    importMode = .apply(t.id)
                    importing = true
                } label: {
                    Label("Из файла…", systemImage: "doc.badge.plus")
                }
                Button {
                    Task { await service.restartTunnel(t.id) }
                } label: {
                    Label("Перезапустить", systemImage: "arrow.triangle.2.circlepath")
                }
                .disabled(!t.present)
            }
            .disabled(service.connection != .connected || service.isBusy)
            .padding(.top, 4)
        }
    }

    private var savedCard: some View {
        Card(title: "Сохранённые конфигурации", trailing: "на роутере, /etc/vpnsplit/secrets") {
            Text("Любую из них можно поставить на выбранный туннель одной кнопкой. Текущая конфигурация туннеля перед заменой сохраняется автоматически.")
                .font(.callout).foregroundStyle(.secondary)
            if service.savedKeys.isEmpty {
                Text(loaded ? "Пока ничего не сохранено." : "Загружаю…").foregroundStyle(.secondary)
            }
            ForEach(service.savedKeys) { k in
                Group {
                    if compact {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(alignment: .firstTextBaseline, spacing: 12) { keyIcon(k); keyInfo(k) }
                            HStack(spacing: 10) { keyActions(k) }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .padding(.leading, 30)
                        }
                    } else {
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            keyIcon(k)
                            keyInfo(k)
                            Spacer()
                            keyActions(k)
                        }
                    }
                }
                .disabled(service.connection != .connected || service.isBusy)
                .padding(.vertical, 3)
                Divider()
            }
            Button {
                importMode = .store
                importing = true
            } label: {
                Label("Добавить конфигурацию…", systemImage: "plus")
            }
            .disabled(service.connection != .connected || service.isBusy)
        }
    }

    private func keyIcon(_ k: SavedKey) -> some View {
        Image(systemName: k.activeOn.isEmpty ? "doc.text" : "checkmark.seal.fill")
            .foregroundStyle(k.activeOn.isEmpty ? Color.secondary : Color.green)
            .frame(width: 18)
    }

    private func keyInfo(_ k: SavedKey) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(k.title).fontWeight(.medium)
                ForEach(k.activeOn, id: \.self) { i in
                    Text(ifaceName(i))
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Color.green.opacity(0.18), in: Capsule())
                }
            }
            ViewThatFits(in: .horizontal) {
                Text("\(k.endpoint)  ·  \(k.address)").fixedSize()
                VStack(alignment: .leading, spacing: 1) {
                    Text(k.endpoint)
                    Text(k.address)
                }
            }
            .font(.caption.monospaced()).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func keyActions(_ k: SavedKey) -> some View {
        let tunnels = service.status?.tunnels ?? []
        ForEach(tunnels) { t in
            Button("→ \(t.role.lowercased())") { confirmUse = (k, t.id) }
                .disabled(k.activeOn.contains(t.id))
        }
        Button {
            confirmDelete = k
        } label: {
            Image(systemName: "trash")
        }
        .buttonStyle(.borderless)
        .disabled(!k.activeOn.isEmpty)
        .help(k.activeOn.isEmpty ? "Удалить с роутера" : "Используется — удалить нельзя")
    }

    // MARK: Helpers

    private func isPrimary(_ iface: String?) -> Bool {
        guard let iface else { return false }
        return service.status?.tunnels.first?.id == iface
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

    private func rows(for c: AWGConfig, file: String) -> [(String, String)] {
        [
            ("Файл", file),
            ("Сервер", c.endpoint),
            ("Адрес в туннеле", c.address),
            ("Параметры AWG", "Jc \(c.jc)" + (c.hasHeaderKey ? ", защита заголовка" : "")),
            ("Ключи", c.hasPresharedKey ? "приватный, пира, preshared" : "приватный, пира"),
        ]
    }

    private func ifaceName(_ i: String) -> String {
        if let t = service.status?.tunnels.first(where: { $0.id == i }) {
            return t.role.lowercased()
        }
        return i
    }

    private func row(_ k: String, _ v: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(k).foregroundStyle(.secondary)
            Spacer()
            Text(v).textSelection(.enabled).multilineTextAlignment(.trailing)
        }
        .font(.callout)
    }
}

struct ConfirmKeySheet: View {
    let title: String
    let rows: [(String, String)]
    let isPrimary: Bool
    let action: String
    let confirm: () -> Void
    let cancel: () -> Void

    init(title: String, rows: [(String, String)], isPrimary: Bool = false, action: String, confirm: @escaping () -> Void, cancel: @escaping () -> Void) {
        self.title = title
        self.rows = rows
        self.isPrimary = isPrimary
        self.action = action
        self.confirm = confirm
        self.cancel = cancel
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.title3.weight(.semibold))
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, r in
                    GridRow {
                        Text(r.0).foregroundStyle(.secondary)
                        Text(r.1).monospaced().lineLimit(2).truncationMode(.middle)
                    }
                }
            }
            if isPrimary {
                Label("Основной туннель перезапустится, интернет пропадёт на несколько секунд.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            HStack {
                Spacer()
                Button("Отмена", action: cancel).keyboardShortcut(.cancelAction)
                Button(action, action: confirm).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        #if os(macOS)
        .frame(width: 480)
        #else
        .presentationDetents([.medium, .large])
        #endif
    }
}
