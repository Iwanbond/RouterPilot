# Device identification and icons (RouterPilot 1.x)

Vertical slice for **iosDesign / 1.x**: fingerprint clients on OpenWrt, ship a stable JSON shape to the app, resolve list/detail icons locally. Does not target RouterPilot 2.00.

## Goals

- Identify LAN clients from what they announce (mDNS → UPnP → DHCP → LAA/OUI).
- Show a product picture or vendor icon in device lists and detail, with a random-MAC badge when the address is locally administered.
- Keep existing helper commands (`devices`, `device-info`, `set-self-model`) byte-compatible.

## Reuse (already in tree)

| Piece | Role |
| --- | --- |
| `DeviceIdentity` / `DeviceInfo` | Kind, maker, Apple model code, SF Symbol from mDNS/UPnP/DHCP/hostname/OUI |
| `DeviceArt` + `Resources/DeviceArt/` | Bundled Apple product PNGs; Mac also uses CoreTypes via `productImage` |
| `OUI` + `Resources/oui.txt` | IEEE vendor from first three MAC octets (skipped for random MACs) |
| `device-info` / `devinfo_refresh` | Unicast mDNS TXT + SSDP → UPnP XML cache in `/tmp/pilot-devinfo` |
| `set-self-model` | App writes `utsname.machine` / `hw.model` keyed by SSH peer MAC |
| `LANDevice.randomMAC` | LAA bit (`first_octet & 0x02`) |

## OpenWrt fingerprint cascade

Strongest evidence first. Later layers fill gaps only.

1. **mDNS / umdns-style TXT** (already via unicast probe in `devinfo_probe`)  
   Services: `_device-info`, `_companion-link` (`rpmd`), `_airplay` (`model`), `_raop` (`am`), plus HomeKit / Chromecast / IPP as today.  
   Field: `mdns_model`.

2. **UPnP / SSDP**  
   `modelName`, manufacturer, deviceType; **icon URL** from `<icon><url>` resolved against the LOCATION base.  
   Fields: `upnp_model`, `upnp_icon_url`.

3. **DHCP options** (dnsmasq hotplug `40-pilot-vendor`, optional via `set-vendor-hook`)  
   - Option **12**: supplied hostname (also mirrored from lease hostname when present).  
   - Option **60**: vendor class → `dhcp_vendor_class`.  
   - Option **55**: parameter-request list → `dhcp_options_fingerprint` (comma-separated option numbers).

4. **LAA / OUI**  
   - `is_random_mac`: locally administered bit set.  
   - `oui_vendor`: filled on the **app** from bundled `oui.txt` when not random (router JSON may leave it empty to avoid shipping the full registry).

## Transport (1.x)

- Helper lives in `RouterHelperScript` → `/etc/vpnsplit/pilot.sh` (uploaded on connect).
- **Do not change** pipe formats of `devices`, `device-info`, or `set-self-model`.
- New read-only command: **`clients-json`**.
  - Runs `devinfo_refresh` (same as `device-info`), then emits one JSON object.
  - No ubus dependency; ash + awk only.
  - Listed with other read-only cmds (no cmdlog noise); cached as `clients-json` next to `device-info`.

### JSON shape

```json
{
  "clients": [
    {
      "mac": "aa:bb:cc:dd:ee:ff",
      "ip": "192.168.1.20",
      "is_random_mac": false,
      "hostname": "MacBook-Pro",
      "mdns_model": "Mac16,10",
      "dhcp_vendor_class": "dhcpcd-9",
      "dhcp_options_fingerprint": "1,3,6,15,26,28,51,58,59",
      "upnp_model": "",
      "upnp_icon_url": "",
      "oui_vendor": "",
      "rssi": -52
    }
  ]
}
```

Empty strings and omitted unknowns are allowed; the app treats missing keys as empty/nil. `rssi` is null or omitted when not associated on Wi‑Fi.

## Swift

### `DeviceIconResolver`

Resolution order for a list/detail glyph:

1. **Override by MAC** — user/app override map (`DeviceIconOverrides`, persisted in App Group / UserDefaults).
2. **Apple model renders** — `DeviceIdentity.productPicture` / `DeviceArt` (exact code, then family alias).
3. **Vendor / UPnP PNG** — bundled `VendorIcons/` (Ubiquiti, UniFi) or **disk cache** of `upnp_icon_url` (LAN HTTP only, keyed by URL hash under Caches).
4. **SF Symbol** — `DeviceIdentity.symbol` / `DeviceKind.symbol`, with a **random-MAC badge** when `is_random_mac` / `LANDevice.randomMAC`.

### Models

- Extend `DeviceInfo` with `dhcpOptionsFingerprint`, `upnpIconURL` (still populated from `device-info` where possible; richer fields from `clients-json`).
- `ClientFingerprint` / `ClientsJSON` decode the helper payload; `RouterService` merges into `deviceInfo` and prefers `clients-json` when available (fallback: `device-info`).

### UI

- Device list rows (iOS `DeviceNameRow`, Mac `DesktopDevices.row`) show a small `DeviceIconView`.
- Detail headers keep large `ProductPicture` / symbol and add the same random-MAC badge when applicable.

## Testing

1. `swift build` (Mac package).
2. iOS Simulator build of `iOS/RouterPilot.xcodeproj` (do **not** install on a physical iPhone).
3. On a real router (orchestrator / manual): connect → helper upload → `pilot.sh clients-json` → confirm Apple self-model still via `set-self-model` / `device-info`.
4. Toggle `set-vendor-hook on`, renew a lease, confirm `dhcp_vendor_class` / fingerprint appear after refresh.

## Out of scope / limits

- No merge to `main` / `dev` from this branch.
- No physical device install.
- OUI table stays in the app, not on the router.
- Vendor PNGs are a small starter set; most non-Apple icons come from SF Symbols or cached UPnP icons.
- umdns daemon is not required; probes remain unicast Lua as today.
