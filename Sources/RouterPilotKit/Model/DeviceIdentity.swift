import Foundation
#if os(macOS)
import AppKit
import UniformTypeIdentifiers
#endif

/// What a device says about itself, from the helper's `device-info`
/// (mDNS / DNS-SD answers, UPnP description, DHCP vendor class).
struct DeviceInfo: Equatable {
    let mac: String
    /// Apple product id (Mac16,10, AppleTV11,1), Chromecast / HomeKit / printer model.
    var model = ""
    /// Name it announces its services under: "Кухня", "Aqara-Hub-M1S-369F".
    var name = ""
    /// DNS-SD service types: airplay, companion-link, googlecast, hap…
    var services: Set<String> = []
    /// HomeKit accessory category (5 lightbulb, 2 bridge, 17 camera…).
    var homekit: Int?
    var upnpVendor = ""
    var upnpModel = ""
    /// UPnP device type: MediaRenderer, InternetGatewayDevice…
    var upnpType = ""
    /// DHCP option 60: android-dhcp-14, MSFT 5.0, dhcpcd-…
    var dhcpVendor = ""
    /// DHCP option 55 list from `clients-json`, comma-separated.
    var dhcpOptionsFingerprint = ""
    /// http URL on this device's own address, or empty.
    var upnpIconURL = ""

    /// Devices keyed by MAC, and whether the DHCP vendor hook is on.
    static func parse(_ text: String) -> (devices: [String: DeviceInfo], vendorHook: Bool) {
        var out: [String: DeviceInfo] = [:]
        var hook = false
        for line in text.split(whereSeparator: \.isNewline) {
            if line.hasPrefix("vendor_hook=") { hook = line.hasSuffix("=1"); continue }
            var f = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            guard f.count >= 8, (f[0].count == 17 || f[0].hasPrefix("ip:")) else { continue }
            if f.count < 9 { f += Array(repeating: "", count: 9 - f.count) }
            let mac = f[0].lowercased()
            out[mac] = DeviceInfo(mac: mac, model: f[1], name: f[2],
                                  services: Set(f[3].split(separator: ",").map(String.init)),
                                  homekit: Int(f[4]), upnpVendor: f[5], upnpModel: f[6], upnpType: f[7],
                                  dhcpVendor: f[8])
        }
        return (out, hook)
    }
}

enum DeviceKind: String, CaseIterable {
    case phone, tablet, laptop, desktop, watch, tv, streamer, speaker, console, printer, camera
    case light, plug, sensor, hub, climate, vacuum, lock, router, storage, smartHome, computer, unknown

    var title: String {
        switch self {
        case .phone: return L("Телефон")
        case .tablet: return L("Планшет")
        case .laptop: return L("Ноутбук")
        case .desktop: return L("Компьютер")
        case .watch: return L("Часы")
        case .tv: return L("Телевизор")
        case .streamer: return L("ТВ-приставка")
        case .speaker: return L("Колонка")
        case .console: return L("Игровая приставка")
        case .printer: return L("Принтер")
        case .camera: return L("Камера")
        case .light: return L("Свет")
        case .plug: return L("Розетка или выключатель")
        case .sensor: return L("Датчик")
        case .hub: return L("Хаб умного дома")
        case .climate: return L("Климат")
        case .vacuum: return L("Робот-пылесос")
        case .lock: return L("Замок")
        case .router: return L("Сетевое устройство")
        case .storage: return L("Хранилище")
        case .smartHome: return L("Умный дом")
        case .computer: return L("Компьютер")
        case .unknown: return L("Устройство")
        }
    }

    /// SF Symbol for the kind when the model gives nothing better.
    var symbol: String {
        switch self {
        case .phone: return "smartphone"
        case .tablet: return "ipad"
        case .laptop: return "laptopcomputer"
        case .desktop: return "desktopcomputer"
        case .watch: return "applewatch"
        case .tv: return "tv"
        case .streamer: return "mediastick"
        case .speaker: return "hifispeaker"
        case .console: return "gamecontroller"
        case .printer: return "printer"
        case .camera: return "web.camera"
        case .light: return "lightbulb"
        case .plug: return "powerplug"
        case .sensor: return "sensor"
        case .hub: return "homekit"
        case .climate: return "air.purifier"
        case .vacuum: return "fan"
        case .lock: return "lock"
        case .router: return "wifi.router"
        case .storage: return "externaldrive.connected.to.line.below"
        case .smartHome: return "homekit"
        case .computer: return "pc"
        case .unknown: return "questionmark.circle"
        }
    }
}

