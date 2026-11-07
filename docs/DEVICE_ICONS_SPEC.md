# Device icons and clients-json

Ported from `device-scan` `c7a4e2c` onto current `main`. The device toggle stays «Всегда напрямую» (`bypass == true` means direct). `88aaee1` is not included.

## Behaviour

- Read-only helper command `clients-json` (not journaled). `device-info` output is unchanged: `mac|model|name|services|homekit|upnp_vendor|upnp_model|upnp_type|dhcp_vendor`.
- The devinfo cache may carry one extra column: an icon URL. Old rows without it still parse.
- `set-vendor-hook on` stores DHCP option 60 and option 55 (`mac`, vendor class, parameter-request list).
- The app merges `clients-json` onto `device-info` after both calls return, and only if the session generation is still current.
- List rows show a cached PNG/JPEG for that device, otherwise the existing SF Symbol.

## Icon fetch

A device-supplied URL is kept only when `same_device_http` (router) and `IconURLPolicy` (app) agree:

- scheme `http` only
- no userinfo, no hostname, no decimal or leading-zero IPv4
- host equals that row's literal address (IPv4, or IPv6 without a zone id)
- path begins with `/`; optional port 1–65535

The router fetches a description only after that check, without `-L`, with `--max-redirs 0`, and pipes the body through `head -c 65536`. A relative icon is absolutized only as `http://<that-ip>/<path>`.

The app uses an ephemeral `URLSession` (no cookies, no credential store), a 3 s / 5 s timeout, refuses every redirect, and stops the task once the body passes 256 KiB. Only PNG or JPEG magic bytes are stored. Anything else is omitted and the SF Symbol remains. Identification does not depend on the picture.

`PILOT_DHCP_LEASES` overrides the lease file for offline tests. The app does not set it.
