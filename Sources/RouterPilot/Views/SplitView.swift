import SwiftUI

struct SplitView: View {
    @Environment(RouterService.self) private var service
    @State private var tab = 0
    @State private var domainDraft: [String] = []
    @State private var newDomain = ""
    @State private var loaded = false

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $tab) {
                Text("Устройства").tag(0)
                Text("Домены").tag(1)
                Text("Как это работает").tag(2)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 20).padding(.top, 14).padding(.bottom, 8)
            .frame(maxWidth: 520)

            switch tab {
            case 0: devices
            case 1: domains
            default: explain
            }
        }
        .toolbar {
            ToolbarItem {
                Button {
                    Task { await reload() }
                } label: {
                    Label("Обновить", systemImage: "arrow.clockwise")
                }
                .disabled(service.connection != .connected)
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
    }

    private func reload() async {
        await service.loadSplit()
        domainDraft = service.domains
        loaded = true
    }

    // MARK: Devices

    private var devices: some View {
        List {
            Section {
                ForEach(service.devices) { d in
                    DeviceRow(device: d)
                }
            } header: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("«Напрямую» — устройство целиком идёт мимо туннеля. «Интернет» — выключить устройству выход в интернет (локальная сеть остаётся). Оба переключателя действуют сразу: открытые соединения устройства сбрасываются, на устройстве достаточно обновить страницу.")
                    Text("Имя устройства можно поменять по двойному щелчку — заодно за ним закрепится адрес.")
                }
                .textCase(nil)
            }
        }
        .overlay {
            if service.devices.isEmpty {
                ContentUnavailableView("Список пуст", systemImage: "network", description: Text("Подключитесь к роутеру и нажмите «Обновить»."))
            }
        }
    }

    // MARK: Domains

    private var domains: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Сайты из этого списка идут напрямую со всех устройств, даже если они не российские. Пригодится для сервиса, который не любит зарубежный адрес.")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                TextField("example.com", text: $newDomain)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(addDomain)
                Button("Добавить", action: addDomain).disabled(newDomain.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            List {
                ForEach(domainDraft, id: \.self) { d in
                    HStack {
                        Text(d).monospaced()
                        Spacer()
                        Button {
                            domainDraft.removeAll { $0 == d }
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .frame(minHeight: 200)
            HStack {
                if domainDraft != service.domains {
                    Text("Есть несохранённые изменения").font(.callout).foregroundStyle(.orange)
                }
                Spacer()
                Button("Отменить") { domainDraft = service.domains }
                    .disabled(domainDraft == service.domains)
                Button("Сохранить на роутер") {
                    Task { await service.saveDomains(domainDraft) }
                }
                .buttonStyle(.borderedProminent)
                .disabled(domainDraft == service.domains || service.isBusy)
            }
        }
        .padding(20)
    }

    private func addDomain() {
        let d = newDomain.trimmingCharacters(in: .whitespaces).lowercased()
            .replacingOccurrences(of: "https://", with: "")
            .replacingOccurrences(of: "http://", with: "")
            .split(separator: "/").first.map(String.init) ?? ""
        guard !d.isEmpty, !domainDraft.contains(d) else { return }
        domainDraft.append(d)
        newDomain = ""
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
