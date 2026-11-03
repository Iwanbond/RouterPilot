import SwiftUI

/// Screen 1: Router Selection screen.
/// Shows discovered routers on the LAN, allows manual host entry,
/// and navigates to ConnectView for the selected router.
public struct RouterSelectionView: View {
    @Environment(RouterService.self) private var service
    @State private var manualHost = "192.168.1.1"
    @State private var pendingRemoval: String?

    public init() {}

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                #if os(macOS)
                Text("Роутеры")
                    .font(.title2.weight(.bold))
                    .padding(.bottom, 2)
                #endif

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
                            NavigationLink(destination: ConnectView(initialHost: r.host)) {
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
                            .simultaneousGesture(TapGesture().onEnded {
                                service.selectRouter(r.host)
                            })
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
                                NavigationLink(destination: ConnectView(initialHost: h)) {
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
                                        }
                                        Spacer()
                                        Image(systemName: "chevron.right")
                                            .font(.footnote.weight(.semibold))
                                            .foregroundStyle(.tertiary)
                                    }
                                    .padding(.vertical, 6)
                                    .contentShape(Rectangle())
                                }
                                .simultaneousGesture(TapGesture().onEnded {
                                    service.selectRouter(h)
                                })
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
                            NavigationLink(destination: ConnectView(initialHost: manualHost.trimmingCharacters(in: .whitespaces))) {
                                Text("Выбрать")
                                    .fontWeight(.semibold)
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(manualHost.trimmingCharacters(in: .whitespaces).isEmpty)
                            .simultaneousGesture(TapGesture().onEnded {
                                service.selectRouter(manualHost.trimmingCharacters(in: .whitespaces))
                            })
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
        .scrollContentBackground(.hidden)
        .pageBackground()
        .navigationTitle("Роутеры")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.large)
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
}
