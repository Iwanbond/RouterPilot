import SwiftUI

public struct InterfacesListView: View {
    @Environment(RouterService.self) private var service
    #if os(macOS)
    @AppStorage("lastPage") private var pageRaw = Page.status.rawValue
    #endif
    @State private var expandedInterfaceID: String?

    public init() {}

    private var interfaces: [NetworkInterfaceInfo] {
        service.status?.interfaces ?? []
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if service.status == nil && service.connection != .connected {
                    PagePlaceholder(icon: "rectangle.stack")
                } else if interfaces.isEmpty {
                    emptyState
                } else {
                    interfacesList
                }
            }
            .pagePadding()
        }
        .loadWhenConnected {
            if service.status == nil {
                await service.refresh()
            }
        }
    }

    private var emptyState: some View {
        ContentUnavailableView(
            "Интерфейсы не найдены",
            systemImage: "rectangle.stack",
            description: Text(service.connection == .connected ? "Роутер не сообщил о сетевых интерфейсах." : PagePlaceholder.connectHint)
        )
        .padding(40)
    }

    private var interfacesList: some View {
        VStack(alignment: .leading, spacing: 16) {
            ForEach(InterfaceKind.allCases, id: \.self) { kind in
                let items = interfaces.filter { $0.kind == kind }
                if !items.isEmpty {
                    Card(title: kind.title) {
                        VStack(spacing: 12) {
                            ForEach(Array(items.enumerated()), id: \.element.id) { index, iface in
                                if index > 0 {
                                    Divider()
                                }
                                interfaceItemView(iface)
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func interfaceItemView(_ iface: NetworkInterfaceInfo) -> some View {
        if iface.kind == .vpn {
            #if os(iOS)
            NavigationLink(value: MobileRoute.page(.tunnels)) {
                interfaceRowContent(iface)
            }
            .buttonStyle(.plain)
            .contextMenu { contextMenuItems(for: iface) }
            #else
            Button {
                pageRaw = Page.tunnels.rawValue
            } label: {
                interfaceRowContent(iface)
            }
            .buttonStyle(.plain)
            .contextMenu { contextMenuItems(for: iface) }
            #endif
        } else {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    if expandedInterfaceID == iface.id {
                        expandedInterfaceID = nil
                    } else {
                        expandedInterfaceID = iface.id
                    }
                }
            } label: {
                interfaceRowContent(iface)
            }
            .buttonStyle(.plain)
            .contextMenu { contextMenuItems(for: iface) }
        }
    }

    @ViewBuilder
    private func interfaceRowContent(_ iface: NetworkInterfaceInfo) -> some View {
        let isExpanded = expandedInterfaceID == iface.id
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 8) {
                StatusDot(ok: iface.isUp, neutral: !iface.isUp)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(iface.name)
                            .font(.headline)
                            .foregroundStyle(.primary)

                        if let dev = iface.device, !dev.isEmpty, dev != iface.name {
                            Text("\(dev) · \(iface.proto.uppercased())")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        } else {
                            Text(iface.proto.uppercased())
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Spacer()

                protectionBadges(for: iface)

                if iface.kind == .vpn {
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                } else {
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            }

            if isExpanded {
                expandedDetails(for: iface)
            } else {
                collapsedSummary(iface)
            }
        }
        .contentShape(Rectangle())
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private func collapsedSummary(_ iface: NetworkInterfaceInfo) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let ip = iface.ipAddress, !ip.isEmpty {
                let mask = iface.netmask.map { " / \($0)" } ?? ""
                HStack(spacing: 4) {
                    Text("IP:")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Text("\(ip)\(mask)")
                        .font(.footnote)
                        .foregroundStyle(.primary)
                }
            }

            if iface.rxBytes != nil || iface.txBytes != nil {
                let rx = iface.rxBytes.map { Format.bytes($0) } ?? "0 Б"
                let tx = iface.txBytes.map { Format.bytes($0) } ?? "0 Б"
                HStack(spacing: 4) {
                    Text("Трафик:")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Text("↓ \(rx)  ↑ \(tx)")
                        .font(.footnote)
                        .foregroundStyle(.primary)
                }
            }
        }
    }

    @ViewBuilder
    private func expandedDetails(for iface: NetworkInterfaceInfo) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let ip = iface.ipAddress, !ip.isEmpty {
                let mask = iface.netmask.map { " / \($0)" } ?? ""
                InfoRow("IP-адрес", "\(ip)\(mask)")
            }
            if let gw = iface.gateway, !gw.isEmpty {
                InfoRow("Шлюз", gw)
            }
            if !iface.dnsServers.isEmpty {
                InfoRow("DNS", iface.dnsServers.joined(separator: ", "))
            }
            if iface.rxBytes != nil || iface.txBytes != nil {
                let rx = iface.rxBytes.map { Format.bytes($0) } ?? "0 Б"
                let tx = iface.txBytes.map { Format.bytes($0) } ?? "0 Б"
                InfoRow("Трафик", "↓ \(rx)  ↑ \(tx)")
            }
            if let uptime = iface.uptime, uptime > 0 {
                InfoRow("Время работы", Format.age(Int(uptime)))
            }
            if let zone = iface.zone, !zone.isEmpty {
                InfoRow("Зона", zone)
            }
        }
        .padding(.top, 4)
    }

    @ViewBuilder
    private func protectionBadges(for iface: NetworkInterfaceInfo) -> some View {
        HStack(spacing: 4) {
            if iface.protection.isActiveSession {
                badge("SSH-сессия", color: .orange)
            }
            if iface.protection.isDefaultGateway {
                badge("Шлюз", color: .blue)
            }
            if iface.protection.isSystemCore {
                badge("Система", color: .secondary)
            }
        }
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.15))
            .foregroundStyle(color)
            .clipShape(Capsule())
    }

    @ViewBuilder
    private func contextMenuItems(for iface: NetworkInterfaceInfo) -> some View {
        Button("Перезапустить интерфейс", systemImage: "arrow.clockwise") {
            Task {
                if iface.kind == .vpn {
                    await service.restartTunnel(iface.name)
                } else {
                    await service.refresh()
                }
            }
        }

        Button("Остановить интерфейс", systemImage: "stop.circle") {
            Task {
                await service.refresh()
            }
        }
        .disabled(iface.protection.isActiveSession || !iface.protection.canDown)

        Button("Удалить интерфейс", role: .destructive) {
            Task {
                await service.refresh()
            }
        }
        .disabled(!iface.protection.canDelete || iface.protection.isActiveSession)
    }
}
