#if os(macOS)
import SwiftUI
import AppKit

/// Menu-bar glance. The process keeps polling after the window closes.
public struct MenuBarStatus: View {
    @Environment(RouterService.self) private var service
    @Environment(\.openWindow) private var openWindow
    public let loginNote: String?

    public init(loginNote: String?) {
        self.loginNote = loginNote
    }

    private var applicationsNote: String? {
        guard !Bundle.main.bundleURL.path.hasPrefix("/Applications/") else { return nil }
        return L("Автозапуск доступен, когда приложение лежит в /Applications.")
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let status = service.status {
                HStack(spacing: 6) {
                    Text(status.cardHeadline(modeApply: service.modeApply)).font(.headline)
                    if service.isDemoMode {
                        DemoModeBadge()
                    }
                }
                Text(status.cardPathLine(modeApply: service.modeApply))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Text(L("в сети \(service.onlineCountText)"))
                    .font(.callout)
                if service.statusFromCache {
                    Text(L("из кэша, Wi‑Fi роутер ещё не подтвердил"))
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                if let note = service.linkNote {
                    Text(note).font(.caption).foregroundStyle(.orange)
                }
            } else {
                Text(L("Нет данных")).foregroundStyle(.secondary)
            }
            if let note = loginNote ?? applicationsNote {
                Text(note).font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Button(L("Открыть окно")) {
                    openWindow(id: "main")
                    NSApp.activate(ignoringOtherApps: true)
                }
                if service.isDemoMode {
                    Button(L("Выйти из демо")) {
                        service.exitDemoMode()
                    }
                }
                Spacer()
                Button(L("Выйти")) { NSApp.terminate(nil) }
            }
        }
        .padding(12)
        .frame(width: 300)
    }
}
#endif
