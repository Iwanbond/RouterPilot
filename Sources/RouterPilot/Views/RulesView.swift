import SwiftUI

/// Every device in the house: route it around the tunnel, cut its internet,
/// give it a name.
struct DevicesView: View {
    @Environment(RouterService.self) private var service
    @State private var filter = ""
    @State private var onlineOnly = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                TextField("Поиск по имени или адресу", text: $filter)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 260)
                Toggle("Только в сети", isOn: $onlineOnly).toggleStyle(.checkbox)
                Spacer()
                Text(summary).font(.caption).foregroundStyle(.secondary)
            }
            .padding(.leading, 20).padding(.trailing, 50).padding(.top, 20).padding(.bottom, 8)
            Text("«Напрямую» — устройство целиком идёт мимо туннеля. «Интернет» — выключить устройству выход в интернет (локальная сеть остаётся). Оба переключателя действуют сразу: открытые соединения сбрасываются, на устройстве достаточно обновить страницу. Имя меняется двойным щелчком — заодно за устройством закрепится адрес (список — в разделе «Локальная сеть»).")
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20).padding(.bottom, 4)

            List {
                ForEach(shown) { d in
                    DeviceRow(device: d)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.visible)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .listRowSeparatorTint(Color.primary.opacity(0.08))
            .overlay {
                if service.devices.isEmpty {
                    ContentUnavailableView("Список пуст", systemImage: "network", description: Text("Подключитесь к роутеру и нажмите «Обновить»."))
                } else if shown.isEmpty {
                    ContentUnavailableView.search(text: filter)
                }
            }
        }
        .loadWhenConnected { await service.loadSplit() }
    }

    private var shown: [LANDevice] {
        let q = filter.trimmingCharacters(in: .whitespaces).lowercased()
        return service.devices.filter { d in
            (!onlineOnly || d.online)
                && (q.isEmpty || d.displayName.lowercased().contains(q) || d.ip.contains(q) || d.mac.lowercased().contains(q))
        }
    }

    private var summary: String {
        let all = service.devices
        var s = "всего \(all.count), в сети \(all.filter(\.online).count)"
        let direct = all.filter(\.bypass).count
        let blocked = all.filter(\.blocked).count
        if direct > 0 { s += ", напрямую \(direct)" }
        if blocked > 0 { s += ", без интернета \(blocked)" }
        if let t = service.devicesRefreshedAt { s += " · обновлено " + t.formatted(date: .omitted, time: .shortened) }
        return s
    }
}

/// Per-site rules that apply to every device, and what goes direct on its own.
struct RulesView: View {
    @Environment(RouterService.self) private var service
    @State private var directDraft: [String] = []
    @State private var vpnDraft: [String] = []
    @State private var newDirect = ""
    @State private var newVPN = ""

    var body: some View {
        domains
            .loadWhenConnected { await reload() }
            .onChange(of: service.devicesRefreshedAt) { _, _ in
                if !dirty {
                    directDraft = service.domains
                    vpnDraft = service.vpnDomains
                }
            }
    }

    private func reload() async {
        await service.loadSplit()
        directDraft = service.domains
        vpnDraft = service.vpnDomains
    }

    // MARK: Domains

    private var dirty: Bool { directDraft != service.domains || vpnDraft != service.vpnDomains }

