import CryptoKit
import Foundation

/// The app's knowledge of a router feature is deliberately three-valued: a
/// failed probe must not turn a previously available feature into "absent".
enum FeatureAvailability: String, Codable {
    case available, unavailable, unknown
}

enum RouterFeature: String, CaseIterable, Identifiable {
    case internet, pppoe, wifi, lan, devices, deviceRegistry, deviceUsage, customRouting, watchdog, usage, upnp, adblock

    var id: String { rawValue }

    var title: String {
        switch self {
        case .internet: "Интернет-подключение"
        case .pppoe: "PPPoE"
        case .wifi: "Wi-Fi"
        case .lan: "LAN и порты"
        case .devices: "Устройства"
        case .deviceRegistry: "Реестр своих устройств"
        case .deviceUsage: "Трафик по устройствам"
        case .customRouting: "Режимы RouterPilot"
        case .watchdog: "Сторож туннелей"
        case .usage: "История трафика"
        case .upnp: "UPnP"
        case .adblock: "Блокировка рекламы"
        }
    }
}

/// A read-only, per-router capability snapshot. It contains no passwords,
/// private keys, WAN credentials, or full UCI configuration.
struct RouterCapabilities {
    var fingerprint: String
    var model: String
    var firmware: String
    var board: String
    var openWrt: FeatureAvailability
    var helperInstalled: FeatureAvailability
    var helperCompatible: FeatureAvailability
    var routing: FeatureAvailability
    var watchdog: FeatureAvailability
    var internet: FeatureAvailability
    var pppoe: FeatureAvailability
    var wifi: FeatureAvailability
    var lan: FeatureAvailability
    var usage: FeatureAvailability
    var deviceUsage: FeatureAvailability
    var upnp: FeatureAvailability
    var adblock: FeatureAvailability
    /// `apk` on OpenWrt 25, `opkg` on older releases, or empty when neither answered.
    var packageManager: String
    var installedPackages: [String]
    /// Radio bands reported by UCI, such as `2g` and `5g`.
    var radios: [String]
    /// Physical port names from sysfs (`lan1`, `wan`), including empty ports.
    var ports: [String]
    var checkedAt: Date

    static let helperSHA256 = SHA256.hash(data: Data(RouterHelperScript.text.utf8))
        .map { String(format: "%02x", $0) }.joined()

