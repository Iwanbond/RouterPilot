import SwiftUI

/// Screen 1: Router Selection screen.
/// Shows discovered routers on the LAN, allows manual host entry,
/// and navigates to ConnectView for the selected router.
public struct RouterSelectionView: View {
    @Environment(RouterService.self) private var service
    @Environment(\.screenRefresh) private var screenRefresh
    @State private var manualHost = ""
    @State private var pendingRemoval: String?
    private let onSelectRouter: ((String) -> Void)?
    #if os(iOS)
    @State private var selectedRouter: SelectedRouter?

    private struct SelectedRouter: Identifiable {
        let id: String
    }
    #endif

    public init(onSelectRouter: ((String) -> Void)? = nil) {
        self.onSelectRouter = onSelectRouter
    }

    private func trustCaption(_ host: String) -> String? {
        switch service.hostKeyState(for: host) {
        case .differs:
            return L("ключ изменился, подключение не сохранено")
        case .needsRegistration, .needsApproval:
            return L("ключ не подтверждён")
        case .verified, .awaitingResponse:
            return nil
        case .unavailable:
            return L("ключ не проверен")
        }
    }

    public var body: some View {
        ScrollView {
            ThemedGlassContainer(spacing: 16) {
                VStack(alignment: .leading, spacing: 16) {
                #if os(macOS)
                Text(L("Wi‑Fi Роутеры"))
                    .font(.title2.weight(.bold))
                    .padding(.bottom, 2)
                #endif

                if service.hostKeyChanged, !service.host.isEmpty {
                    Card(title: L("Ключ Wi‑Fi роутера")) {
                        Text(service.hostKeyDiffers
                             ? L("Ключ \(service.host) отличается от сохранённого. Сессия не восстановлена и новый ключ не принят. Откройте Wi‑Fi роутер и подтвердите ключ, только если это ваш Wi‑Fi роутер.")
                             : L("Ключ \(service.host) ещё не подтверждён. Это не сохранённое подключение."))
                            .font(.callout)
                        routerAction(host: service.host) {
                            Text(L("Проверить ключ"))
                                .fontWeight(.semibold)
                        }
                        .primaryActionButtonStyle()
                        .accessibilityIdentifier("routerSelection.reviewHostKey")
                    }
                }

                Card(title: L("Найденные Wi‑Fi роутеры")) {
                    HStack {
                        Button {
                            Task { await service.scan() }
                        } label: {
                            Label(service.isScanning ? L("Ищу Wi‑Fi роутеры…") : L("Поиск Wi‑Fi роутеров"), systemImage: service.isScanning ? "antenna.radiowaves.left.and.right" : "magnifyingglass")
                        }
                        .disabled(service.isScanning)
                        if service.isScanning {
                            ProgressView().controlSize(.small)
                        }
                    }

                    if service.discovered.isEmpty, !service.isScanning {
                        Text(ConnectView.scanHint)
                            .font(.callout).foregroundStyle(.secondary)
                    }

                    ForEach(service.discovered) { r in
                        HStack(spacing: 8) {
                            routerAction(host: r.host) {
                                HStack(spacing: 12) {
                                    Image(systemName: r.isOpenWrt ? "wifi.router.fill" : "network")
                                        .font(.title2)
                                        .foregroundStyle(r.isOpenWrt ? Color.accentColor : .secondary)
                                        .frame(width: 32)
                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack(spacing: 6) {
                                            Text(r.host)
                                                .font(.body.weight(.semibold).monospaced())
                                                .foregroundStyle(.primary)
                                                .sensitiveAddress(r.host, interactive: false)
                                            if r.isOpenWrt {
                                                Text("OpenWrt")
                                                    .font(.caption2.weight(.bold))
                                                    .padding(.horizontal, 6)
                                                    .padding(.vertical, 2)
                                                    .background(Color.green.opacity(0.15), in: Capsule())
                                                    .foregroundStyle(.green)
                                            }
                                        }
                                        Text(r.label)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.footnote.weight(.semibold))
                                        .foregroundStyle(.tertiary)
                                }
                                .padding(.vertical, 6)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            Button(role: .destructive) {
                                pendingRemoval = r.host
                            } label: {
                                Image(systemName: "trash")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .padding(8)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.borderless)
                            .help(L("Удалить из списка"))
                            .accessibilityIdentifier("routerSelection.removeDiscoveredHost.\(r.host)")
                        }
                        Divider()
                    }
                }

                if !service.knownHosts.isEmpty {
                    Card(title: L("Ранее использованные Wi‑Fi роутеры")) {
                        ForEach(service.knownHosts, id: \.self) { h in
                            let discoveredRouter = service.discovered.first(where: { $0.host == h })
                            let isOpenWrt = discoveredRouter?.isOpenWrt == true
                            let isOnline = service.discovered.contains(where: { $0.host == h })
                            HStack(spacing: 8) {
                                routerAction(host: h) {
                                    HStack(spacing: 12) {
                                        Image(systemName: isOpenWrt ? "wifi.router.fill" : "network")
                                            .font(.title2)
                                            .foregroundStyle(isOpenWrt ? Color.accentColor : (isOnline ? .primary : .secondary))
                                            .frame(width: 32)
                                        VStack(alignment: .leading, spacing: 3) {
                                            HStack(spacing: 6) {
                                                Text(h)
                                                    .font(.body.weight(.semibold).monospaced())
                                                    .foregroundStyle(.primary)
                                                    .sensitiveAddress(h, interactive: false)
                                                if isOpenWrt {
                                                    Text("OpenWrt")
                                                        .font(.caption2.weight(.bold))
                                                        .padding(.horizontal, 6)
                                                        .padding(.vertical, 2)
                                                        .background(Color.green.opacity(0.15), in: Capsule())
                                                        .foregroundStyle(.green)
                                                } else if isOnline {
                                                    Text(L("В сети"))
                                                        .font(.caption2.weight(.bold))
                                                        .padding(.horizontal, 6)
                                                        .padding(.vertical, 2)
                                                        .background(Color.blue.opacity(0.15), in: Capsule())
                                                        .foregroundStyle(.blue)
                                                }
                                            }
                                            if let label = discoveredRouter?.label, !label.isEmpty {
                                                Text(label)
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                            }
                                            if let trust = trustCaption(h) {
                                                Text(trust)
                                                    .font(.caption)
                                                    .foregroundStyle(.orange)
                                            }
                                        }
                                        Spacer()
                                        Image(systemName: "chevron.right")
                                            .font(.footnote.weight(.semibold))
                                            .foregroundStyle(.tertiary)
                                    }
                                    .padding(.vertical, 6)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                Button(role: .destructive) {
                                    pendingRemoval = h
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                        .padding(8)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.borderless)
                                .help(L("Удалить из истории"))
                                .accessibilityIdentifier("routerSelection.removeKnownHost.\(h)")
                            }
                            Divider()
                        }
                    }
                }

                Card(title: L("Подключиться по адресу")) {
                    let trimmedManual = manualHost.trimmingCharacters(in: .whitespacesAndNewlines)
                    let manualValid = DemoMode.isValidRouterAddress(trimmedManual)
                    VStack(alignment: .leading, spacing: 12) {
                        Text(L("Если адрес Wi‑Fi роутера отличается от стандартного:"))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        HStack(spacing: 12) {
                            TextField("", text: $manualHost)
                                .inputField(.address)
                                .accessibilityIdentifier("routerSelection.manualHost")
                            routerAction(host: trimmedManual) {
                                Text(L("Выбрать"))
                                    .fontWeight(.semibold)
                            }
                            .primaryActionButtonStyle()
                            .disabled(!manualValid)
                            .accessibilityIdentifier("routerSelection.manualSubmit")
                        }
                        if !trimmedManual.isEmpty && !manualValid {
                            Text(L("Введите корректный IP-адрес или имя хоста."))
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                    }
                }

                Card(title: L("Если Wi‑Fi роутер не находится")) {
                    Text(ConnectView.notFoundHint)
                        .font(.callout).foregroundStyle(.secondary)
                }
                }
                #if os(macOS)
                .frame(maxWidth: 580)
                .padding(.top, 36)
                #endif
                .pagePadding()
                .frame(maxWidth: .infinity, alignment: .top)
            }
        }
        .refreshable {
            if let screenRefresh {
                await screenRefresh()
            } else {
                await service.manualRefresh { await service.scan() }
            }
        }
        .scrollContentBackground(.hidden)
        .pageBackground()
        .navigationTitle(L("Wi‑Fi Роутеры"))
        #if os(iOS)
        .toolbarTitleDisplayMode(.large)
        .sheet(item: $selectedRouter) { target in
            RouterConnectSheet(host: target.id)
        }
        #else
        .navigationDestination(for: String.self) { host in
            ConnectView(initialHost: host)
        }
        #endif
        .onAppear {
            if service.discovered.isEmpty && !service.isScanning {
                Task { await service.scan() }
            }
        }
        .confirmationDialog(
            pendingRemoval.map { L("Удалить Wi‑Fi роутер \($0)?") } ?? "",
            item: $pendingRemoval,
            titleVisibility: .visible
        ) { host in
            Button(L("Удалить"), role: .destructive) {
                withAnimation { service.removeKnownHost(host) }
            }
            Button(L("Отмена"), role: .cancel) {}
        } message: { _ in
            Text(L("Сохранённый пароль этого Wi‑Fi роутера будет удалён."))
        }
    }

    @ViewBuilder
    private func routerAction<Label: View>(host: String, @ViewBuilder label: () -> Label) -> some View {
        #if os(iOS)
        Button {
            if let onSelectRouter {
                onSelectRouter(host)
            } else {
                selectedRouter = SelectedRouter(id: host)
            }
        } label: {
            label()
        }
        #else
        NavigationLink(value: host, label: label)
        #endif
    }
}
