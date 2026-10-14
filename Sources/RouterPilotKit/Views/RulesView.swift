import SwiftUI

/// Every device in the house: route it around the tunnel, cut its internet,
/// give it a name.
struct DevicesView: View {
    @Environment(RouterService.self) private var service
    @State private var filter = ""
    @State private var onlineOnly = false

    var body: some View {
        #if os(iOS)
        mobileBody
        #else
        desktopBody
        #endif
    }

    #if os(iOS)
    private var mobileBody: some View {
        List {
            if !service.devicesBlockedByIP.isEmpty {
                Section { migrateBanner }
            }
            Section {
                ForEach(shown) { d in
                    DeviceRow(device: d)
                }
            } header: {
                Text(summary).textCase(nil)
            } footer: {
                Text("«Напрямую» — устройство целиком идёт мимо туннеля. «Интернет» — выключить устройству выход в интернет (локальная сеть остаётся). Оба переключателя действуют сразу: открытые соединения сбрасываются, на устройстве достаточно обновить страницу. \(DevicesView.namesNote) Удерживайте строку, чтобы дать своё имя; отключённое устройство можно забыть, смахнув строку влево.")
            }
        }
        .listStyle(.insetGrouped)
        .searchable(text: $filter, prompt: "Имя, адрес или MAC")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Toggle("Только в сети", isOn: $onlineOnly)
                } label: {
                    Image(systemName: onlineOnly ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                }
                .accessibilityLabel("Фильтр")
            }
        }
        .overlay {
            if service.devices.isEmpty {
                ContentUnavailableView("Список пуст", systemImage: "network", description: Text("Подключитесь к роутеру и потяните список вниз."))
            } else if shown.isEmpty {
                if filter.isEmpty {
                    ContentUnavailableView("Никого нет в сети", systemImage: "network")
                } else {
                    ContentUnavailableView.search(text: filter)
                }
            }
        }
        .loadWhenConnected { await service.loadSplit() }
    }
    #endif

    private var desktopBody: some View {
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
            Text("«Напрямую» — устройство целиком идёт мимо туннеля. «Интернет» — выключить устройству выход в интернет (локальная сеть остаётся). Оба переключателя действуют сразу: открытые соединения сбрасываются, на устройстве достаточно обновить страницу. \(DevicesView.namesNote) Своё имя — двойным щелчком по имени или через меню строки; там же можно забыть отключённое устройство.")
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20).padding(.bottom, 4)
            if !service.devicesBlockedByIP.isEmpty {
                migrateBanner
                    .padding(10)
                    .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                    .padding(.horizontal, 20).padding(.vertical, 4)
            }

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

    private var migrateBanner: some View {
        let list = service.devicesBlockedByIP
        return VStack(alignment: .leading, spacing: 6) {
            Label {
                Text("Интернет выключен по IP-адресу: " + list.map { "\($0.displayName) (\($0.ip))" }.joined(separator: ", "))
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
            .font(.callout)
            Text("Такая блокировка слетит, если роутер выдаст устройству другой адрес. Блокировка по MAC держится за само устройство; при переводе интернет у них не появится ни на миг.")
                .font(.caption).foregroundStyle(.secondary)
            Button("Перевести на MAC") { Task { await service.migrateBlocks() } }
                .disabled(service.isBusy || service.connection != .connected)
        }
    }

    static let namesNote = "Имя берётся из вашего имени для устройства, закрепления адреса, того, что устройство сообщило роутеру, или из Bonjour; своё имя хранится на роутере и видно на всех ваших устройствах. Время подключения роутер знает только для Wi‑Fi: для кабеля он его не записывает."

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
    @Environment(\.isCompactWidth) private var compact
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
                Text("Правило для сайта действует на все устройства сразу. Домен покрывает и все поддомены: «example.com» включает «www.example.com», «cdn.example.com» и т. д. Проверить, как сейчас открывается сайт, можно в разделе «\(diagnosticsPlace)».")
                    .font(.callout).foregroundStyle(.secondary)
                    .padding(.trailing, compact ? 0 : 30)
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
                ApplyBar(note: dirty ? "Есть несохранённые изменения" : nil) {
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
                AdaptiveStack {
                    Card(title: "Что идёт напрямую само") {
                        Bullet("Все российские сети — список адресов обновляется каждую ночь. В режиме «Всё через VPN» они идут через туннель.")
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
            .padding(compact ? 16 : 20)
        }
    }

    #if os(iOS)
    private let diagnosticsPlace = "Роутер → Диагностика"
    #else
    private let diagnosticsPlace = "Диагностика"
    #endif

    private func domainList(title: String, icon: String, tint: Color, hint: String, draft: Binding<[String]>, field: Binding<String>) -> some View {
        Card(title: title, trailing: "\(draft.wrappedValue.count)") {
            Text(hint).font(.caption).foregroundStyle(.secondary)
            HStack {
                TextField("example.com", text: field)
                    .textFieldStyle(.roundedBorder)
                    .plainInput()
                    #if os(iOS)
                    .keyboardType(.URL)
                    #endif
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
    @Environment(\.isCompactWidth) private var compact
    let device: LANDevice
    @State private var editing = false
    @State private var nameDraft = ""
    @State private var askForget = false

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
        .contextMenu {
            if !device.mac.isEmpty {
                Button("Переименовать", systemImage: "pencil") { startEditing() }
                if !device.alias.isEmpty {
                    Button("Вернуть автоматическое имя", systemImage: "arrow.uturn.backward") {
                        Task { await service.renameDevice(device, to: "") }
                    }
                }
            }
            if !device.online {
                Divider()
                if device.blocked {
                    Button("Забыть: сначала включите интернет", systemImage: "trash") {}
                        .disabled(true)
                } else {
                    Button("Забыть устройство…", systemImage: "trash", role: .destructive) { askForget = true }
                }
            }
        }
        #if os(iOS)
        .swipeActions(edge: .trailing) {
            if !device.online, !device.blocked {
                Button("Забыть", systemImage: "trash", role: .destructive) { askForget = true }
            }
        }
        #endif
        .confirmationDialog("Забыть «\(device.displayName)»?", isPresented: $askForget, titleVisibility: .visible) {
            Button("Забыть", role: .destructive) { Task { await service.forgetDevice(device) } }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text(forgetWarning)
        }
    }

    /// What else goes away with the device, so nothing surprises later.
    private var forgetWarning: String {
        var s = ["Устройство пропадёт из списка. Если оно снова подключится, то появится как новое."]
        if !device.alias.isEmpty { s.append("Ваше имя «\(device.alias)» будет удалено.") }
        if !device.staticName.isEmpty {
            s.append("Закрепление адреса \(device.ip) («\(device.staticName)») будет удалено. Это изменение DHCP: его нужно будет подтвердить, иначе через \(RouterService.confirmSeconds) с роутер вернёт закрепление.")
        }
        if device.bypass {
            s.append("Адрес \(device.ip) уберётся из «напрямую»: устройство, которое потом получит этот адрес, пойдёт через VPN.")
        }
        if !device.mac.isEmpty {
            s.append("Если у устройства ещё осталась аренда адреса, роутер перезапустит DHCP и DNS — сеть потеряет DNS примерно на секунду.")
        }
        return s.joined(separator: "\n\n")
    }

    private var iconView: some View {
        Image(systemName: icon)
            .foregroundStyle(iconColor)
            .frame(width: 20)
    }

    private var nameBlock: some View {
        VStack(alignment: .leading, spacing: 2) {
            if editing {
                TextField("Своё имя, пусто — автоматическое", text: $nameDraft, onCommit: commit)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 260)
                    #if os(macOS)
                    .onExitCommand { editing = false }
                    #endif
            } else {
                HStack(spacing: 6) {
                    Text(device.displayName)
                        .foregroundStyle(device.blocked || device.name.isEmpty ? .secondary : .primary)
                    if !device.online { badge("не в сети") }
                }
                .onTapGesture(count: 2) { startEditing() }
            }
            HStack(spacing: 6) {
                Text("\(device.ip)" + (device.mac.isEmpty ? "" : "  ·  \(device.mac)"))
                    .font(.caption.monospaced()).foregroundStyle(.secondary)
                if device.randomMAC {
                    badge("случайный MAC")
                        .help("Телефон или ноутбук придумал этот адрес для вашей сети сам. Если он сменит адрес, устройство появится в списке заново.")
                }
            }
            if let d = details {
                Text(d).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func badge(_ text: String) -> some View {
        Text(text).font(.caption2).foregroundStyle(.secondary)
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(.quaternary, in: Capsule())
            .fixedSize()
    }

    /// Where the name came from, how the device is attached and for how long.
    private var details: String? {
        var parts: [String] = []
        if let o = device.nameOrigin { parts.append(o) }
        if let l = device.linkTitle, device.online { parts.append(l) }
        if device.online, let s = device.connectedSeconds, let since = device.connectedSince {
            let day = Calendar.current.isDateInToday(since)
                ? since.formatted(date: .omitted, time: .shortened)
                : since.formatted(.dateTime.day().month(.abbreviated).hour().minute())
            parts.append("подключено \(Format.age(s)), с \(day)")
        }
        if device.online, let sig = device.signal { parts.append("\(sig) дБм") }
        if device.blocked, device.blockedBy == "ip" { parts.append("интернет выключен по IP") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func startEditing() {
        guard !device.mac.isEmpty else { return }
        nameDraft = device.alias.isEmpty ? device.name : device.alias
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
                .font(compact ? .footnote : .callout).foregroundStyle(.secondary)
                .frame(width: compact ? nil : 80, alignment: .leading)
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
                .font(compact ? .footnote : .callout).foregroundStyle(device.blocked ? .red : .secondary)
                .frame(width: compact ? nil : 96, alignment: .leading)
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
        let n = nameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard n != device.alias, !(device.alias.isEmpty && n == device.name) else { return }
        guard n.count <= 32, !n.contains("|") else {
            service.lastError = "Имя устройства: до 32 символов, без «|»."
            return
        }
        Task { await service.renameDevice(device, to: n) }
    }
}