    /// This cheap key runs once when connecting, never when opening a page.
    /// Package and custom-program metadata is included so removals invalidate
    /// the cached feature list without repeatedly performing the full probe.
    static let fingerprintScript = #"""
    # routerpilot-capability-fingerprint; read-only
    {
        cat /etc/openwrt_version 2>/dev/null
        uname -r
        ls -l /lib/apk/db/installed /usr/lib/opkg/status /etc/config/network /etc/config/wireless /etc/config/nlbwmon /etc/vpnsplit/pilot.sh /etc/vpnsplit/tunnel-routes.sh /etc/vpnsplit/failover.sh /etc/init.d/vpnfailover /etc/init.d/zapret2 /etc/init.d/miniupnpd /etc/init.d/adblock-fast 2>/dev/null
    } | cksum | awk '{print $1 "-" $2}'
    """#

    /// All commands are observations; even an unsupported router is unchanged.
    static let probeScript = #"""
    # routerpilot-capability-probe; read-only
    echo routerpilot_probe=1
    if [ -r /etc/openwrt_release ]; then echo openwrt=1; else echo openwrt=0; fi
    printf 'board=%s\n' "$(cat /tmp/sysinfo/board_name 2>/dev/null | tr -d '\r\n')"
    printf 'model=%s\n' "$(cat /tmp/sysinfo/model 2>/dev/null | tr -d '\r\n')"
    printf 'firmware=%s\n' "$(sed -n "s/^DISTRIB_DESCRIPTION='\(.*\)'/\1/p" /etc/openwrt_release 2>/dev/null | tr -d '\r\n')"
    if [ -f /etc/vpnsplit/pilot.sh ]; then
        echo helper=1
        printf 'helper_sha256=%s\n' "$(sha256sum /etc/vpnsplit/pilot.sh 2>/dev/null | awk '{print $1}')"
    else echo helper=0; fi
    if [ -f /etc/vpnsplit/tunnel-routes.sh ]; then echo routing=1; else echo routing=0; fi
    if [ -f /etc/vpnsplit/failover.sh ] && [ -x /etc/init.d/vpnfailover ]; then echo watchdog=1; else echo watchdog=0; fi
    if command -v ubus >/dev/null 2>&1 && command -v uci >/dev/null 2>&1; then echo internet=1; else echo internet=0; fi
    if command -v ubus >/dev/null 2>&1 && command -v jsonfilter >/dev/null 2>&1 &&
       ubus call network get_proto_handlers 2>/dev/null | jsonfilter -e '@.pppoe' 2>/dev/null | grep -q .; then
        echo pppoe=1
    else echo pppoe=0; fi
    if [ -r /etc/config/wireless ]; then echo wifi=1; else echo wifi=0; fi
    if [ -d /sys/class/net/br-lan ]; then echo lan=1; else echo lan=0; fi
    pkg_has() {
        if command -v apk >/dev/null 2>&1; then apk info -e "$1" >/dev/null 2>&1; return; fi
        if command -v opkg >/dev/null 2>&1; then opkg status "$1" 2>/dev/null | grep -q '^Status: .* installed'; return; fi
        return 1
    }
    if command -v apk >/dev/null 2>&1; then echo pkgman=apk
    elif command -v opkg >/dev/null 2>&1; then echo pkgman=opkg
    else echo pkgman=none; fi
    pkgs=""
    for name in vnstat miniupnpd adblock-fast nlbwmon; do
        if pkg_has "$name"; then pkgs="$pkgs $name"; fi
    done
    echo "packages=$(echo $pkgs)"
    bands=""
    i=0
    while uci -q get wireless.radio$i >/dev/null 2>&1; do
        bands="$bands $(uci -q get wireless.radio$i.band)"
        i=$((i + 1))
    done
    echo "radios=$(echo $bands)"
    names=""
    for path in /sys/class/net/lan[0-9]* /sys/class/net/wan /sys/class/net/wan[0-9]*; do
        [ -e "$path" ] || continue
        names="$names ${path##*/}"
    done
    echo "ports=$(echo $names)"
    if command -v vnstat >/dev/null 2>&1 || pkg_has vnstat; then echo usage=1; else echo usage=0; fi
    if command -v nlbw >/dev/null 2>&1 || pkg_has nlbwmon; then echo device_usage=1; else echo device_usage=0; fi
    if [ -x /etc/init.d/miniupnpd ] || pkg_has miniupnpd; then echo upnp=1; else echo upnp=0; fi
    if [ -x /etc/init.d/adblock-fast ] || pkg_has adblock-fast; then echo adblock=1; else echo adblock=0; fi
    """#

    static func parse(_ text: String, fingerprint: String, at time: Date = Date()) -> Self? {
        let fields = Dictionary(text.split(whereSeparator: \.isNewline).compactMap { line -> (String, String)? in
            guard let split = line.firstIndex(of: "=") else { return nil }
            return (String(line[..<split]), String(line[line.index(after: split)...]))
        }, uniquingKeysWith: { _, last in last })
        guard fields["routerpilot_probe"] == "1" else { return nil }
        func state(_ key: String) -> FeatureAvailability {
            switch fields[key] {
            case "1": .available
            case "0": .unavailable
            default: .unknown
            }
        }
        let helper = state("helper")
        let compatibility: FeatureAvailability
        if helper == .unavailable { compatibility = .unavailable }
        else if let digest = fields["helper_sha256"], !digest.isEmpty {
            compatibility = digest == helperSHA256 ? .available : .unavailable
        } else { compatibility = .unknown }
        return Self(
            fingerprint: fingerprint, model: fields["model"] ?? "",
            firmware: fields["firmware"] ?? "", board: fields["board"] ?? "",
            openWrt: state("openwrt"), helperInstalled: helper,
            helperCompatible: compatibility, routing: state("routing"),
            watchdog: state("watchdog"), internet: state("internet"), pppoe: state("pppoe"),
            wifi: state("wifi"), lan: state("lan"), usage: state("usage"),
            deviceUsage: state("device_usage"),
            upnp: state("upnp"), adblock: state("adblock"),
            packageManager: fields["pkgman"] ?? "",
            installedPackages: Self.words(fields["packages"]),
            radios: Self.words(fields["radios"]),
            ports: Self.words(fields["ports"]),
            checkedAt: time
        )
    }

    private static func words(_ value: String?) -> [String] {
        (value ?? "").split(whereSeparator: \.isWhitespace).map(String.init).filter { !$0.isEmpty }
    }

    var canUseHelper: Bool { helperCompatible == .available }

    func availability(of feature: RouterFeature) -> FeatureAvailability {
        switch feature {
        case .internet: internet
        case .pppoe: pppoe
        case .wifi: wifi
        case .lan: lan
        case .devices: lan == .available || wifi == .available ? .available : .unknown
        case .deviceRegistry: canUseHelper ? .available : .unavailable
        case .deviceUsage: deviceUsage
        case .customRouting: routing
        case .watchdog: watchdog
        case .usage: usage
        case .upnp: upnp
        case .adblock: adblock
        }
    }
}
