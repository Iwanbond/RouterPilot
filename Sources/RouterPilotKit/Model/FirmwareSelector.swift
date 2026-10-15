import Foundation
import CryptoKit

/// OpenWrt Firmware Selector / downloads metadata client.
/// Uses the public static JSON on `sysupgrade.openwrt.org` + `downloads.openwrt.org`.
/// Never talks to the router; the app downloads images locally, then stages them under `/tmp` via SSH.
enum FirmwareSelector {
    static let overviewURL = URL(string: "https://sysupgrade.openwrt.org/json/v1/overview.json")!
    static let downloadsBase = URL(string: "https://downloads.openwrt.org")!

    struct Overview: Decodable {
        var latest: [String]
        var branches: [String: Branch]
        var upstream_url: String?
    }

    struct Branch: Decodable {
        var name: String?
        var path: String?
        var enabled: Bool?
        var versions: [String]?
        var targets: [String: String]?
    }

    struct TargetProfiles: Decodable {
        var target: String?
        var version_number: String?
        var version_code: String?
        var profiles: [String: Profile]
    }

    struct Profile: Decodable, Identifiable {
        var id: String = ""
        var supported_devices: [String]?
        var titles: [Title]?
        var images: [Image]?
        var image_prefix: String?

        struct Title: Decodable {
            var vendor: String?
            var model: String?
            var title: String?
            var variant: String?

            var display: String {
                if let title, !title.isEmpty { return title }
                let parts = [vendor, model, variant].compactMap { $0 }.filter { !$0.isEmpty }
                return parts.isEmpty ? "" : parts.joined(separator: " ")
            }
        }

        struct Image: Decodable, Identifiable {
            var name: String
            var type: String?
            var filesystem: String?
            var sha256: String?
            var sha256_unsigned: String?

            var id: String { name }
            var isSysupgrade: Bool { (type ?? "").lowercased() == "sysupgrade" }
        }

        var displayName: String {
            titles?.first?.display ?? id.replacingOccurrences(of: "_", with: " ")
        }
    }

    struct MatchedImage: Identifiable {
        var id: String { image.name }
        var version: String
        var target: String
        var profileId: String
        var profileTitle: String
        var image: Profile.Image
        var downloadURL: URL
    }

    enum SelectorError: LocalizedError {
        case badURL
        case http(Int)
        case decode
        case noTarget
        case noMatch(String)
        case notSysupgrade
        case shaMismatch

        var errorDescription: String? {
            switch self {
            case .badURL: return "Некорректный адрес каталога прошивок."
            case .http(let c): return "Каталог прошивок ответил кодом \(c)."
            case .decode: return "Не удалось разобрать ответ каталога прошивок."
            case .noTarget: return "У роутера не указан OpenWrt target — нельзя подобрать образ."
            case .noMatch(let b): return "В каталоге нет sysupgrade-образа для платы «\(b)»."
            case .notSysupgrade: return "Выбранный файл не является образом sysupgrade."
            case .shaMismatch: return "Контрольная сумма образа не совпала с каталогом — отказ."
            }
        }
    }

    /// Stable release versions from overview (SNAPSHOT filtered out of the picker by default).
    static func fetchVersions(includeSnapshots: Bool = false) async throws -> (latest: [String], versions: [String]) {
        let overview: Overview = try await get(overviewURL)
        var list: [String] = []
        for (_, branch) in overview.branches {
            guard branch.enabled != false else { continue }
            for v in branch.versions ?? [] {
                if !includeSnapshots, v.uppercased().contains("SNAPSHOT") { continue }
                if !list.contains(v) { list.append(v) }
            }
        }
        // Prefer numeric/newest first as listed in `latest`, then the rest.
        let latest = overview.latest.filter { includeSnapshots || !$0.uppercased().contains("SNAPSHOT") }
        list.sort { a, b in
            let ai = latest.firstIndex(of: a) ?? Int.max
            let bi = latest.firstIndex(of: b) ?? Int.max
            if ai != bi { return ai < bi }
            return a.compare(b, options: .numeric) == .orderedDescending
        }
        return (latest, list)
    }

    /// Branch path template → releases/24.10.8 or snapshots.
    static func releasePath(version: String, overview: Overview) throws -> String {
        let branchKey: String = {
            if version.uppercased() == "SNAPSHOT" { return "SNAPSHOT" }
            let parts = version.split(separator: ".")
            if parts.count >= 2 { return "\(parts[0]).\(parts[1])" }
            return version
        }()
        guard let branch = overview.branches[branchKey] ?? overview.branches.first(where: {
            ($0.value.versions ?? []).contains(version)
        })?.value, let path = branch.path, !path.isEmpty else {
            // Fallback for release trains.
            if version.uppercased() == "SNAPSHOT" { return "snapshots" }
            return "releases/\(version)"
        }
        return path.replacingOccurrences(of: "{version}", with: version)
    }

