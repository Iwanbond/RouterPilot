import Foundation
import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// Per-MAC icon override (asset name, SF Symbol, or file URL). Persisted in
/// UserDefaults so list rows stay stable across launches.
enum DeviceIconOverrides {
    private static let key = "deviceIconOverrides"

    static func symbolOrAsset(for mac: String) -> String? {
        let m = mac.lowercased()
        guard let map = UserDefaults.standard.dictionary(forKey: key) as? [String: String] else { return nil }
        let v = map[m] ?? ""
        return v.isEmpty ? nil : v
    }

    static func set(_ value: String?, for mac: String) {
        var map = (UserDefaults.standard.dictionary(forKey: key) as? [String: String]) ?? [:]
        let m = mac.lowercased()
        if let value, !value.isEmpty { map[m] = value } else { map.removeValue(forKey: m) }
        UserDefaults.standard.set(map, forKey: key)
    }
}

/// Disk cache for LAN UPnP icon PNGs/JPEGs (`upnp_icon_url`).
enum DeviceIconCache {
    private static var dir: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("RouterPilot/DeviceIcons", isDirectory: true)
    }

    private static func fileURL(for remote: String) -> URL? {
        guard let dir else { return nil }
        let digest = remote.utf8.reduce(into: UInt64(5381)) { h, b in h = ((h &<< 5) &+ h) &+ UInt64(b) }
        return dir.appendingPathComponent(String(digest, radix: 16) + ".img")
    }

    static func cachedImage(for remote: String) -> Image? {
        guard let url = fileURL(for: remote),
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        return loadFile(url)
    }

    /// Fire-and-forget fetch; only `http://` LAN URLs (no HTTPS MITM surprises on OpenWrt gear).
    static func prefetch(_ remote: String) {
        guard remote.hasPrefix("http://"),
              let remoteURL = URL(string: remote),
              let dest = fileURL(for: remote) else { return }
        if FileManager.default.fileExists(atPath: dest.path) { return }
        Task.detached(priority: .utility) {
            do {
                let (data, response) = try await URLSession.shared.data(from: remoteURL)
                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                      data.count > 32, data.count < 512_000 else { return }
                try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: dest, options: .atomic)
            } catch { /* best-effort cache */ }
        }
    }

    private static func loadFile(_ url: URL) -> Image? {
        #if os(iOS)
        return UIImage(contentsOfFile: url.path).map { Image(uiImage: $0) }
        #else
        return NSImage(contentsOf: url).map { Image(nsImage: $0) }
        #endif
    }
}

/// Bundled UniFi / Ubiquiti PNGs under `Resources/VendorIcons/`.
enum VendorIcons {
    private static let bundle: Bundle? = {
        let name = "RouterPilot_RouterPilotKit.bundle"
        let bases = [Bundle.main.resourceURL, Bundle.main.bundleURL, Bundle.main.executableURL?.deletingLastPathComponent()]
        for base in bases.compactMap({ $0 }) {
            if let b = Bundle(url: base.appendingPathComponent(name)) { return b }
        }
        return Bundle.module
    }()

    static func image(named name: String) -> Image? {
        let key = name.lowercased()
        guard let url = bundle?.url(forResource: key, withExtension: "png")
                ?? Bundle.module.url(forResource: key, withExtension: "png") else { return nil }
        #if os(iOS)
        return UIImage(contentsOfFile: url.path).map { Image(uiImage: $0) }
        #else
        return NSImage(contentsOf: url).map { Image(nsImage: $0) }
        #endif
    }

    /// Match maker / model / hostname hints to a bundled vendor PNG.
    static func image(for identity: DeviceIdentity, info: DeviceInfo?) -> Image? {
        let hay = [identity.manufacturer, identity.model, info?.upnpVendor, info?.upnpModel, info?.name]
            .compactMap { $0?.lowercased() }
            .joined(separator: " ")
        if hay.contains("unifi") { return image(named: "unifi") }
        if hay.contains("ubiquiti") || hay.contains("ubnt") { return image(named: "ubiquiti") }
        return nil
    }
}

/// Resolved glyph for a LAN device: override → Apple art → vendor/UPnP PNG → SF Symbol.
struct DeviceIconResolution: Equatable {
    enum Kind: Equatable {
        case asset(Image)
        case symbol(String)
    }

    var kind: Kind
    var showRandomMACBadge: Bool
}

enum DeviceIconResolver {
    static func resolve(
        device: LANDevice,
        identity: DeviceIdentity,
        info: DeviceInfo?
    ) -> DeviceIconResolution {
        let random = device.randomMAC
        if let override = DeviceIconOverrides.symbolOrAsset(for: device.mac) {
            if let img = DeviceArt.image(named: override) ?? VendorIcons.image(named: override) {
                return DeviceIconResolution(kind: .asset(img), showRandomMACBadge: random)
            }
            return DeviceIconResolution(kind: .symbol(override), showRandomMACBadge: random)
        }
        if let pic = identity.productPicture {
            return DeviceIconResolution(kind: .asset(pic), showRandomMACBadge: random)
        }
        if let url = info?.upnpIconURL, !url.isEmpty {
            DeviceIconCache.prefetch(url)
            if let cached = DeviceIconCache.cachedImage(for: url) {
                return DeviceIconResolution(kind: .asset(cached), showRandomMACBadge: random)
            }
        }
        if let vendor = VendorIcons.image(for: identity, info: info) {
            return DeviceIconResolution(kind: .asset(vendor), showRandomMACBadge: random)
        }
        return DeviceIconResolution(kind: .symbol(identity.symbol), showRandomMACBadge: random)
    }
}

/// Compact list/detail icon with an optional random-MAC corner badge.
struct DeviceIconView: View {
    let device: LANDevice
    let identity: DeviceIdentity
    var info: DeviceInfo? = nil
    var size: CGFloat = 28
    var tint: Color = .accentColor

    var body: some View {
        let r = DeviceIconResolver.resolve(device: device, identity: identity, info: info)
        ZStack(alignment: .bottomTrailing) {
            Group {
                switch r.kind {
                case .asset(let image):
                    image
                        .resizable()
                        .scaledToFit()
                        .frame(width: size, height: size)
                case .symbol(let name):
                    Image(systemName: name)
                        .font(.system(size: size * 0.55, weight: .semibold))
                        .foregroundStyle(tint)
                        .symbolRenderingMode(.hierarchical)
                        .frame(width: size, height: size)
                        .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
                }
            }
            .accessibilityHidden(true)
            if r.showRandomMACBadge {
                Image(systemName: "shuffle")
                    .font(.system(size: max(8, size * 0.28), weight: .bold))
                    .foregroundStyle(.secondary)
                    .padding(2)
                    .background(.ultraThinMaterial, in: Circle())
                    .offset(x: 2, y: 2)
                    .accessibilityLabel("Случайный MAC")
            }
        }
        .frame(width: size + 2, height: size + 2)
    }
}
