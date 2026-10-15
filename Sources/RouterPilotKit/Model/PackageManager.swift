import Foundation

/// Catalog module over `opkg` / `apk`. Сторож is a logical capability
/// (failover/watchdog), not a package — it never appears here.
enum CatalogModule: String, CaseIterable, Identifiable, Hashable {
    case amneziawg
    case podkop
    case zapret
    case adblockFast = "adblock-fast"
    case adguardHome = "adguardhome"

    var id: String { rawValue }

    /// Short Russian title for lists and confirmations.
    var title: String {
        switch self {
        case .amneziawg: return "AmneziaWG"
        case .podkop: return "Подкоп"
        case .zapret: return "Zapret"
        case .adblockFast: return "Adblock Fast"
        case .adguardHome: return "AdGuard Home"
        }
    }

    var summary: String {
        switch self {
        case .amneziawg:
            return "Защищённый VPN-протокол Amnezia: ядро и утилиты для туннелей."
        case .podkop:
            return "Маршрутизация и обход блокировок через Подкоп."
        case .zapret:
            return "Обход DPI (zapret): нужен для режима «Только zapret»."
        case .adblockFast:
            return "Блокировка рекламы на DNS для всей сети. Легче, чем AdGuard Home."
        case .adguardHome:
            return "Полноценный DNS‑фильтр AdGuard Home. Занимает больше flash и памяти."
        }
    }

    var systemImage: String {
        switch self {
        case .amneziawg: return "lock.shield"
        case .podkop: return "arrow.triangle.branch"
        case .zapret: return "bolt.shield"
        case .adblockFast: return "shield.lefthalf.filled"
        case .adguardHome: return "shield.checkered"
        }
    }
}

enum PackageBackend: String {
    case opkg, apk
    /// Firmware has neither opkg nor apk.
    case unavailable = "none"
}

enum ModuleInstallState: String {
    case installed, missing, unknown
}

struct ModuleStatus: Identifiable, Hashable {
    var id: CatalogModule { module }
    let module: CatalogModule
    var state: ModuleInstallState
    /// Package names the helper would install/remove.
    var packages: [String]

    var isInstalled: Bool { state == .installed }
}

/// Free space on `/overlay` (settings + packages flash).
struct OverlaySpace: Hashable {
    var totalKB = 0
    var usedKB = 0
    var freeKB = 0
    var usedPercent = 0

    var isKnown: Bool { totalKB > 0 || freeKB > 0 }

    var freeTitle: String {
        guard isKnown else { return "неизвестно" }
        return "свободно \(Format.megabytes(freeKB)) из \(Format.megabytes(totalKB))"
    }
}

/// Snapshot from `pkg-status`.
struct PackageCatalogState {
    var backend: PackageBackend = .unavailable
    var overlay = OverlaySpace()
    var modules: [ModuleStatus] = []

    func status(for module: CatalogModule) -> ModuleStatus? {
        modules.first { $0.module == module }
    }

    static func parse(_ text: String) -> PackageCatalogState {
        var s = PackageCatalogState()
        var byID: [CatalogModule: ModuleStatus] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            guard let eq = line.firstIndex(of: "=") else { continue }
            let k = String(line[..<eq])
            let v = String(line[line.index(after: eq)...])
            switch k {
            case "backend":
                s.backend = PackageBackend(rawValue: v) ?? .unavailable
            case "overlay_total_kb":
                s.overlay.totalKB = Int(v) ?? 0
            case "overlay_used_kb":
                s.overlay.usedKB = Int(v) ?? 0
            case "overlay_free_kb":
                s.overlay.freeKB = Int(v) ?? 0
            case "overlay_used_pct":
                s.overlay.usedPercent = Int(v) ?? 0
            case "module":
                let f = v.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
                guard f.count >= 2, let mod = CatalogModule(rawValue: f[0]) else { continue }
                let st = ModuleInstallState(rawValue: f[1]) ?? .unknown
                let pkgs = f.count > 2 ? f[2].split(separator: " ").map(String.init) : []
                byID[mod] = ModuleStatus(module: mod, state: st, packages: pkgs)
            default: break
            }
        }
        s.modules = CatalogModule.allCases.map { mod in
            byID[mod] ?? ModuleStatus(module: mod, state: .unknown, packages: [])
        }
        return s
    }
}

/// Result of `pkg-install` / `pkg-remove` (dry-run or apply).
struct PackageActionResult {
    var backend: PackageBackend = .unavailable
    var module: CatalogModule?
    var mode: String = "dry-run"
    var packages: [String] = []
    var result: String = ""
    var detail: String = ""
    var overlay = OverlaySpace()

    var ok: Bool { result == "ok" || result == "already" }

    static func parse(_ text: String) -> PackageActionResult {
        var r = PackageActionResult()
        for line in text.split(whereSeparator: \.isNewline) {
            guard let eq = line.firstIndex(of: "=") else { continue }
            let k = String(line[..<eq])
            let v = String(line[line.index(after: eq)...])
            switch k {
            case "backend": r.backend = PackageBackend(rawValue: v) ?? .unavailable
            case "module": r.module = CatalogModule(rawValue: v)
            case "mode": r.mode = v
            case "packages": r.packages = v.split(separator: " ").map(String.init)
            case "result": r.result = v
            case "detail": r.detail = v
            case "overlay_total_kb": r.overlay.totalKB = Int(v) ?? 0
            case "overlay_used_kb": r.overlay.usedKB = Int(v) ?? 0
            case "overlay_free_kb": r.overlay.freeKB = Int(v) ?? 0
            case "overlay_used_pct": r.overlay.usedPercent = Int(v) ?? 0
            default: break
            }
        }
        return r
    }
}
