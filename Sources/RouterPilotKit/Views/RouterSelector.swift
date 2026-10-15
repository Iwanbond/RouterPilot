import SwiftUI

/// Shared router picker: iOS nav chrome and Mac sidebar/toolbar.
/// Backed by `RouterDirectory` (Z2 multi-router seam).
struct RouterSelectorControl: View {
    @Environment(RouterService.self) private var service
    @Environment(RouterDirectory.self) private var directory

    var compact: Bool = false

    var body: some View {
        Menu {
            Section("Роутеры") {
                ForEach(directory.profiles) { p in
                    Button {
                        directory.select(p.id)
                    } label: {
                        if p.id == directory.selectedID {
                            Label(menuLabel(p), systemImage: "checkmark")
                        } else {
                            Text(menuLabel(p))
                        }
                    }
                }
            }
            Button("Добавить роутер…") {}
                .disabled(true)
        } label: {
            label
        }
        .accessibilityIdentifier("router.selector")
        .accessibilityLabel("Роутер")
        .accessibilityValue("\(directory.selectedDisplayName), \(directory.selectedEndpoint)")
        .onAppear { directory.syncFromService() }
        .onChange(of: service.host) { _, _ in directory.syncFromService() }
        .onChange(of: service.status?.hostname) { _, _ in directory.syncFromService() }
        .onChange(of: service.settings?.hostname) { _, _ in directory.syncFromService() }
    }

    @ViewBuilder private var label: some View {
        if compact {
            HStack(spacing: 4) {
                Image(systemName: "wifi.router")
                Text(directory.selectedDisplayName)
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        } else {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Image(systemName: "wifi.router")
                        .font(.system(size: 12, weight: .medium))
                    Text(directory.selectedDisplayName)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                Text(directory.selectedEndpoint)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
    }

    private func menuLabel(_ p: RouterProfileRef) -> String {
        "\(p.name) · \(p.endpoint)"
    }
}

/// Placeholder screens for Z4/Z5 until package and firmware engines land.
struct ModulesStubView: View {
    var body: some View {
        ContentUnavailableView {
            Label("Модули", systemImage: "shippingbox")
        } description: {
            Text("Каталог расширений (AmneziaWG, Подкоп, Zapret, Adblock) появится в Z4. Сейчас модули не устанавливаются из приложения.")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("stub.modules")
    }
}

struct FirmwareStubView: View {
    var body: some View {
        ContentUnavailableView {
            Label("Прошивка", systemImage: "arrow.down.app")
        } description: {
            Text("Обновление через OpenWrt Firmware Selector и sysupgrade появится в Z5. Здесь только заглушка навигации.")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("stub.firmware")
    }
}
