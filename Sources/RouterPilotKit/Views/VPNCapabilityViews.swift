import SwiftUI

// MARK: - Embeddable models / views for Z6 (and VPN tab always-on)

/// One-line summary of VPN readiness for overview chips and tab roots.
struct VPNSupportSummary: Equatable {
    let status: VPNSupportStatus
    let title: String
    let detail: String

    init(_ status: VPNSupportStatus) {
        self.status = status
        switch status {
        case .ready:
            title = "VPN готов"
            detail = "Модуль туннеля на роутере есть"
        case .needsPackage(let missing):
            title = "Нужен модуль VPN"
            detail = missing.isEmpty ? "Установите пакет туннеля" : "Не хватает: \(missing.joined(separator: ", "))"
        case .unsupported(let reason):
            title = "VPN недоступен"
            detail = reason
        }
    }
}

/// Compact chip for overviews / Z6 shell (does not gate the VPN tab).
struct VPNSupportStatusChip: View {
    let status: VPNSupportStatus

    var body: some View {
        let s = VPNSupportSummary(status)
        HStack(spacing: 8) {
            StatusDot(ok: status.isReady, neutral: !status.isReady)
            VStack(alignment: .leading, spacing: 1) {
                Text(s.title).font(.callout)
                Text(s.detail).font(.caption).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("vpn.supportChip")
    }
}

/// Full diagnostic when VPN is not ready. VPN tab stays open; CTAs are Z4/Z5 stubs.
struct VPNUnsupportedDiagnosticView: View {
    let status: VPNSupportStatus
    var onInstallModule: (() -> Void)?
    var onUpdateFirmware: (() -> Void)?

    var body: some View {
        let s = VPNSupportSummary(status)
        VStack(alignment: .leading, spacing: 12) {
            Label(s.title, systemImage: status.isReady ? "checkmark.shield" : "exclamationmark.shield")
                .font(.headline)
            Text(s.detail)
                .font(.callout)
                .foregroundStyle(.secondary)
            if case .needsPackage = status {
                Text("Вкладка VPN остаётся доступной: можно смотреть диагностику и готовить установку модулей.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            VPNActionCTARow(
                onInstallModule: onInstallModule,
                onUpdateFirmware: onUpdateFirmware
            )
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("vpn.diagnostic")
    }
}

/// Z4 (packages) / Z5 (firmware) call-to-action stubs — wired later; safe no-ops for now.
struct VPNActionCTARow: View {
    var onInstallModule: (() -> Void)?
    var onUpdateFirmware: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                onInstallModule?()
            } label: {
                Label("Установить модуль AWG", systemImage: "shippingbox")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("vpn.cta.installModule")
            .disabled(onInstallModule == nil)

            Button {
                onUpdateFirmware?()
            } label: {
                Label("Обновить прошивку", systemImage: "arrow.down.circle")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("vpn.cta.updateFirmware")
            .disabled(onUpdateFirmware == nil)

            Text("Установка пакетов (Z4) и прошивки (Z5) подключим отдельно — кнопки уже на месте.")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
    }
}

/// Embeddable Сторож presence/status — never claimed to be PathMode Auto.
struct WatchdogCapabilityCard: View {
    let watchdog: WatchdogCapability
    var onToggle: ((Bool) -> Void)?
    var onRestart: (() -> Void)?
    var isBusy = false

    var body: some View {
        Card(title: "Сторож туннелей") {
            if !watchdog.present {
                Text("На этом роутере Сторожа нет — это отдельная программа, не пакет OpenWrt. Политика «Автоматически» (раздельный туннель) работает и без него.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                Toggle(isOn: Binding(
                    get: { watchdog.enabled },
                    set: { on in onToggle?(on) }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Сторож включён")
                        Text("Следит за туннелями и переключает путь. Не то же самое, что режим «Автоматически».")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.switch)
                .disabled(isBusy || onToggle == nil)
                HStack(spacing: 8) {
                    StatusDot(ok: watchdog.running)
                    Text(watchdog.running ? "Сейчас работает" : "Сейчас не работает")
                    Spacer()
                    if let onRestart {
                        Button("Перезапустить") { onRestart() }
                            .disabled(isBusy || !watchdog.enabled)
                    }
                }
                .font(.callout)
            }
        }
    }
}

/// Card wrapper used when caps say VPN is not ready (keeps Mode / VPN home readable).
struct VPNSupportBanner: View {
    let status: VPNSupportStatus

    var body: some View {
        if status.isReady {
            EmptyView()
        } else {
            Card(title: "Поддержка VPN") {
                VPNUnsupportedDiagnosticView(status: status)
            }
        }
    }
}
