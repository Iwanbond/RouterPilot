import SwiftUI

/// Addressing inside the house: the DHCP pool, reserved addresses, UPnP.
struct LANView: View {
    @Environment(RouterService.self) private var service
    @Environment(\.isCompactWidth) private var compact

    var body: some View {
        ScrollView {
            if let s = service.settings {
                VStack(alignment: .leading, spacing: 16) {
                    AdaptiveStack {
                        DHCPCard(settings: s)
                        UPnPCard(settings: s)
                    }
                    LeasesCard(settings: s)
                }
                .padding(compact ? 16 : 20)
            } else {
                PagePlaceholder(icon: "network")
            }
        }
        .screenRefreshable()
        .loadWhenConnected {
            let needSplit = service.devices.isEmpty
            async let s: Void = service.loadSettings()
            async let l: Void = service.loadLeases()
            async let sp: Void = needSplit ? service.loadSplit() : ()
            _ = await (s, l, sp)
        }
    }
}

/// First three octets of the router's LAN address, e.g. "192.168.1".
private func lanPrefix(_ s: RouterSettings) -> String {
    let base = s.lanIP.split(separator: "/").first.map(String.init) ?? ""
    return base.split(separator: ".").dropLast().joined(separator: ".")
}

private struct DHCPCard: View {
    @Environment(RouterService.self) private var service
    let settings: RouterSettings
    @State private var start = 100
    @State private var limit = 150
    @State private var lease = "12h"

    private static let leases: [(id: String, title: String)] = [
        ("1h", "1 час"), ("6h", "6 часов"), ("12h", "12 часов"), ("24h", "сутки"), ("7d", "неделя"),
    ]

    var body: some View {
        let prefix = lanPrefix(settings)
        Card(title: "Раздача адресов (DHCP)") {
            InfoRow("Адрес роутера", settings.lanIP)
            Stepper(value: $start, in: 2...253) {
                row("Первый адрес", "\(prefix).\(start)")
            }
            Stepper(value: $limit, in: 1...max(1, 254 - start + 1)) {
                row("Сколько адресов", "\(limit), до \(prefix).\(start + limit - 1)")
            }
            HStack {
                Text("Срок аренды").foregroundStyle(.secondary)
                Spacer()
                Picker("", selection: $lease) {
                    ForEach(leaseChoices, id: \.id) { l in Text(l.title).tag(l.id) }
                }
                .labelsHidden()
                .frame(maxWidth: 160)
            }
            .font(.callout)
            Text("Устройства получают адреса из этого диапазона. Закреплённые адреса лучше держать вне его, например ниже первого адреса. Изменения подхватываются при следующем продлении аренды.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Отменить") { seed() }.disabled(!dirty)
                Button("Применить") {
                    let s = start, l = limit, t = lease
                    service.requestApply(description: "Раздача адресов: с .\(s), \(l) шт., аренда \(t). \(service.applyRollbackNote)") {
                        await service.setDHCP(start: s, limit: l, lease: t)
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(!dirty || start + limit - 1 > 254 || service.isBusy)
            }
        }
        .onAppear(perform: seed)
        .onChange(of: settings.dhcpStart) { _, _ in if !dirty { seed() } }
        .onChange(of: settings.dhcpLimit) { _, _ in if !dirty { seed() } }
        .onChange(of: settings.dhcpLease) { _, _ in if !dirty { seed() } }
        .onChange(of: start) { _, s in if s + limit - 1 > 254 { limit = 254 - s + 1 } }
    }

    private var leaseChoices: [(id: String, title: String)] {
        var list = Self.leases
        if !list.contains(where: { $0.id == settings.dhcpLease }), !settings.dhcpLease.isEmpty {
            list.insert((settings.dhcpLease, settings.dhcpLease), at: 0)
        }
        return list
    }

    private var dirty: Bool {
        "\(start)" != settings.dhcpStart || "\(limit)" != settings.dhcpLimit || lease != settings.dhcpLease
    }

    private func seed() {
        start = Int(settings.dhcpStart) ?? 100
        limit = Int(settings.dhcpLimit) ?? 150
        lease = settings.dhcpLease.isEmpty ? "12h" : settings.dhcpLease
    }

    private func row(_ k: String, _ v: String) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                Text(k).foregroundStyle(.secondary)
                Spacer()
                Text(v).monospacedDigit()
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(k).foregroundStyle(.secondary)
                Text(v).monospacedDigit()
            }
        }
        .font(.callout)
    }
}

private struct UPnPCard: View {
    @Environment(RouterService.self) private var service
    let settings: RouterSettings

