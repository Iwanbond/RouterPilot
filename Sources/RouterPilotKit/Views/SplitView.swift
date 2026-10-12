import SwiftUI

struct SplitView: View {
    @Environment(RouterService.self) private var service
    @Environment(\.isCompactWidth) private var compact
    @State private var tab = 0
    @State private var directDraft: [String] = []
    @State private var vpnDraft: [String] = []
    @State private var newDirect = ""
    @State private var newVPN = ""
    @State private var loaded = false
    @State private var reloading = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("", selection: $tab) {
                    Text("Устройства").tag(0)
                    Text("Домены").tag(1)
                    Text("Как это работает").tag(2)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 420)
                Spacer(minLength: 0)
                if !compact, let t = service.devicesRefreshedAt {
                    Text("обновлено " + t.formatted(date: .omitted, time: .standard))
                        .font(.caption).foregroundStyle(.secondary)
                }
                if reloading {
                    ProgressView().controlSize(.small)
                }
            }
            .padding(.horizontal, 20).padding(.top, 14).padding(.bottom, 8)

            switch tab {
            case 0: devices
            case 1: domains
            default: explain
            }
        }
        .task {
            if !loaded, service.connection == .connected {
                await reload()
            }
        }
        .onChange(of: service.connection) { _, new in
            if new == .connected, !loaded { Task { await reload() } }
        }
        .onChange(of: service.devicesRefreshedAt) { _, _ in
            if !dirty {
                directDraft = service.domains
                vpnDraft = service.vpnDomains
                loaded = true
            }
        }
    }

    private func reload() async {
        reloading = true
        defer { reloading = false }
        await service.loadSplit()
        directDraft = service.domains
        vpnDraft = service.vpnDomains
        loaded = true
    }

    // MARK: Devices

    private var devices: some View {
        List {
            Section {
                ForEach(service.devices) { d in
                    DeviceRow(device: d)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.visible)
                }
            } header: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("«Напрямую» — устройство целиком идёт мимо туннеля. «Интернет» — выключить устройству выход в интернет (локальная сеть остаётся). Оба переключателя действуют сразу: открытые соединения устройства сбрасываются, на устройстве достаточно обновить страницу.")
                    #if os(iOS)
                    Text("Имя устройства можно поменять долгим нажатием — заодно за ним закрепится адрес.")
                    #else
                    Text("Имя устройства можно поменять по двойному щелчку — заодно за ним закрепится адрес.")
                    #endif
                }
                .textCase(nil)
                .padding(.bottom, 6)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .listRowSeparatorTint(Color.primary.opacity(0.08))
        .overlay {
            if service.devices.isEmpty {
                ContentUnavailableView("Список пуст", systemImage: "network", description: Text("Подключитесь к роутеру и нажмите «Обновить»."))
            }
        }
    }

    // MARK: Domains

    private var dirty: Bool { directDraft != service.domains || vpnDraft != service.vpnDomains }

    private var domains: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Правило для сайта действует на все устройства сразу. Домен покрывает и все поддомены: «example.com» включает «www.example.com», «cdn.example.com» и т. д.")
                    .font(.callout).foregroundStyle(.secondary)
                AdaptiveStack {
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
                Card(title: "Что идёт напрямую само") {
                    bullet("Все российские сети — список адресов обновляется каждую ночь.")
                    bullet("Зоны .ru, .su, .рф, их DNS — через российский резолвер.")
                    bullet("Почта: IMAP, POP3, SMTP (порты 143, 993, 995, 465, 587).")
                    bullet("Устройства с переключателем «Напрямую» во вкладке «Устройства».")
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
                    #if os(iOS)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    #endif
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

    // MARK: Explain

    private var explain: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Card(title: "Правила на роутере") {
                    bullet("Российские подсети (список обновляется ночью) идут напрямую через провайдера.")
                    bullet("Всё остальное идёт в активный туннель AmneziaWG.")
                    bullet("Почта (IMAP, POP, SMTP) идёт напрямую: туннель эти порты не пропускает.")
                    bullet("PlayStation идёт напрямую, чтобы загрузки не упирались в туннель.")
                    bullet("Устройства из вкладки «Устройства» с включённым переключателем идут напрямую целиком.")
                    bullet("Домены из вкладки «Домены» идут напрямую со всех устройств.")
                }
                Card(title: "DNS") {
                    bullet("Зоны .ru, .su, .рф резолвятся через Яндекс напрямую.")
                    bullet("Остальные имена резолвятся через туннель сразу у нескольких служб; один мёртвый резолвер ничего не ломает.")
                    bullet("Если оба туннеля упали, все имена временно идут через Яндекс.")
                }
            }
            .padding(20)
        }
    }

    private func bullet(_ t: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("•")
            Text(t)
        }
        .font(.callout)
    }
}

/// One LAN device: name (editable), address, direct/VPN switch, internet switch.
private struct DeviceRow: View {
    @Environment(RouterService.self) private var service
    @Environment(\.isCompactWidth) private var compact
    let device: LANDevice
    @State private var editing = false
    @State private var nameDraft = ""

    var body: some View {
        Group {
            if compact {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 12) { iconView; nameBlock; Spacer(minLength: 0) }
                    HStack(spacing: 12) { bypassSwitch; Spacer(minLength: 0); internetSwitch }
                        .padding(.leading, 32)
                }
            } else {
                HStack(spacing: 12) {
                    iconView
                    nameBlock
                    Spacer()
                    bypassSwitch
                    internetSwitch
                }
            }
        }
        .disabled(service.isBusy)
        .padding(.vertical, 3)
        #if os(iOS)
        .contextMenu {
            if !device.mac.isEmpty {
                Button("Переименовать", systemImage: "pencil") { startEditing() }
            }
        }
        #endif
    }

    private var iconView: some View {
        Image(systemName: icon)
            .foregroundStyle(iconColor)
            .frame(width: 20)
    }

    private var nameBlock: some View {
        VStack(alignment: .leading, spacing: 2) {
            if editing {
                TextField("Имя (латиница)", text: $nameDraft, onCommit: commit)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 220)
                    #if os(macOS)
                    .onExitCommand { editing = false }
                    #else
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    #endif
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
                .onTapGesture(count: 2) { startEditing() }
            }
            Text("\(device.ip)" + (device.mac.isEmpty ? "" : "  ·  \(device.mac)"))
                .font(.caption.monospaced()).foregroundStyle(.secondary)
        }
    }

    private func startEditing() {
        guard !device.mac.isEmpty else { return }
        nameDraft = device.displayName == "Без имени" ? "" : device.name
        editing = true
    }

    private var bypassSwitch: some View {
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
    }

    private var internetSwitch: some View {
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