/// Maker, model, kind and picture of a LAN device, put together from what
/// it announces (mDNS, UPnP, DHCP), its name and the maker of its network
/// card (OUI; only for a real, not a private random MAC). Everything is
/// worked out locally: no lookups on the internet.
struct DeviceIdentity: Equatable {
    enum Source: String { case mdns, upnp, dhcp, hostname, oui }

    var manufacturer: String?
    /// Readable model: "Mac mini (M4)", "iPhone 16 Pro", "Aqara Hub M1S".
    var model: String?
    /// Apple product id when known (Mac16,10): the key for `productImage` on the Mac.
    var modelCode: String?
    var kind: DeviceKind = .unknown
    /// SF Symbol for the model or kind.
    var symbol = DeviceKind.unknown.symbol
    /// Name the device announces itself under ("Кухня"), without the "(1234)" AirPlay adds.
    var announcedName: String?
    /// Operating system hint from DHCP: "Android 14", "Windows".
    var system: String?
    /// Where the kind came from: strongest evidence first.
    var sources: [Source] = []

    /// "Apple · Mac mini (M4)" or the kind's title.
    var summary: String {
        let parts = [manufacturer, model].compactMap { $0 }
        if parts.isEmpty { return kind.title }
        if let m = manufacturer, let mo = model, mo.hasPrefix(m) { return mo }
        return parts.joined(separator: " · ")
    }

