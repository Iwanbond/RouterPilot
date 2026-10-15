import SwiftUI

/// Catalog of opkg/apk modules: AmneziaWG, Подкоп, Zapret, Adblock Fast /
/// AdGuard Home. Сторож is not listed — it is a separate capability.
struct ModulesView: View {
    @Environment(RouterService.self) private var service
    @Environment(\.isCompactWidth) private var compact
    @State private var pending: PendingModuleAction?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                OverlayFlashCard()
                ForEach(service.modules?.modules ?? CatalogModule.allCases.map {
                    ModuleStatus(module: $0, state: .unknown, packages: [])
                }) { row in
                    ModuleCard(status: row) { action in
                        pending = PendingModuleAction(module: row.module, install: action == .install)
                    }
                }
                Text("Сторож (failover) сюда не входит: это отдельная программа на роутере, а не пакет из каталога.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(compact ? 16 : 20)
        }
        .loadWhenConnected { await service.loadModules() }
        .confirmationDialog(
            pending.map { $0.install ? "Установить «\($0.module.title)»?" : "Удалить «\($0.module.title)»?" } ?? "",
            isPresented: Binding(
                get: { pending != nil },
                set: { if !$0 { pending = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let p = pending {
                Button(p.install ? "Установить" : "Удалить", role: p.install ? nil : .destructive) {
                    let mod = p.module
                    let install = p.install
                    pending = nil
                    Task {
                        if install {
                            _ = await service.installModule(mod)
                        } else {
                            _ = await service.removeModule(mod)
                        }
                    }
                }
            }
            Button("Отмена", role: .cancel) { pending = nil }
        } message: {
            if let p = pending {
                Text(confirmMessage(p))
            }
        }
    }

    private func confirmMessage(_ p: PendingModuleAction) -> String {
        let pkgs = service.modules?.status(for: p.module)?.packages.joined(separator: ", ") ?? p.module.rawValue
        if p.install {
            return "На роутер скачаются пакеты (\(pkgs)). Нужен интернет и свободное место во flash. Установка может занять несколько минут."
        }
        return "С роутера будут удалены пакеты (\(pkgs)). Связанные настройки могут перестать работать, пока модуль не установят снова."
    }
}

private struct PendingModuleAction {
    let module: CatalogModule
    let install: Bool
}

private enum ModuleAction {
    case install, remove
}

/// Free space on `/overlay` — packages and settings live here.
private struct OverlayFlashCard: View {
    @Environment(RouterService.self) private var service

    var body: some View {
        let ov = service.modules?.overlay ?? OverlaySpace()
        let backend = service.modules?.backend
        Card(title: "Память flash", trailing: backendLabel(backend)) {
            if ov.isKnown {
                let used = ov.totalKB > 0 ? Double(ov.usedKB) / Double(ov.totalKB) : 0
                VStack(alignment: .leading, spacing: 6) {
                    InfoRow("Хранилище настроек и пакетов", ov.freeTitle)
                    ProgressView(value: min(max(used, 0), 1))
                        .tint(used > 0.85 ? .orange : .accentColor)
                    if used > 0.85 {
                        Text("Мало места: перед установкой тяжёлых модулей освободите flash или удалите ненужное.")
                            .font(.caption).foregroundStyle(.orange)
                    }
                }
            } else if service.modules == nil {
                HStack { ProgressView().controlSize(.small); Text("Загружаю…").foregroundStyle(.secondary) }
            } else {
                Text("Не удалось прочитать свободное место на /overlay.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func backendLabel(_ b: PackageBackend?) -> String? {
        switch b {
        case .opkg: return "opkg"
        case .apk: return "apk"
        case .unavailable: return "нет менеджера пакетов"
        case nil: return nil
        }
    }
}

private struct ModuleCard: View {
    @Environment(RouterService.self) private var service
    let status: ModuleStatus
    let onAction: (ModuleAction) -> Void

    var body: some View {
        let m = status.module
        Card(title: m.title, trailing: stateLabel) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: m.systemImage)
                    .font(.title2)
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 8) {
                    Text(m.summary)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    if !status.packages.isEmpty {
                        Text("Пакеты: \(status.packages.joined(separator: ", "))")
                            .font(.caption.monospaced())
                            .foregroundStyle(.tertiary)
                    }
                    HStack(spacing: 10) {
                        if status.isInstalled {
                            Button("Удалить", role: .destructive) {
                                onAction(.remove)
                            }
                            .disabled(service.isBusy || service.modules?.backend == .unavailable)
                        } else {
                            Button("Установить") {
                                onAction(.install)
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(service.isBusy || service.modules?.backend == .unavailable)
                        }
                    }
                }
            }
        }
        .accessibilityIdentifier("modules.\(m.rawValue)")
    }

    private var stateLabel: String? {
        switch status.state {
        case .installed: return "установлен"
        case .missing: return "не установлен"
        case .unknown: return nil
        }
    }
}
