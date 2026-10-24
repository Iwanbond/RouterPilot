import SwiftUI

/// A user-controlled inventory of known MACs. Registration has no network
/// policy effect; blocking and time limits remain separate device settings.
struct DeviceRegistryView: View {
    @Environment(RouterService.self) private var service

    var body: some View {
        List {
            Section {
                Text("Регистрация помечает ваши устройства. Она не блокирует незарегистрированные и не меняет настройки сети.")
                    .foregroundStyle(.secondary)
            }
            Section("Не зарегистрированы · \(unregistered.count)") {
                if unregistered.isEmpty { Text("Нет устройств").foregroundStyle(.secondary) }
                ForEach(unregistered) { device in row(device, registered: false) }
            }
            Section("Зарегистрированы · \(service.registeredMACs.count)") {
                if service.registeredMACs.isEmpty { Text("Пока никого нет").foregroundStyle(.secondary) }
                ForEach(registered) { device in row(device, registered: true) }
                let unseen = service.registeredMACs.subtracting(Set(registered.map { $0.mac.lowercased() })).sorted()
                ForEach(unseen, id: \.self) { mac in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(mac).monospaced()
                            Text("Сейчас не обнаружено").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Снять метку") { Task { await service.setRegistered(mac, on: false) } }
                            .disabled(service.isBusy)
                    }
                }
            }
        }
        #if os(iOS)
        .listStyle(.insetGrouped)
        #else
        .listStyle(.inset)
        #endif
        .loadWhenConnected {
            if service.helperReady {
                await service.loadSplit()
                await service.loadRegistry()
            }
        }
    }

    private var registered: [LANDevice] {
        service.devices.filter { service.registeredMACs.contains($0.mac.lowercased()) }
            .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }

    private var unregistered: [LANDevice] {
        service.devices.filter { !$0.mac.isEmpty && !service.registeredMACs.contains($0.mac.lowercased()) }
            .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }

    private func row(_ device: LANDevice, registered: Bool) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(device.displayName)
                Text("\(device.mac) · \(device.online ? "в сети" : "не в сети")")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button(registered ? "Снять метку" : "Зарегистрировать") {
                Task { await service.setRegistered(device.mac, on: !registered) }
            }
            .disabled(service.isBusy)
        }
    }
}