    static func resolve(_ device: LANDevice, info: DeviceInfo?) -> DeviceIdentity {
        var id = DeviceIdentity()
        let names = [device.hostname, device.staticName, device.mdnsName, device.alias, info?.name ?? ""]
            .filter { !$0.isEmpty && $0 != "*" }
        let nameGuessed = names.lazy.compactMap { Self.fromHostname($0) }.first
        let isNamedAppleMobile = nameGuessed?.maker == "Apple" && (nameGuessed?.kind == .phone || nameGuessed?.kind == .tablet)
        let services = info?.services ?? []

        func set(_ kind: DeviceKind, _ source: Source, symbol: String? = nil) {
            guard id.kind == .unknown else { return }
            id.kind = kind
            id.symbol = symbol ?? kind.symbol
            if !id.sources.contains(source) { id.sources.append(source) }
        }

        if let info, !info.name.isEmpty, !Self.factoryName(info.name) {
            let n = info.name.replacingOccurrences(of: #"\s*\(\d+\)$"#, with: "", options: .regularExpression)
            if !n.isEmpty { id.announcedName = n }
        }

        // 1. Apple product id: exact model and kind (never put a desktop/Mac
        // model onto a device whose name explicitly says iPhone or iPad).
        if let code = info?.model, let apple = AppleModels.lookup(code),
           !(isNamedAppleMobile && apple.kind != .phone && apple.kind != .tablet) {
            id.manufacturer = "Apple"
            id.model = apple.name
            id.modelCode = apple.code
            set(apple.kind, .mdns, symbol: apple.symbol)
        }

        // 2. HomeKit category, Chromecast, printers and other announced services.
        if let info {
            if let ci = info.homekit, let k = Self.homekit[ci] { set(k.0, .mdns, symbol: k.1) }
            if id.model == nil, !info.model.isEmpty, id.kind != .unknown || !services.isEmpty {
                id.model = Self.readable(model: info.model, name: info.name)
            }
            if services.contains("googlecast") { set(.streamer, .mdns, symbol: "mediastick") }
            if services.contains("androidtvremote2") { set(.tv, .mdns); id.model = id.model ?? "Android TV" }
            if services.contains("apple-mobdev2") || services.contains("remotepairing") {
                id.manufacturer = "Apple"
                let tablet = names.contains { $0.localizedCaseInsensitiveContains("ipad") || $0.localizedCaseInsensitiveContains("айпад") }
                set(tablet ? .tablet : .phone, .mdns, symbol: tablet ? "ipad" : "iphone")
                id.model = id.model ?? (tablet ? "iPad" : "iPhone")
            }
            if !services.isDisjoint(with: ["ipp", "ipps", "printer", "pdl-datastream"]) { set(.printer, .mdns) }
            if services.contains("aqara") { set(.hub, .mdns); id.manufacturer = id.manufacturer ?? "Aqara" }
            if services.contains("miio") {
                id.manufacturer = id.manufacturer ?? "Xiaomi"
                if let k = Self.fromHostname(info.model) ?? Self.fromHostname(info.name) {
                    set(k.kind, .mdns, symbol: k.symbol)
                    if let maker = k.maker { id.manufacturer = maker }
                } else {
                    set(.smartHome, .mdns)
                }
            }
            if services.contains("esphomelib") {
                set(.smartHome, .mdns)
                id.manufacturer = id.manufacturer ?? "ESPHome"
            }
            if services.contains("matter") {
                set(.smartHome, .mdns)
            }
            if !services.isDisjoint(with: ["spotify-connect", "sonos"]) { set(.speaker, .mdns) }
            if services.contains("raop"), !services.contains("companion-link") { set(.speaker, .mdns) }
            if services.contains("adisk") { set(.storage, .mdns) }
        }

        // 3. UPnP description.
        if let info, !info.upnpModel.isEmpty || !info.upnpVendor.isEmpty {
            if !info.upnpVendor.isEmpty { id.manufacturer = id.manufacturer ?? Self.shortVendor(info.upnpVendor) }
            if id.model == nil, !info.upnpModel.isEmpty { id.model = info.upnpModel }
            switch info.upnpType {
            case "MediaRenderer", "MediaServer": set(.tv, .upnp)
            case "InternetGatewayDevice", "WLANAccessPointDevice": set(.router, .upnp)
            case "Printer": set(.printer, .upnp)
            default: break
            }
        }

        // 4. DHCP vendor class: the operating system.
        if let v = info?.dhcpVendor, !v.isEmpty {
            if let m = v.range(of: #"^android-dhcp-(\d+)"#, options: .regularExpression) {
                id.system = "Android " + v[m].replacingOccurrences(of: "android-dhcp-", with: "")
                set(.phone, .dhcp)
            } else if v.hasPrefix("MSFT") {
                id.system = "Windows"
                set(.computer, .dhcp)
            } else if v.lowercased().contains("linux") || v.hasPrefix("dhcpcd") {
                id.system = "Linux"
            }
        }

        // 5. The name from DHCP, static reservation, mDNS or user alias.
        for candidate in names {
            if let k = Self.fromHostname(candidate) {
                set(k.kind, .hostname, symbol: k.symbol)
                if id.manufacturer == nil { id.manufacturer = k.maker }
                if id.model == nil, let m = Self.modelFromHostname(candidate) { id.model = m }
                break
            }
        }
        if id.model == nil {
            for candidate in names {
                if let m = Self.modelFromHostname(candidate) { id.model = m; break }
            }
        }
        if id.manufacturer == "Apple", id.model == nil {
            switch id.kind {
            case .phone: id.model = "iPhone"; id.symbol = "iphone"
            case .tablet: id.model = "iPad"; id.symbol = "ipad"
            default: break
            }
        }

        // 6. Maker of the network card; private addresses tell nothing.
        if !device.randomMAC, let vendor = OUI.vendor(device.mac) {
            if id.manufacturer == nil { id.manufacturer = vendor; id.sources.append(.oui) }
            if let k = Self.vendorKinds[vendor] { set(k, .oui) }
            if vendor == "Apple", id.kind == .unknown { id.symbol = "applelogo" }
        }
        return id
    }

    // MARK: Tables

    /// HomeKit accessory categories.
    static let homekit: [Int: (DeviceKind, String)] = [
        2: (.hub, "homekit"), 3: (.climate, "fan"), 4: (.smartHome, "door.garage.closed"), 5: (.light, "lightbulb"),
        6: (.lock, "lock"), 7: (.plug, "poweroutlet.type.f"), 8: (.plug, "lightswitch.on"),
        9: (.climate, "thermometer.medium"), 10: (.sensor, "sensor"), 11: (.smartHome, "shield.lefthalf.filled"),
        12: (.smartHome, "door.left.hand.closed"), 13: (.smartHome, "window.vertical.closed"),
        14: (.smartHome, "blinds.horizontal.closed"), 15: (.plug, "button.programmable"),
        16: (.router, "wifi.router"), 17: (.camera, "web.camera"), 18: (.camera, "video.doorbell"),
        19: (.climate, "air.purifier"), 20: (.climate, "heater.vertical"), 21: (.climate, "air.conditioner.horizontal"),
        22: (.climate, "humidifier"), 23: (.climate, "dehumidifier"), 24: (.streamer, "appletv"),
        26: (.speaker, "hifispeaker"), 28: (.smartHome, "sprinkler.and.droplets"), 29: (.smartHome, "spigot"),
        30: (.smartHome, "shower"), 31: (.tv, "tv"), 33: (.router, "wifi.router"), 34: (.speaker, "hifispeaker"),
        35: (.streamer, "mediastick"), 36: (.streamer, "mediastick"),
    ]

    /// Makers whose network cards go into one kind of thing only.
    static let vendorKinds: [String: DeviceKind] = [
        "Sony PlayStation": .console, "Nintendo": .console, "Valve": .console,
        "Roku": .streamer, "Sonos": .speaker, "Bose": .speaker,
        "Yeelight": .light, "Aqara": .smartHome, "Tuya": .smartHome, "Espressif": .smartHome,
        "Shelly": .plug, "Sonoff": .plug, "Synology": .storage,
        "Canon": .printer, "Epson": .printer, "Brother": .printer,
        "Dreame": .vacuum, "Roborock": .vacuum, "Ecovacs": .vacuum,
        "Hikvision": .camera, "Dahua": .camera, "EZVIZ": .camera, "Arlo": .camera, "Ring": .camera,
        "Raspberry Pi": .computer, "Keenetic": .router, "MikroTik": .router, "Ubiquiti": .router,
    ]

    private static let hostRules: [(pattern: String, kind: DeviceKind, symbol: String?, maker: String?)] = [
        (#"(^|[^a-zа-яё])(iphone|айфон)"#, .phone, "iphone", "Apple"),
        (#"(^|[^a-zа-яё])(ipad|айпад)"#, .tablet, "ipad", "Apple"),
        (#"(^|[^a-zа-яё])macbook"#, .laptop, "laptopcomputer", "Apple"),
        (#"(^|[^a-zа-яё])imac"#, .desktop, "desktopcomputer", "Apple"),
        (#"(^|[^a-zа-яё])mac-?mini"#, .desktop, "macmini", "Apple"),
        (#"(^|[^a-zа-яё])apple-?tv"#, .streamer, "appletv", "Apple"),
        (#"^(galaxy|sm-[a-z]\d)"#, .phone, nil, "Samsung"), (#"^(redmi|poco|mi-?\d|xiaomi)"#, .phone, nil, "Xiaomi"),
        (#"^(huawei|honor)"#, .phone, nil, nil), (#"^(oneplus|oppo|vivo|realme|pixel|moto)"#, .phone, nil, nil),
        (#"^android"#, .phone, nil, nil),
        (#"^(mitv|mibox|lgwebostv|lg-?webos|\[tv\]|samsung-?tv|tv-|.*-tv$|androidtv|bravia|chromecast|телевизор|тв)"#, .tv, nil, nil),
        (#"^(ps[345]|playstation)"#, .console, nil, "Sony"), (#"^(nintendo|switch)"#, .console, nil, "Nintendo"),
        (#"^xbox"#, .console, nil, "Microsoft"),
        (#"^(yeelink|yeelight|philips-hue|wiz_)"#, .light, nil, nil),
        (#"^(lumi-gateway|aqara)"#, .hub, nil, "Aqara"),
        (#"^(zhimi-air|.*purifier|.*humidifier)"#, .climate, nil, nil),
        (#"^(roborock|dreame|viomi|.*vacuum|пылесос)"#, .vacuum, nil, nil),
        (#"^(chuangmi|isa-camera|.*camera|ipcam|ezviz|hikvision)"#, .camera, nil, nil),
        (#"^(tasmota|shelly|sonoff|.*-plug|.*socket)"#, .plug, nil, nil),
        (#"^(esp[_-]|espressif)"#, .smartHome, nil, "Espressif"),
        (#"^(hp[a-f0-9]{6}|epson|brn|brw|canon|.*printer)"#, .printer, nil, nil),
        (#"^(desktop-|win-|.*-pc$)"#, .computer, nil, nil), (#"^laptop-"#, .laptop, nil, nil),
        (#"^(raspberrypi|ubuntu|debian|fedora)"#, .computer, "cpu", nil),
        (#"^(kindle)"#, .tablet, nil, "Amazon"), (#"^(echo|alexa)"#, .speaker, nil, "Amazon"),
        (#"^(yandex|station|яндекс|станция|колонка)"#, .speaker, nil, "Yandex"),
        (#"^(synology|diskstation|nas)"#, .storage, nil, nil),
    ]

    static func fromHostname(_ host: String) -> (kind: DeviceKind, symbol: String?, maker: String?)? {
        let h = host.lowercased()
        guard !h.isEmpty else { return nil }
        for r in hostRules where h.range(of: r.pattern, options: .regularExpression) != nil {
            return (r.kind, r.symbol, r.maker)
        }
        return nil
    }

    /// Android phones ask DHCP for their product name: "Galaxy-A36-5G", "Redmi-Note-13".
    static func modelFromHostname(_ host: String) -> String? {
        guard host.range(of: #"^(Galaxy|Redmi|POCO|Xiaomi|Pixel|OnePlus|HUAWEI|HONOR|realme|OPPO|vivo|moto)[-_ ]"#,
                         options: [.regularExpression, .caseInsensitive]) != nil else { return nil }
        let m = host.replacingOccurrences(of: #"[-_]+"#, with: " ", options: .regularExpression)
        return m.trimmingCharacters(in: .whitespaces)
    }

    /// "Product-1A2B": the name a HomeKit or Chromecast device ships with.
    static func factoryName(_ name: String) -> Bool {
        name.range(of: #"-[0-9A-Fa-f]{4}$"#, options: .regularExpression) != nil
    }

    /// HomeKit and Chromecast names are "Product Name-1A2B" until someone
    /// renames them: the product name is the best model there is.
    static func readable(model: String, name: String) -> String {
        if factoryName(name) {
            var n = String(name.dropLast(5)).replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "_", with: " ")
            n = n.replacingOccurrences(of: #"([a-z])([A-Z])"#, with: "$1 $2", options: .regularExpression)
            n = n.replacingOccurrences(of: #"([A-Z]{2,})([A-Z][a-z])"#, with: "$1 $2", options: .regularExpression)
            if n.count >= 3 { return n }
        }
        return model
    }

    static func shortVendor(_ v: String) -> String {
        let cleaned = v.replacingOccurrences(of: #"[,.]?\s*(Co\.?,?\s*Ltd\.?|Inc\.?|Corporation|Corp\.?|Ltd\.?|GmbH|LLC|Electronics)\.?$"#,
                                             with: "", options: [.regularExpression, .caseInsensitive])
        return cleaned.trimmingCharacters(in: .whitespaces)
    }
}

#if os(macOS)
extension DeviceIdentity {
    /// Apple's own picture of the model (Mac16,10 → Mac mini 2024), from
    /// the type declarations macOS ships with. Nil for other makers and
    /// for models this macOS does not know yet. iOS uses bundled PNGs via
    /// `productPicture` / `DeviceArt` (scripts/export-device-art.swift).
    var productImage: NSImage? {
        guard let code = modelCode,
              let t = UTType(tag: code, tagClass: UTTagClass(rawValue: "com.apple.device-model-code"), conformingTo: nil),
              !t.isDynamic else { return nil }
        return NSWorkspace.shared.icon(for: t)
    }
}
#endif

/// Maker of a network card by the first three bytes of its MAC, from the
/// IEEE registry bundled with the app (scripts/make-oui.py).
enum OUI {
    private static let bundle: Bundle? = {
        let name = "RouterPilot_RouterPilotKit.bundle"
        let bases = [Bundle.main.resourceURL, Bundle.main.bundleURL, Bundle.main.executableURL?.deletingLastPathComponent()]
        for base in bases.compactMap({ $0 }) {
            if let b = Bundle(url: base.appendingPathComponent(name)) { return b }
        }
        return Bundle.module
    }()

    private static let table: [UInt32: String] = {
        guard let url = bundle?.url(forResource: "oui", withExtension: "txt")
                ?? Bundle.module.url(forResource: "oui", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return [:] }
        var t: [UInt32: String] = [:]
        t.reserveCapacity(41_000)
        for line in text.split(separator: "\n") where line.first != "#" {
            guard let tab = line.firstIndex(of: "\t"), let p = UInt32(line[..<tab], radix: 16) else { continue }
            t[p] = String(line[line.index(after: tab)...])
        }
        return t
    }()

    static func warmUp() {
        Task.detached(priority: .utility) {
            _ = table.count
        }
    }

    static func vendor(_ mac: String) -> String? {
        let hex = mac.replacingOccurrences(of: ":", with: "").replacingOccurrences(of: "-", with: "")
        guard hex.count >= 6, let p = UInt32(hex.prefix(6), radix: 16) else { return nil }
        return table[p]
    }
}

/// This device's Apple product id (iPhone17,3, Mac16,10). Empty on the
/// simulator. iOS puts the id in `utsname.machine`; macOS keeps the CPU
/// arch there and exposes the product id as `hw.model`.
enum SelfDevice {
    static var modelCode: String? {
        #if os(iOS) && !targetEnvironment(macCatalyst)
        var uts = utsname()
        guard uname(&uts) == 0 else { return nil }
        let machine = uts.machine
        let code = withUnsafeBytes(of: machine) { raw in
            raw.withMemoryRebound(to: CChar.self) { chars in
                String(cString: chars.baseAddress!)
            }
        }
        #else
        var size = 0
        guard sysctlbyname("hw.model", nil, &size, nil, 0) == 0, size > 1 else { return nil }
        var buf = [CChar](repeating: 0, count: size)
        guard sysctlbyname("hw.model", &buf, &size, nil, 0) == 0 else { return nil }
        let code = String(cString: buf)
        #endif
        // Real product ids look like iPhone17,3 / Mac16,10; simulators say arm64.
        guard code.range(of: #"^[A-Za-z]+\d+,\d+$"#, options: .regularExpression) != nil else { return nil }
        return code
    }
}

/// Apple product ids to names. macOS knows most of them itself (UTType),
/// iOS knows only old ones, so the common ones are listed here.
enum AppleModels {
    struct Model {
        let code: String
        let name: String
        let kind: DeviceKind
        let symbol: String
    }

    static func lookup(_ raw: String) -> Model? {
        let code = boards[raw] ?? raw
        if let n = names[code] {
            let localized = localizedGenerationNames[n] ?? n
            return Model(code: code, name: localized, kind: kind(code, name: n), symbol: symbol(code, name: n))
        }
        guard let family = family(code) else { return nil }
        var name = family
        #if os(macOS)
        if let t = UTType(tag: code, tagClass: UTTagClass(rawValue: "com.apple.device-model-code"), conformingTo: nil),
           !t.isDynamic, let d = t.localizedDescription {
            name = d
            if let year = t.identifier.range(of: #"-(20\d\d)"#, options: .regularExpression) {
                name += " (" + t.identifier[year].dropFirst() + ")"
            }
        }
        #endif
        return Model(code: code, name: name, kind: kind(code, name: name), symbol: symbol(code, name: name))
    }

    private static func family(_ code: String) -> String? {
        let prefixes: [(String, String)] = [
            ("iPhone", "iPhone"), ("iPad", "iPad"), ("iPod", "iPod touch"), ("Watch", "Apple Watch"),
            ("AppleTV", "Apple TV"), ("AudioAccessory", "HomePod"), ("MacBookAir", "MacBook Air"),
            ("MacBookPro", "MacBook Pro"), ("MacBook", "MacBook"), ("Macmini", "Mac mini"), ("iMac", "iMac"),
            ("MacPro", "Mac Pro"), ("Mac", "Mac"), ("RealityDevice", "Apple Vision Pro"),
        ]
        guard code.range(of: #"^[A-Za-z]+\d+,\d+$"#, options: .regularExpression) != nil else { return nil }
        return prefixes.first { code.hasPrefix($0.0) }?.1
    }

    private static func kind(_ code: String, name: String) -> DeviceKind {
        if code.hasPrefix("iPhone") || code.hasPrefix("iPod") { return .phone }
        if code.hasPrefix("iPad") { return .tablet }
        if code.hasPrefix("Watch") { return .watch }
        if code.hasPrefix("AppleTV") { return .streamer }
        if code.hasPrefix("AudioAccessory") { return .speaker }
        if name.hasPrefix("MacBook") { return .laptop }
        return .desktop
    }

    private static func symbol(_ code: String, name: String) -> String {
        if code.hasPrefix("iPhone") || code.hasPrefix("iPod") { return "iphone" }
        if code.hasPrefix("iPad") { return "ipad" }
        if code.hasPrefix("Watch") { return "applewatch" }
        if code.hasPrefix("AppleTV") { return "appletv" }
        if code.hasPrefix("AudioAccessory") { return name.contains("mini") ? "homepodmini" : "homepod" }
        if code.hasPrefix("RealityDevice") { return "visionpro" }
        if name.hasPrefix("MacBook") { return "laptopcomputer" }
        if name.hasPrefix("Mac mini") { return "macmini" }
        if name.hasPrefix("Mac Studio") { return "macstudio" }
        if name.hasPrefix("Mac Pro") { return "macpro.gen3" }
        return "desktopcomputer"
    }

    /// Board names some devices give in _device-info instead of the product id.
    private static let boards: [String: String] = [
        "J305AP": "AppleTV11,1", "J255AP": "AppleTV14,1", "J105aAP": "AppleTV6,2", "J42dAP": "AppleTV5,3",
        "B520AP": "AudioAccessory5,1", "B238aAP": "AudioAccessory1,1", "B620AP": "AudioAccessory6,1",
    ]

    private static let names: [String: String] = [
        // Mac mini
        "Macmini8,1": "Mac mini (2018)", "Macmini9,1": "Mac mini (M1)", "Mac14,3": "Mac mini (M2)",
        "Mac14,12": "Mac mini (M2 Pro)", "Mac16,10": "Mac mini (M4)", "Mac16,11": "Mac mini (M4 Pro)",
        // MacBook Air
        "MacBookAir10,1": "MacBook Air (M1)", "Mac14,2": "MacBook Air 13″ (M2)", "Mac14,15": "MacBook Air 15″ (M2)",
        "Mac15,12": "MacBook Air 13″ (M3)", "Mac15,13": "MacBook Air 15″ (M3)",
        "Mac16,12": "MacBook Air 13″ (M4)", "Mac16,13": "MacBook Air 15″ (M4)",
        // MacBook Pro
        "MacBookPro17,1": "MacBook Pro 13″ (M1)", "MacBookPro18,3": "MacBook Pro 14″ (M1 Pro)",
        "MacBookPro18,4": "MacBook Pro 14″ (M1 Max)", "MacBookPro18,1": "MacBook Pro 16″ (M1 Pro)",
        "MacBookPro18,2": "MacBook Pro 16″ (M1 Max)", "Mac14,7": "MacBook Pro 13″ (M2)",
        "Mac14,9": "MacBook Pro 14″ (M2 Pro)", "Mac14,5": "MacBook Pro 14″ (M2 Max)",
        "Mac14,10": "MacBook Pro 16″ (M2 Pro)", "Mac14,6": "MacBook Pro 16″ (M2 Max)",
        "Mac15,3": "MacBook Pro 14″ (M3)", "Mac15,6": "MacBook Pro 14″ (M3 Pro)", "Mac15,8": "MacBook Pro 14″ (M3 Max)",
        "Mac15,10": "MacBook Pro 14″ (M3 Max)", "Mac15,7": "MacBook Pro 16″ (M3 Pro)",
        "Mac15,9": "MacBook Pro 16″ (M3 Max)", "Mac15,11": "MacBook Pro 16″ (M3 Max)",
        "Mac16,1": "MacBook Pro 14″ (M4)", "Mac16,6": "MacBook Pro 14″ (M4 Max)", "Mac16,8": "MacBook Pro 14″ (M4 Pro)",
        "Mac16,5": "MacBook Pro 16″ (M4 Max)", "Mac16,7": "MacBook Pro 16″ (M4 Pro)",
        // iMac, Mac Studio, Mac Pro
        "iMac21,1": "iMac 24″ (M1)", "iMac21,2": "iMac 24″ (M1)", "Mac15,4": "iMac 24″ (M3)", "Mac15,5": "iMac 24″ (M3)",
        "Mac16,2": "iMac 24″ (M4)", "Mac16,3": "iMac 24″ (M4)",
        "Mac13,1": "Mac Studio (M1 Max)", "Mac13,2": "Mac Studio (M1 Ultra)", "Mac14,13": "Mac Studio (M2 Max)",
        "Mac14,14": "Mac Studio (M2 Ultra)", "Mac16,9": "Mac Studio (M4 Max)", "Mac15,14": "Mac Studio (M3 Ultra)",
        "Mac14,8": "Mac Pro (M2 Ultra)",
        // iPhone
        "iPhone12,1": "iPhone 11", "iPhone12,3": "iPhone 11 Pro", "iPhone12,5": "iPhone 11 Pro Max",
        "iPhone12,8": "iPhone SE (2-го поколения)", "iPhone13,1": "iPhone 12 mini", "iPhone13,2": "iPhone 12",
        "iPhone13,3": "iPhone 12 Pro", "iPhone13,4": "iPhone 12 Pro Max", "iPhone14,4": "iPhone 13 mini",
        "iPhone14,5": "iPhone 13", "iPhone14,2": "iPhone 13 Pro", "iPhone14,3": "iPhone 13 Pro Max",
        "iPhone14,6": "iPhone SE (3-го поколения)", "iPhone14,7": "iPhone 14", "iPhone14,8": "iPhone 14 Plus",
        "iPhone15,2": "iPhone 14 Pro", "iPhone15,3": "iPhone 14 Pro Max", "iPhone15,4": "iPhone 15",
        "iPhone15,5": "iPhone 15 Plus", "iPhone16,1": "iPhone 15 Pro", "iPhone16,2": "iPhone 15 Pro Max",
        "iPhone17,1": "iPhone 16 Pro", "iPhone17,2": "iPhone 16 Pro Max", "iPhone17,3": "iPhone 16",
        "iPhone17,4": "iPhone 16 Plus", "iPhone17,5": "iPhone 16e", "iPhone18,1": "iPhone 17 Pro",
        "iPhone18,2": "iPhone 17 Pro Max", "iPhone18,3": "iPhone 17", "iPhone18,4": "iPhone Air",
        // Apple TV, HomePod
        "AppleTV5,3": "Apple TV HD", "AppleTV6,2": "Apple TV 4K", "AppleTV11,1": "Apple TV 4K (2-го поколения)",
        "AppleTV14,1": "Apple TV 4K (3-го поколения)", "AudioAccessory1,1": "HomePod",
        "AudioAccessory5,1": "HomePod mini", "AudioAccessory6,1": "HomePod (2-го поколения)",
    ]

    private static var localizedGenerationNames: [String: String] {
        [
            "iPhone SE (2-го поколения)": L("iPhone SE (2-го поколения)"),
            "iPhone SE (3-го поколения)": L("iPhone SE (3-го поколения)"),
            "Apple TV 4K (2-го поколения)": L("Apple TV 4K (2-го поколения)"),
            "Apple TV 4K (3-го поколения)": L("Apple TV 4K (3-го поколения)"),
            "HomePod (2-го поколения)": L("HomePod (2-го поколения)"),
        ]
    }
}