    static func fetchMatchedSysupgrade(
        version: String,
        target: String,
        boardName: String
    ) async throws -> MatchedImage {
        let t = target.trimmingCharacters(in: .whitespacesAndNewlines)
        let board = boardName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { throw SelectorError.noTarget }
        guard t.contains("/") else { throw SelectorError.noTarget }

        let overview: Overview = try await get(overviewURL)
        let path = try releasePath(version: version, overview: overview)
        let profilesURL = downloadsBase
            .appendingPathComponent(path)
            .appendingPathComponent("targets")
            .appendingPathComponent(t)
            .appendingPathComponent("profiles.json")

        let profiles: TargetProfiles = try await get(profilesURL)
        guard let match = matchProfile(profiles.profiles, boardName: board) else {
            throw SelectorError.noMatch(board.isEmpty ? t : board)
        }
        guard let image = match.profile.images?.first(where: \.isSysupgrade) else {
            throw SelectorError.notSysupgrade
        }
        let url = downloadsBase
            .appendingPathComponent(path)
            .appendingPathComponent("targets")
            .appendingPathComponent(t)
            .appendingPathComponent(image.name)
        return MatchedImage(
            version: version,
            target: t,
            profileId: match.id,
            profileTitle: match.profile.displayName,
            image: image,
            downloadURL: url
        )
    }

    /// Prefer exact `supported_devices` hit, then profile id with `,`↔`_` normalized.
    static func matchProfile(
        _ profiles: [String: Profile],
        boardName: String
    ) -> (id: String, profile: Profile)? {
        let board = boardName.lowercased()
        guard !board.isEmpty else { return nil }
        let boardAsId = board.replacingOccurrences(of: ",", with: "_")

        for (id, var p) in profiles {
            p.id = id
            if let devices = p.supported_devices {
                if devices.contains(where: { $0.lowercased() == board }) {
                    return (id, p)
                }
            }
        }
        if let p = profiles[boardAsId] {
            var copy = p; copy.id = boardAsId
            return (boardAsId, copy)
        }
        for (id, var p) in profiles where id.lowercased() == boardAsId {
            p.id = id
            return (id, p)
        }
        return nil
    }

    /// True when catalog image is allowed for this router (target + board).
    static func accepts(image: MatchedImage, boardName: String, target: String) -> Bool {
        guard image.target == target else { return false }
        let board = boardName.lowercased()
        let id = image.profileId.lowercased()
        let asId = board.replacingOccurrences(of: ",", with: "_")
        if !board.isEmpty {
            if id == asId || id == board { return true }
        }
        // MatchedImage already came from matchProfile; re-check name contains board token.
        return !board.isEmpty && (id.contains(asId) || asId.contains(id))
    }

    static func download(_ url: URL, expectedSHA256: String?) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(from: url)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw SelectorError.http(http.statusCode)
        }
        if let expected = expectedSHA256?.lowercased(), !expected.isEmpty {
            let got = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            if got != expected { throw SelectorError.shaMismatch }
        }
        return data
    }

    private static func get<T: Decodable>(_ url: URL) async throws -> T {
        let (data, response) = try await URLSession.shared.data(from: url)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw SelectorError.http(http.statusCode)
        }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw SelectorError.decode
        }
    }
}

/// How config is handled on a live flash (`sysupgrade -c` vs `-n`).
enum FirmwareKeepConfig: String, CaseIterable, Identifiable {
    case keep
    case wipe

    var id: String { rawValue }

    var title: String {
        switch self {
        case .keep: return "Сохранить настройки (-c)"
        case .wipe: return "Без настроек (-n)"
        }
    }

    var detail: String {
        switch self {
        case .keep:
            return "Оверлей конфигурации сохраняется. Сторож и файлы в /etc/vpnsplit обычно остаются, если они в sysupgrade backup."
        case .wipe:
            return "Настройки не сохраняются. После загрузки — как после сброса; /etc/vpnsplit и Сторож пропадут."
        }
    }
}

/// Phase of the in-app firmware flow (always starts with test / dry-run).
enum FirmwarePhase: Equatable {
    case idle
    case loadingCatalog
    case downloading
    case uploading
    case testing
    case testOK(String)
    case applying
    case waitingReconnect
    case done
    case failed(String)
}
