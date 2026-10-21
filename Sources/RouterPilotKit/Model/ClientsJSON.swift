import Foundation

/// One client row from the helper's `clients-json` (see docs/DEVICE_ICONS_SPEC.md).
struct ClientFingerprint: Equatable, Codable, Sendable {
    var mac: String
    var ip: String = ""
    var isRandomMac: Bool = false
    var hostname: String = ""
    var mdnsModel: String = ""
    var dhcpVendorClass: String = ""
    var dhcpOptionsFingerprint: String = ""
    var upnpModel: String = ""
    var upnpIconURL: String = ""
    /// Filled on the app from `OUI` when the helper leaves it empty.
    var ouiVendor: String = ""
    var rssi: Int?

    enum CodingKeys: String, CodingKey {
        case mac, ip, hostname, rssi
        case isRandomMac = "is_random_mac"
        case mdnsModel = "mdns_model"
        case dhcpVendorClass = "dhcp_vendor_class"
        case dhcpOptionsFingerprint = "dhcp_options_fingerprint"
        case upnpModel = "upnp_model"
        case upnpIconURL = "upnp_icon_url"
        case ouiVendor = "oui_vendor"
    }

    /// Merge helper JSON into `DeviceInfo` fields used by `DeviceIdentity`.
    func asDeviceInfo() -> DeviceInfo {
        var info = DeviceInfo(mac: mac.lowercased())
        info.model = mdnsModel
        info.dhcpVendor = dhcpVendorClass
        info.dhcpOptionsFingerprint = dhcpOptionsFingerprint
        info.upnpModel = upnpModel
        info.upnpIconURL = upnpIconURL
        return info
    }

    mutating func fillOUI() {
        guard !isRandomMac, ouiVendor.isEmpty else { return }
        ouiVendor = OUI.vendor(mac) ?? ""
    }
}

struct ClientsJSON: Equatable, Codable, Sendable {
    var clients: [ClientFingerprint] = []

    static func parse(_ text: String) -> ClientsJSON? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = trimmed.data(using: .utf8),
              var decoded = try? JSONDecoder().decode(ClientsJSON.self, from: data) else { return nil }
        for i in decoded.clients.indices {
            decoded.clients[i].mac = decoded.clients[i].mac.lowercased()
            decoded.clients[i].fillOUI()
        }
        return decoded
    }

    /// MAC → fingerprint for icon / identity merges.
    var byMAC: [String: ClientFingerprint] {
        Dictionary(uniqueKeysWithValues: clients.map { ($0.mac.lowercased(), $0) })
    }
}
