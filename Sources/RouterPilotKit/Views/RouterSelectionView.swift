import SwiftUI

/// Screen 1: Router Selection screen.
/// Shows discovered routers on the LAN, allows manual host entry,
/// and navigates to ConnectView for the selected router.
public struct RouterSelectionView: View {
    @Environment(RouterService.self) private var service
    @Environment(\.screenRefresh) private var screenRefresh
    @State private var manualHost = "192.168.1.1"
    @State private var pendingRemoval: String?
    #if os(iOS)
    @State private var selectedRouter: SelectedRouter?

    private struct SelectedRouter: Identifiable {
        let id: String
    }
    #endif

    public init() {}

    private func trustCaption(_ host: String) -> String? {
        switch service.hostKeyState(for: host) {
        case .differs:
            return "ключ изменился, подключение не сохранено"
        case .needsRegistration, .needsApproval:
            return "ключ не подтверждён"
        case .verified, .awaitingResponse:
            return nil
        case .unavailable:
            return "ключ не проверен"
        }
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                #if os(macOS)
                Text("Роутеры")
                    .font(.title2.weight(.bold))
                    .padding(.bottom, 2)
                #endif

                if service.hostKeyChanged, !service.host.isEmpty {
                    Card(title: "Ключ роутера") {
                        Text(service.hostKeyDiffers
                             ? "Ключ \(service.host) отличается от сохранённого. Сессия не восстановлена и новый ключ не принят. Откройте роутер и подтвердите ключ, только если это ваш роутер."
                             : "Ключ \(service.host) ещё не подтверждён. Это не сохранённое подключение.")
                            .font(.callout)
                        routerAction(host: service.host) {
                            Text("Проверить ключ")
                                .fontWeight(.semibold)
                        }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("routerSelection.reviewHostKey")
                    }
                }

                Card(title: "Найденные роутеры") {
                    HStack {
                        Button {
                            Task { await service.scan() }
                        } label: {
                            Label(service.isScanning ? "Ищу роутеры…" : "Поиск роутеров", systemImage: service.isScanning ? "antenna.radiowaves.left.and.right" : "magnifyingglass")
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
                            .help("Удалить из списка")
                            .accessibilityIdentifier("routerSelection.removeDiscoveredHost.\(r.host)")
                        }
                        Divider()
                    }
                }

                if !service.knownHosts.isEmpty {
                    Card(title: "Ранее использованные роутеры") {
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
                                                if isOpenWrt {
                                                    Text("OpenWrt")
                                                        .font(.caption2.weight(.bold))
                                                        .padding(.horizontal, 6)
                                                        .padding(.vertical, 2)
                                                        .background(Color.green.opacity(0.15), in: Capsule())
                                                        .foregroundStyle(.green)
                                                } else if isOnline {
                                                    Text("В сети")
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
                                .help("Удалить из истории")
                                .accessibilityIdentifier("routerSelection.removeKnownHost.\(h)")
                            }
                            Divider()
                        }
                    }
                }

                Card(title: "Подключиться по адресу") {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Если адрес роутера отличается от стандартного:")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        HStack(spacing: 12) {
                            TextField("192.168.1.1", text: $manualHost)
                                .inputField(.address)
                            routerAction(host: manualHost.trimmingCharacters(in: .whitespaces)) {
                                Text("Выбрать")
                                    .fontWeight(.semibold)
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(manualHost.trimmingCharacters(in: .whitespaces).isEmpty)
                        }
                    }
                }

                Card(title: "Если роутер не находится") {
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
        .refreshable {
            if let screenRefresh {
                await screenRefresh()
            } else {
                await service.manualRefresh { await service.scan() }
            }
        }
        .scrollContentBackground(.hidden)
        .pageBackground()
        .navigationTitle("Роутеры")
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
            "Удалить роутер \(pendingRemoval ?? "")?",
            isPresented: Binding(
                get: { pendingRemoval != nil },
                set: { if !$0 { pendingRemoval = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Удалить", role: .destructive) {
                if let host = pendingRemoval {
                    withAnimation { service.removeKnownHost(host) }
                }
                pendingRemoval = nil
            }
            Button("Отмена", role: .cancel) { pendingRemoval = nil }
        } message: {
            Text("Сохранённый пароль этого роутера будет удалён.")
        }
    }

    @ViewBuilder
    private func routerAction<Label: View>(host: String, @ViewBuilder label: () -> Label) -> some View {
        #if os(iOS)
        Button {
            selectedRouter = SelectedRouter(id: host)
        } label: {
            label()
        }
        #else
        NavigationLink(value: host, label: label)
        #endif
    }
}
