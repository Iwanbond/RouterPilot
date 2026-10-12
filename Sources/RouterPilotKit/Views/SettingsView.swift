import SwiftUI

struct SettingsView: View {
    @Environment(RouterService.self) private var service
    @State private var loaded = false
    @State private var hostnameDraft = ""
    @State private var zoneDraft: TimeZoneChoice?
    @State private var confirmReboot = false
    @State private var confirmMode: PathMode?

    var body: some View {
        ScrollView {
            if let s = service.settings {
                VStack(alignment: .leading, spacing: 16) {
                    modeCard(s)
                    AdaptiveStack {
                        ForEach(s.radios) { r in
                            WiFiCard(radio: r)
                        }
                    }
                    AdaptiveStack {
                        routerCard(s)
                        guardCard(s)
                    }
                    AdaptiveStack {
                        AdminCard(settings: s)
                        DNSCard()
                    }
                    maintenanceCard(s)
                }
                .padding(20)
            } else {
                ContentUnavailableView(
                    service.connection == .connected ? "Загружаю настройки…" : "Нет данных",
                    systemImage: "slider.horizontal.3",
                    description: Text(service.connection == .connected ? "" : "Подключитесь к роутеру в разделе «Подключение».")
                )
                .padding(40)
            }
        }
        .task {
            if service.connection == .connected { await reload() }
        }
        .onChange(of: service.connection) { _, new in
            if new == .connected, !loaded { Task { await reload() } }
        }
        .onChange(of: service.settings?.hostname) { _, new in
            if let new { hostnameDraft = new }
        }
        .confirmationDialog("Перезагрузить роутер?", isPresented: $confirmReboot, titleVisibility: .visible) {
            Button("Перезагрузить", role: .destructive) {
                Task { await service.rebootRouter() }
            }
        } message: {
            Text("Интернет и Wi‑Fi пропадут примерно на минуту. Приложение само переподключится.")
        }
        .confirmationDialog(
            confirmMode.map { "Включить режим «\($0.title)»?" } ?? "",
            isPresented: Binding(get: { confirmMode != nil }, set: { if !$0 { confirmMode = nil } }),
            titleVisibility: .visible
        ) {
            Button("Включить") {
                if let m = confirmMode { Task { await service.setMode(m) } }
                confirmMode = nil
            }
            Button("Отмена", role: .cancel) { confirmMode = nil }
        } message: {
            Text(modeWarning)
        }
    }

    private func reload() async {
        await service.loadSettings()
        await service.loadDNS()
        if let s = service.settings {
            hostnameDraft = s.hostname
            zoneDraft = TimeZoneChoice.common.first { $0.zonename == s.zonename }
                ?? TimeZoneChoice(zonename: s.zonename, tz: s.timezone, title: s.zonename)
        }
        loaded = true
    }

    // MARK: Mode