    var body: some View {
        Card(title: "UPnP") {
            if settings.upnpInstalled {
                Toggle(isOn: Binding(
                    get: { settings.upnpEnabled },
                    set: { on in
                        service.requestApply(description: (on ? "UPnP будет включён. " : "UPnP будет выключен. ") + service.applyRollbackNote) {
                            await service.setUPnP(on)
                        }
                    }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Автоматический проброс портов")
                        Text("Игровые приставки, торренты и видеосвязь сами открывают себе порты. Удобно для PlayStation (тип NAT 2), но любая программа в сети сможет открыть порт наружу.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.switch)
                .disabled(service.isBusy)
            } else {
                Text("На роутере не установлен miniupnpd.").foregroundStyle(.secondary)
            }
        }
    }
}

/// DHCP reservations: list, remove, add from a known device.
private struct LeasesCard: View {
    @Environment(RouterService.self) private var service
    @Environment(\.isCompactWidth) private var compact
    let settings: RouterSettings
    @State private var pickMAC = ""
    @State private var name = ""
    @State private var ip = ""
    @State private var confirmDelete: StaticLease?

    var body: some View {
        Card(title: "Закреплённые адреса", trailing: "\(service.leases.count)") {
            Text("Устройство с закреплённым адресом всегда получает один и тот же IP. Это нужно для правил «напрямую» и блокировки: они привязаны к адресу.")
                .font(.callout).foregroundStyle(.secondary)
            if service.leases.isEmpty {
                Text("Пока ничего не закреплено.").foregroundStyle(.secondary)
            }
            ForEach(service.leases) { l in
                HStack(spacing: 12) {
                    Image(systemName: "pin.fill").foregroundStyle(.secondary).frame(width: 16)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(l.name.isEmpty ? "Без имени" : l.name)
                        Text(l.mac).font(.caption.monospaced()).foregroundStyle(.secondary)
                            .lineLimit(1).minimumScaleFactor(0.8)
                    }
                    Spacer()
                    // An address broken over two lines reads as two numbers.
                    Text(l.ip).font(.callout.monospaced()).fixedSize()
                    Button {
                        confirmDelete = l
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                    .help("Снять закрепление")
                }
                .padding(.vertical, 2)
                Divider()
            }

            Text("Закрепить новое устройство").font(.callout.weight(.medium)).padding(.top, 4)
            if compact {
                VStack(alignment: .leading, spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) { FieldLabel("Устройство"); devicePicker }
                    VStack(alignment: .leading, spacing: 4) { FieldLabel("Имя (латиница)"); nameField }
                    VStack(alignment: .leading, spacing: 4) { FieldLabel("Адрес"); ipField }
                    HStack { Spacer(); addButton }
                }
            } else {
                HStack(alignment: .bottom, spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        FieldLabel("Устройство")
                        devicePicker.frame(minWidth: 220)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        FieldLabel("Имя (латиница)")
                        nameField.frame(width: 160)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        FieldLabel("Адрес")
                        ipField.frame(width: 130)
                    }
                    addButton
                }
            }
            if let p = problem, !pickMAC.isEmpty {
                Text(p).font(.caption).foregroundStyle(.red)
            }
        }
        .onChange(of: pickMAC) { _, mac in
            guard let d = candidates.first(where: { $0.mac.lowercased() == mac }) else { return }
            name = d.displayName == "Без имени" ? "" : d.name.replacingOccurrences(of: "[^A-Za-z0-9-]", with: "-", options: .regularExpression)
            ip = d.ip
        }
        .confirmationDialog(
            confirmDelete.map { "Снять закрепление с «\($0.name)»?" } ?? "",
            isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } }),
            titleVisibility: .visible
        ) {
            Button("Снять", role: .destructive) {
                if let l = confirmDelete { Task { await service.deleteLease(l) } }
                confirmDelete = nil
            }
            Button("Отмена", role: .cancel) { confirmDelete = nil }
        } message: {
            Text("Устройство получит адрес из общего диапазона при следующем подключении. Правила «напрямую» и блокировка для старого адреса могут перестать к нему относиться.")
        }
    }

    private var devicePicker: some View {
        Picker("", selection: $pickMAC) {
            Text("Выберите…").tag("")
            ForEach(candidates) { d in
                Text("\(d.displayName) — \(d.ip)").tag(d.mac.lowercased())
            }
        }
        .labelsHidden()
    }

    private var nameField: some View {
        TextField("iPhone-Vanya", text: $name).inputField(.hostname)
    }

    private var ipField: some View {
        TextField("\(lanPrefix(settings)).50", text: $ip).inputField(.address)
    }

    private var addButton: some View {
        Button("Закрепить") {
            let n = name, i = ip, m = pickMAC
            Task {
                guard await service.askToApply(description: "\(n): закрепить адрес \(i).") else { return }
                await service.addLease(name: n, mac: m, ip: i)
                pickMAC = ""; name = ""; ip = ""
            }
        }
        .buttonStyle(.borderedProminent)
        .disabled(problem != nil || service.isBusy)
    }

    /// Devices with a MAC that are not reserved yet.
    private var candidates: [LANDevice] {
        let reserved = Set(service.leases.map { $0.mac.lowercased() })
        return service.devices.filter { !$0.mac.isEmpty && !reserved.contains($0.mac.lowercased()) }
    }

    private var problem: String? {
        if pickMAC.isEmpty { return "Выберите устройство." }
        if name.range(of: "^[A-Za-z0-9-]+$", options: .regularExpression) == nil { return "Имя: латинские буквы, цифры и дефис." }
        let prefix = lanPrefix(settings)
        guard ip.hasPrefix(prefix + "."), let last = Int(ip.dropFirst(prefix.count + 1)), (2...254).contains(last) else {
            return "Адрес должен быть вида \(prefix).2 … \(prefix).254."
        }
        if service.leases.contains(where: { $0.ip == ip }) { return "Этот адрес уже закреплён за другим устройством." }
        return nil
    }
}