    private var domains: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Правило для сайта действует на все устройства сразу. Домен покрывает и все поддомены: «example.com» включает «www.example.com», «cdn.example.com» и т. д. Проверить, как сейчас открывается сайт, можно в разделе «Диагностика».")
                    .font(.callout).foregroundStyle(.secondary)
                    .padding(.trailing, 30)
                HStack(alignment: .top, spacing: 16) {
                    domainList(
                        title: "Напрямую, мимо VPN",
                        icon: "arrow.up.right", tint: .orange,
                        hint: "Для сервисов, которые не любят зарубежный адрес: банки, госуслуги, маркетплейсы, стриминг с региональной подпиской.",
                        draft: $directDraft, field: $newDirect
                    )
                    domainList(
                        title: "Через VPN принудительно",
                        icon: "lock.shield", tint: .green,
                        hint: "Для сайтов, которые по адресу попадают в «российский» список и идут напрямую, хотя должны идти через туннель. Например, если сайт лежит на российском хостинге, но у провайдера заблокирован.",
                        draft: $vpnDraft, field: $newVPN
                    )
                }
                HStack {
                    if dirty {
                        Text("Есть несохранённые изменения").font(.callout).foregroundStyle(.orange)
                    }
                    Spacer()
                    Button("Отменить") { directDraft = service.domains; vpnDraft = service.vpnDomains }
                        .disabled(!dirty)
                    Button("Сохранить на роутер") {
                        Task { await service.saveDomainLists(direct: directDraft, vpn: vpnDraft) }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!dirty || service.isBusy)
                }
                if !service.builtinDomains.isEmpty {
                    Card(title: "Встроенные правила", trailing: "менять из приложения нельзя") {
                        Text("Эти имена идут напрямую всегда — они прописаны в роутере отдельно (PlayStation Network, чтобы загрузки игр не упирались в туннель).")
                            .font(.callout).foregroundStyle(.secondary)
                        Text(service.builtinDomains.joined(separator: "  ·  "))
                            .font(.callout.monospaced()).textSelection(.enabled)
                    }
                }
                HStack(alignment: .top, spacing: 16) {
                    Card(title: "Что идёт напрямую само") {
                        Bullet("Все российские сети — список адресов обновляется каждую ночь.")
                        Bullet("Почта: IMAP, POP3, SMTP (порты 143, 993, 995, 465, 587) — туннель эти порты не пропускает.")
                        Bullet("Устройства с переключателем «Напрямую» в разделе «Устройства».")
                        Bullet("Сайты из списка «Напрямую» выше и встроенные правила.")
                        Bullet("Всё остальное идёт в активный туннель AmneziaWG.")
                    }
                    Card(title: "Как работает DNS") {
                        Bullet("Зоны .ru, .su, .рф резолвятся через российские серверы напрямую.")
                        Bullet("Остальные имена — через туннель сразу у нескольких служб; один мёртвый резолвер ничего не ломает.")
                        Bullet("Если оба туннеля упали, все имена временно идут через российские серверы.")
                        Bullet("Серверы меняются в разделе «DNS и реклама».")
                    }
                }
            }
            .padding(20)
        }
    }

    private func domainList(title: String, icon: String, tint: Color, hint: String, draft: Binding<[String]>, field: Binding<String>) -> some View {
        Card(title: title, trailing: "\(draft.wrappedValue.count)") {
            Text(hint).font(.caption).foregroundStyle(.secondary)
            HStack {
                TextField("example.com", text: field)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { add(field, to: draft) }
                Button("Добавить") { add(field, to: draft) }
                    .disabled(field.wrappedValue.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if draft.wrappedValue.isEmpty {
                Text("Список пуст.").font(.callout).foregroundStyle(.secondary).padding(.vertical, 6)
            }
            ForEach(draft.wrappedValue, id: \.self) { d in
                HStack(spacing: 8) {
                    Image(systemName: icon).foregroundStyle(tint).frame(width: 16)
                    Text(d).monospaced()
                    Spacer()
                    Button {
                        draft.wrappedValue.removeAll { $0 == d }
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.plain)
                    .help("Убрать")
                }
                .padding(.vertical, 2)
            }
        }
    }

    private func add(_ field: Binding<String>, to draft: Binding<[String]>) {
        var d = field.wrappedValue.trimmingCharacters(in: .whitespaces).lowercased()
            .replacingOccurrences(of: "https://", with: "")
            .replacingOccurrences(of: "http://", with: "")
        d = d.split(separator: "/").first.map(String.init) ?? ""
        if d.hasPrefix("www.") { d = String(d.dropFirst(4)) }
        guard !d.isEmpty, d.range(of: "^[a-z0-9.-]+\\.[a-z0-9-]+$", options: .regularExpression) != nil else {
            service.lastError = "Введите домен вида example.com (латиница, без пути и протокола)."
            return
        }
        guard !draft.wrappedValue.contains(d) else { field.wrappedValue = ""; return }
        directDraft.removeAll { $0 == d }
        vpnDraft.removeAll { $0 == d }
        draft.wrappedValue.append(d)
        field.wrappedValue = ""
    }

}

/// One LAN device: name (editable), address, direct/VPN switch, internet switch.
private struct DeviceRow: View {
    @Environment(RouterService.self) private var service
    let device: LANDevice
    @State private var editing = false
    @State private var nameDraft = ""

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .foregroundStyle(iconColor)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                if editing {
                    TextField("Имя (латиница)", text: $nameDraft, onCommit: commit)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 220)
                        .onExitCommand { editing = false }
                } else {
                    HStack(spacing: 6) {
                        Text(device.displayName)
                            .foregroundStyle(device.blocked ? .secondary : .primary)
                        if !device.online {
                            Text("не в сети").font(.caption2).foregroundStyle(.secondary)
                                .padding(.horizontal, 5).padding(.vertical, 1)
                                .background(.quaternary, in: Capsule())
                        }
                    }
                    .onTapGesture(count: 2) {
                        guard !device.mac.isEmpty else { return }
                        nameDraft = device.displayName == "Без имени" ? "" : device.name
                        editing = true
                    }
                }
                Text("\(device.ip)" + (device.mac.isEmpty ? "" : "  ·  \(device.mac)"))
                    .font(.caption.monospaced()).foregroundStyle(.secondary)
            }
            Spacer()
            HStack(spacing: 6) {
                Toggle("Напрямую", isOn: Binding(
                    get: { device.bypass },
                    set: { on in Task { await service.setBypass(device, on: on) } }
                ))
                .toggleStyle(.switch).labelsHidden()
                Text(device.bypass ? "напрямую" : "через VPN")
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(width: 80, alignment: .leading)
            }
            HStack(spacing: 6) {
                Toggle("Интернет", isOn: Binding(
                    get: { !device.blocked },
                    set: { on in Task { await service.setBlocked(device, on: !on) } }
                ))
                .toggleStyle(.switch).labelsHidden()
                .tint(.green)
                Text(device.blocked ? "интернет выкл." : "интернет вкл.")
                    .font(.callout).foregroundStyle(device.blocked ? .red : .secondary)
                    .frame(width: 96, alignment: .leading)
            }
        }
        .disabled(service.isBusy)
        .padding(.vertical, 3)
    }

    private var icon: String {
        if device.blocked { return "nosign" }
        return device.bypass ? "arrow.up.right" : "lock.shield"
    }

    private var iconColor: Color {
        if device.blocked { return .red }
        return device.bypass ? .orange : .green
    }

    private func commit() {
        editing = false
        let n = nameDraft.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty, n != device.name, n.range(of: "^[A-Za-z0-9-]+$", options: .regularExpression) != nil else {
            if !n.isEmpty { service.lastError = "Имя устройства: только латинские буквы, цифры и дефис." }
            return
        }
        Task { await service.renameDevice(device, to: n) }
    }
}