    private func modeCard(_ s: RouterSettings) -> some View {
        Card(title: "Куда пускать трафик") {
            Text("Обычно это решает сторож. Ручной режим нужен, когда надо принудительно проверить туннель, отключить VPN совсем или оставить только zapret.")
                .font(.callout).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 6) {
                ForEach(PathMode.allCases) { m in
                    modeRow(m, selected: s.mode == m)
                }
            }
            if s.mode != .auto {
                HStack(spacing: 8) {
                    Image(systemName: "hand.raised.fill").foregroundStyle(.orange)
                    Text("Ручной режим. Сторож ничего не переключает, пока вы не вернёте «Автоматически».")
                        .font(.callout)
                }
                .padding(.top, 4)
            }
        }
    }

    private func modeRow(_ m: PathMode, selected: Bool) -> some View {
        Button {
            if m == .auto {
                Task { await service.setMode(.auto) }
            } else {
                confirmMode = m
            }
        } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(selected ? Color.accentColor : .secondary)
                    .font(.title3)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(m.title).fontWeight(selected ? .semibold : .regular)
                        if let hint = tunnelHint(for: m) {
                            Text(hint).font(.caption).foregroundStyle(hint.contains("не отвечает") ? .red : .secondary)
                        }
                    }
                    Text(m.detail).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(8)
            .background(selected ? Color.accentColor.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(service.isBusy || selected)
    }

    private func tunnelHint(for m: PathMode) -> String? {
        guard let st = service.status else { return nil }
        switch m {
        case .awg0, .awg1:
            guard let t = st.tunnels.first(where: { $0.id == m.rawValue }) else { return nil }
            return t.alive ? "сейчас живой" : "сейчас не отвечает"
        default:
            return nil
        }
    }

    private var modeWarning: String {
        guard let m = confirmMode else { return "" }
        switch m {
        case .wan:
            return "Все устройства пойдут напрямую через провайдера. Заблокированные сайты будет пробивать zapret, но не факт, что все. Это временный режим — не забудьте вернуть «Автоматически»."
        case .direct:
            return "VPN и zapret выключаются полностью. Заблокированные сайты и сервисы перестанут открываться на всех устройствах. Не забудьте вернуть «Автоматически»."
        case .awg1 where tunnelHint(for: .awg1)?.contains("не отвечает") == true:
            return "Запасной туннель сейчас не отвечает. Зарубежные сайты перестанут открываться, пока он не оживёт или вы не смените режим."
        case .awg0 where tunnelHint(for: .awg0)?.contains("не отвечает") == true:
            return "Основной туннель сейчас не отвечает. Зарубежные сайты перестанут открываться, пока он не оживёт или вы не смените режим."
        default:
            return "Сторож перестанет переключать туннели. Если этот туннель упадёт, интернет за рубеж пропадёт, пока вы не вернёте «Автоматически»."
        }
    }

    // MARK: Router

    private func routerCard(_ s: RouterSettings) -> some View {
        Card(title: "Роутер") {
            VStack(alignment: .leading, spacing: 4) {
                Text("Имя").font(.caption).foregroundStyle(.secondary)
                HStack {
                    TextField("OpenWrt", text: $hostnameDraft)
                        .textFieldStyle(.roundedBorder)
                        .plainInput()
                    Button("Сохранить") {
                        Task { await service.setHostname(hostnameDraft) }
                    }
                    .disabled(!hostnameValid || hostnameDraft == s.hostname || service.isBusy)
                }
                if !hostnameValid {
                    Text("Только латинские буквы, цифры и дефис.").font(.caption).foregroundStyle(.red)
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Часовой пояс").font(.caption).foregroundStyle(.secondary)
                HStack {
                    Picker("", selection: $zoneDraft) {
                        ForEach(zoneOptions) { z in
                            Text(z.title).tag(Optional(z))
                        }
                    }
                    .labelsHidden()
                    Button("Применить") {
                        if let z = zoneDraft { Task { await service.setTimeZone(z) } }
                    }
                    .disabled(zoneDraft == nil || zoneDraft?.zonename == s.zonename || service.isBusy)
                }
                Text("Время на роутере: \(s.routerTime). От пояса зависят отметки времени в журнале сторожа.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            row("Адрес в сети", s.lanIP)
            row("Выдаёт адреса", dhcpRange(s))
            row("Срок аренды адреса", s.dhcpLease)
        }
    }

    private var zoneOptions: [TimeZoneChoice] {
        var list = TimeZoneChoice.common
        if let z = zoneDraft, !list.contains(where: { $0.zonename == z.zonename }) {
            list.insert(z, at: 0)
        }
        return list
    }

    private var hostnameValid: Bool {
        !hostnameDraft.isEmpty && hostnameDraft.range(of: "^[A-Za-z0-9-]+$", options: .regularExpression) != nil
    }

    private func dhcpRange(_ s: RouterSettings) -> String {
        guard let start = Int(s.dhcpStart), let limit = Int(s.dhcpLimit) else { return "—" }
        let base = s.lanIP.split(separator: "/").first.map(String.init) ?? ""
        let prefix = base.split(separator: ".").dropLast().joined(separator: ".")
        guard !prefix.isEmpty else { return "\(start)…\(start + limit - 1)" }
        return "\(prefix).\(start) — \(prefix).\(start + limit - 1)"
    }

    // MARK: Watchdog

    private func guardCard(_ s: RouterSettings) -> some View {
        Card(title: "Сторож туннелей") {
            Toggle(isOn: Binding(
                get: { s.watchdogEnabled },
                set: { on in Task { await service.setWatchdogEnabled(on) } }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Сторож включён")
                    Text("Следит за туннелями каждые 20 секунд и переключает путь. Выключать не стоит: без него упавший туннель никто не заменит.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.switch)
            .disabled(service.isBusy)
            HStack(spacing: 8) {
                StatusDot(ok: s.watchdogRunning)
                Text(s.watchdogRunning ? "Сейчас работает" : "Сейчас не работает")
                Spacer()
                Button("Перезапустить") { Task { await service.restartWatchdog() } }
                    .disabled(service.isBusy || !s.watchdogEnabled)
            }
            .font(.callout)
            Divider()
            HStack(spacing: 8) {
                StatusDot(ok: s.zapretInstalled, neutral: true)
                Text("zapret установлен").font(.callout)
                Spacer()
                Text(s.zapretInstalled ? "да, включается только когда оба туннеля мертвы" : "нет")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Maintenance

    private func maintenanceCard(_ s: RouterSettings) -> some View {
        Card(title: "Обслуживание") {
            let wifi = Button {
                Task { await service.restartWiFi() }
            } label: {
                Label("Перезапустить Wi‑Fi", systemImage: "wifi")
            }
            let reboot = Button(role: .destructive) {
                confirmReboot = true
            } label: {
                Label("Перезагрузить роутер", systemImage: "power")
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { wifi; reboot; Spacer() }
                VStack(alignment: .leading, spacing: 10) { wifi; reboot }
            }
            .disabled(service.isBusy)
            Text("Перезапуск Wi‑Fi занимает несколько секунд и обрывает беспроводные устройства. Перезагрузка роутера — около минуты без интернета.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func row(_ k: String, _ v: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(k).foregroundStyle(.secondary)
            Spacer()
            Text(v.isEmpty ? "—" : v).textSelection(.enabled)
        }
        .font(.callout)
    }
}

/// Router administrator password (root: SSH and the web interface).
private struct AdminCard: View {
    @Environment(RouterService.self) private var service
    let settings: RouterSettings
    @State private var old = ""
    @State private var pw1 = ""
    @State private var pw2 = ""
    @State private var show = false
    @State private var confirmClear = false

    var body: some View {
        Card(title: "Администратор") {
            HStack(spacing: 8) {
                StatusDot(ok: settings.passwordSet, neutral: !settings.passwordSet)
                Text(settings.passwordSet ? "Пароль установлен" : "Пароля нет — вход свободный")
                    .fontWeight(.medium)
                Spacer()
            }
            Text("Это пароль root: им защищены и SSH, и веб‑интерфейс роутера. Приложение после смены само перелогинится" + (service.rememberPassword ? " и запомнит пароль." : "."))
                .font(.caption).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 6) {
                if settings.passwordSet {
                    Text("Текущий пароль").font(.caption).foregroundStyle(.secondary)
                    secretField("чтобы сменить или снять", text: $old, showsToggle: true)
                    Text("Новый пароль").font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("Пароль").font(.caption).foregroundStyle(.secondary)
                }
                secretField("не меньше 6 символов", text: $pw1, showsToggle: !settings.passwordSet)
                Text("Ещё раз").font(.caption).foregroundStyle(.secondary)
                secretField("повторите пароль", text: $pw2)
                if let p = problem {
                    Text(p).font(.caption).foregroundStyle(.red)
                }
            }
            HStack {
                Button(settings.passwordSet ? "Сменить пароль" : "Установить пароль") {
                    let o = old, p = pw1
                    Task {
                        if await service.setRouterPassword(p, old: o) {
                            old = ""; pw1 = ""; pw2 = ""; show = false
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(!canChange || service.isBusy)
                if settings.passwordSet {
                    Button("Снять пароль", role: .destructive) { confirmClear = true }
                        .disabled(old.isEmpty || service.isBusy)
                }
                Spacer()
            }
            .confirmationDialog("Снять пароль с роутера?", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("Снять", role: .destructive) {
                    let o = old
                    Task {
                        if await service.setRouterPassword("", old: o) {
                            old = ""; pw1 = ""; pw2 = ""; show = false
                        }
                    }
                }
            } message: {
                Text("Вход по SSH и в веб‑интерфейс станет свободным для всех в локальной сети. Нужен текущий пароль — он уже введён в поле выше.")
            }
        }
    }

    private func secretField(_ prompt: String, text: Binding<String>, showsToggle: Bool = false) -> some View {
        HStack {
            Group {
                if show {
                    TextField(prompt, text: text)
                } else {
                    SecureField(prompt, text: text)
                }
            }
            .textFieldStyle(.roundedBorder)
            .plainInput()
            if showsToggle {
                Button {
                    show.toggle()
                } label: {
                    Image(systemName: show ? "eye.slash" : "eye")
                }
                .buttonStyle(.borderless)
            }
        }
    }

    private var canChange: Bool {
        problem == nil && !pw1.isEmpty && (!settings.passwordSet || !old.isEmpty)
    }

    private var problem: String? {
        if settings.passwordSet, old.isEmpty, (!pw1.isEmpty || !pw2.isEmpty) {
            return "Сначала введите текущий пароль."
        }
        guard !pw1.isEmpty || !pw2.isEmpty else { return nil }
        if pw1.count < 6 { return "Пароль короче 6 символов." }
        if pw1.contains(where: { $0.isWhitespace }) { return "Без пробелов." }
        if pw1 != pw2 { return "Пароли не совпадают." }
        if settings.passwordSet, !old.isEmpty, old == pw1 { return "Новый пароль совпадает с текущим." }
        return nil
    }
}

/// Upstream resolvers: Russian zones go to the RU list through the ISP,
/// everything else to the global list through the tunnel.
private struct DNSCard: View {
    @Environment(RouterService.self) private var service
    @State private var ru: [String] = []
    @State private var global: [String] = []
    @State private var newRU = ""
    @State private var newGlobal = ""
    @State private var seeded = false

    var body: some View {
        Card(title: "DNS", trailing: service.dns.map { $0.mode == "direct" ? "сейчас: всё через российские" : "сейчас: раздельно" }) {
            if service.dns == nil {
                HStack { ProgressView().controlSize(.small); Text("Загружаю…").foregroundStyle(.secondary) }
            } else {
                list(title: "Российские зоны (.ru, .su, .рф) — напрямую через провайдера",
                     items: $ru, field: $newRU, presets: DNSSettings.ruPresets)
                Divider()
                list(title: "Остальные имена — через туннель, параллельно несколько служб",
                     items: $global, field: $newGlobal, presets: DNSSettings.globalPresets)
                Text("Несколько адресов в каждом списке — страховка: если один резолвер умрёт, остальные ответят, и сторож не примет это за мёртвый VPN. Когда оба туннеля лежат, все имена временно идут через российский список.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    if dirty { Text("Есть несохранённые изменения").font(.callout).foregroundStyle(.orange) }
                    Spacer()
                    Button("Отменить") { seed() }.disabled(!dirty)
                    Button("Применить") {
                        Task { await service.saveDNS(ru: ru, global: global) }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!dirty || ru.isEmpty || global.isEmpty || service.isBusy)
                }
            }
        }
        .onAppear { if !seeded { seed() } }
        .onChange(of: service.dns?.ru) { _, _ in seed() }
        .onChange(of: service.dns?.global) { _, _ in seed() }
    }

    private var dirty: Bool { ru != service.dns?.ru ?? [] || global != service.dns?.global ?? [] }

    private func seed() {
        guard let d = service.dns else { return }
        ru = d.ru
        global = d.global
        seeded = true
    }

    private func list(title: String, items: Binding<[String]>, field: Binding<String>, presets: [DNSSettings.Preset]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.callout).fontWeight(.medium)
            FlowRow(spacing: 6) {
                ForEach(items.wrappedValue, id: \.self) { ip in
                    HStack(spacing: 4) {
                        Text(ip).font(.callout.monospaced())
                        Button {
                            items.wrappedValue.removeAll { $0 == ip }
                        } label: {
                            Image(systemName: "xmark.circle.fill").font(.caption)
                        }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(.quaternary.opacity(0.6), in: Capsule())
                }
            }
            HStack {
                TextField("адрес, например 1.1.1.1", text: field)
                    .textFieldStyle(.roundedBorder).frame(maxWidth: 200)
                    #if os(iOS)
                    .keyboardType(.numbersAndPunctuation)
                    #endif
                    .onSubmit { add(field, items) }
                Button("Добавить") { add(field, items) }
                    .disabled(field.wrappedValue.isEmpty)
                Menu("Готовые") {
                    ForEach(presets) { p in
                        Button("\(p.name) — \(p.servers.joined(separator: ", "))") {
                            for s in p.servers where !items.wrappedValue.contains(s) { items.wrappedValue.append(s) }
                        }
                    }
                }
                .frame(maxWidth: 120)
            }
        }
    }

    private func add(_ field: Binding<String>, _ items: Binding<[String]>) {
        let v = field.wrappedValue.trimmingCharacters(in: .whitespaces)
        let parts = v.split(separator: ".")
        guard parts.count == 4, parts.allSatisfy({ Int($0).map { (0...255).contains($0) } ?? false }) else {
            service.lastError = "Нужен IPv4-адрес вида 1.1.1.1."
            return
        }
        if !items.wrappedValue.contains(v) { items.wrappedValue.append(v) }
        field.wrappedValue = ""
    }
}

/// Simple wrapping HStack for chips.
private struct FlowRow: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 400
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x + sz.width > width, x > 0 { x = 0; y += rowH + spacing; rowH = 0 }
            x += sz.width + spacing
            rowH = max(rowH, sz.height)
        }
        return CGSize(width: width, height: y + rowH)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowH: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x + sz.width > bounds.maxX, x > bounds.minX { x = bounds.minX; y += rowH + spacing; rowH = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: .unspecified)
            x += sz.width + spacing
            rowH = max(rowH, sz.height)
        }
    }
}

/// Editable card for one Wi‑Fi band.
private struct WiFiCard: View {
    @Environment(RouterService.self) private var service
    let radio: WiFiRadio
    @State private var draft: WiFiRadio
    @State private var showKey = false

    init(radio: WiFiRadio) {
        self.radio = radio
        _draft = State(initialValue: radio)
    }

    var body: some View {
        Card(title: "Wi‑Fi \(radio.bandTitle)", trailing: radio.on ? "\(radio.clients) устр." : "выключена") {
            Toggle("Сеть включена", isOn: $draft.on)
                .toggleStyle(.switch)
            VStack(alignment: .leading, spacing: 4) {
                Text("Название сети").font(.caption).foregroundStyle(.secondary)
                TextField("Название", text: $draft.ssid).textFieldStyle(.roundedBorder).plainInput()
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Пароль").font(.caption).foregroundStyle(.secondary)
                HStack {
                    if showKey {
                        TextField("Не меньше 8 символов", text: $draft.key).textFieldStyle(.roundedBorder).plainInput()
                    } else {
                        SecureField("Не меньше 8 символов", text: $draft.key).textFieldStyle(.roundedBorder)
                    }
                    Button {
                        showKey.toggle()
                    } label: {
                        Image(systemName: showKey ? "eye.slash" : "eye")
                    }
                    .buttonStyle(.borderless)
                }
                if let p = problem {
                    Text(p).font(.caption).foregroundStyle(.red)
                }
            }
            HStack {
                Text("Канал \(radio.channel)").font(.caption).foregroundStyle(.secondary)
                Spacer()
                if draft != radio {
                    Button("Отменить") { draft = radio }
                }
                Button("Применить") {
                    Task { await service.saveWiFi(draft) }
                }
                .buttonStyle(.borderedProminent)
                .disabled(draft == radio || problem != nil || service.isBusy)
            }
            if draft != radio {
                Text("После применения Wi‑Fi перезапустится, устройства переподключатся сами (если пароль не менялся).")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
        .onChange(of: radio) { _, new in draft = new }
    }

    private var problem: String? {
        if draft.ssid.trimmingCharacters(in: .whitespaces).isEmpty { return "Название не может быть пустым." }
        if draft.ssid.count > 32 { return "Название длиннее 32 символов." }
        if draft.key.count < 8 { return "Пароль короче 8 символов." }
        if draft.key.count > 63 { return "Пароль длиннее 63 символов." }
        return nil
    }
}
